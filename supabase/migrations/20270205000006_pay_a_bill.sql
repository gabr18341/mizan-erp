-- T013 PR 4b, file 6: a payment names a supplier's bill as it names an invoice, so that the difference of the rate is booked and the bill reads as paid: by itself in the place its date gives
-- it, or by hand, from a box of his currency or of pounds. An opening balance stays on account, and a pound box still refuses a dollar one. Without a bill nothing changes: safe alone.
set local lock_timeout = '5s';

-- ================================================================ public.supplier_payment_post (latest earlier body: 20270128000001_supplier_overpay.sql)
create or replace function public.supplier_payment_post(p_company_id uuid, p_payment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzspay$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_hash text;
  v_prev public.vouchers%rowtype;
  v_replay boolean := false;
  v_sup public.suppliers%rowtype;
  v_sup_id uuid;
  v_box public.cash_accounts%rowtype;
  v_box_id uuid;
  v_amount numeric;
  v_disc numeric := 0;
  v_total numeric;
  v_date date;
  v_today date;
  v_ref text;
  v_notes text;
  v_att text;
  v_auto boolean := true;
  v_list jsonb := '[]'::jsonb;
  v_a jsonb;
  v_i int := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_doc uuid;
  v_amt numeric;
  v_at timestamptz;
  v_rate numeric;
  v_left numeric;
  v_susd numeric := 0;
  v_ssdg numeric := 0;
  v_take numeric;
  v_icur text;
  v_idate date;
  v_istatus text;
  v_cdate date;
  v_owed numeric;
  v_taken numeric;
  r record;
  v_id uuid;
  v_post jsonb;
  v_scope uuid[];
/*T13-4b>*/  v_bill boolean;            -- the credit line is a supplier's bill (purchase_expenses)
/*<T13-4b*/
  v_res jsonb;
begin
  perform private.authorize(p_company_id, 'purchases.payment.post');
  -- final fix wave 2: cost view first, company-level, so no payload (a missing or garbled box included) reaches the allocation refusals
  -- that name purchase documents and their open amounts; the box's / stored payment's branch is judged again below (A1)
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_payment is null or jsonb_typeof(p_payment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'payment', 'code', 'invalid')))::text;
  end if;

  -- the request id first: a repeat is answered before anything is judged again (Review Focus 2)
  if coalesce(jsonb_typeof(p_payment -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_payment -> 'request_id') <> 'string' or (p_payment ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_payment ->> 'request_id')::uuid;
  v_hash := md5((p_payment - 'request_id'/*T14-3>*/ - 'confirm_surplus'/*<T14-3*/)::text);
  perform pg_advisory_xact_lock(hashtextextended('supplier_payment_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'purchases.payment.post', v_prev.branch_id);
    -- final fix wave A1: the stored result names purchase invoices and their amounts (q8: cost), as the voucher path requires
    perform private.authorize(p_company_id, 'inventory.cost.view', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash or v_prev.status <> 'posted' or v_prev.type <> 'payment'
       or v_prev.party_type is distinct from 'supplier' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_id := v_prev.id;
  else
    -- the box (scope is judged the moment it is found)
    if coalesce(jsonb_typeof(p_payment -> 'cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'cash_account_id') <> 'string' or (p_payment ->> 'cash_account_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    else
      v_box_id := (p_payment ->> 'cash_account_id')::uuid;
      select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = v_box_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
        v_box_id := null;
      else
        perform private.authorize(p_company_id, 'purchases.payment.post', v_box.branch_id);
        -- final fix wave A1: open purchase invoices (numbers, amounts, exceeds_open {open}) are cost (q8); the generic voucher path
        -- (voucher_save_draft / voucher_post) already requires inventory.cost.view at the box's branch
        perform private.authorize(p_company_id, 'inventory.cost.view', v_box.branch_id);
        if not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        end if;
      end if;
    end if;

    -- the supplier: company-wide (no branch restriction); an inactive supplier may still be paid (20270120000002 C). Locked FOR NO KEY UPDATE:
    -- the payments of one supplier queue, and supplier_opening_undo takes the same lock
    if coalesce(jsonb_typeof(p_payment -> 'supplier_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'supplier_id') <> 'string' or (p_payment ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup_id := (p_payment ->> 'supplier_id')::uuid;
      select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_sup_id for no key update;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'not_found');
        v_sup_id := null;
      end if;
    end if;

    -- currency: the box's; the box must be in the supplier's currency or SDG (an SDG box pays dollar invoices at the rate of the payment date)
    if coalesce(jsonb_typeof(p_payment -> 'currency'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'currency') <> 'string' or (p_payment ->> 'currency') not in ('SDG', 'USD') then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
      elsif v_box_id is not null and (p_payment ->> 'currency') <> v_box.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
      end if;
    end if;
    if v_box_id is not null and v_sup_id is not null and v_box.currency <> v_sup.currency and v_box.currency <> 'SDG' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
    end if;

    -- amount and the earned discount: to the cent in SDG and USD (the receipts' rule)
    if coalesce(jsonb_typeof(p_payment -> 'amount'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'amount') <> 'number' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_payment ->> 'amount')::numeric;
      if v_amount <= 0 or v_amount >= 1000000000000 or v_amount <> round(v_amount, 2) then
        v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
        v_amount := null;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'discount_earned'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'discount_earned') <> 'number'
         or (p_payment ->> 'discount_earned')::numeric < 0 or (p_payment ->> 'discount_earned')::numeric >= 1000000000000
         or (p_payment ->> 'discount_earned')::numeric <> round((p_payment ->> 'discount_earned')::numeric, 2) then
        v_errors := v_errors || jsonb_build_object('field', 'discount_earned', 'code', 'invalid');
      else
        v_disc := (p_payment ->> 'discount_earned')::numeric;
        if v_disc > 0 and not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.code = '4214'
                                                                         and not a.is_group and a.is_active) then
          v_errors := v_errors || jsonb_build_object('field', 'discount_earned', 'code', 'account_missing', 'account_code', '4214');
        end if;
      end if;
    end if;

/*T14-3>*/    -- his yes to a surplus: the figure he was shown
    if coalesce(jsonb_typeof(p_payment -> 'confirm_surplus'), 'null') <> 'null'
       and (jsonb_typeof(p_payment -> 'confirm_surplus') <> 'number' or (p_payment ->> 'confirm_surplus')::numeric < 0
            or (p_payment ->> 'confirm_surplus')::numeric <> round((p_payment ->> 'confirm_surplus')::numeric, 2)) then
      v_errors := v_errors || jsonb_build_object('field', 'confirm_surplus', 'code', 'invalid');
    end if;/*<T14-3*/
    -- date
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    v_date := v_today;
    if coalesce(jsonb_typeof(p_payment -> 'payment_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_payment -> 'payment_date') <> 'string' or (p_payment ->> 'payment_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          raise exception 'x';
        end if;
        v_date := (p_payment ->> 'payment_date')::date;
        if v_date > v_today then
          v_errors := v_errors || jsonb_build_object('field', 'payment_date', 'code', 'future');
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'payment_date', 'code', 'invalid');
        v_date := v_today;
      end;
    end if;

    -- texts (the voucher rules); the attachment is the receipt image (Bankak) in the existing bucket, '<company_id>/...'
    if coalesce(jsonb_typeof(p_payment -> 'reference'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'reference') = 'string' and char_length(btrim(p_payment ->> 'reference')) <= 120 then
        v_ref := nullif(btrim(p_payment ->> 'reference'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'notes') = 'string' and char_length(btrim(p_payment ->> 'notes')) <= 500 then
        v_notes := nullif(btrim(p_payment ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'attachment_path'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'attachment_path') = 'string'
         and char_length(p_payment ->> 'attachment_path') <= 500
         and (p_payment ->> 'attachment_path') like (p_company_id::text || '/_%')
         and (p_payment ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
        v_att := p_payment ->> 'attachment_path';
      else
        v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
      end if;
    end if;

    -- explicit allocations [{document_type, document_id, amount}] (amount in the document currency, at most 2 decimals)
    if coalesce(jsonb_typeof(p_payment -> 'allocations'), 'null') <> 'null' then
      v_auto := false;
      if jsonb_typeof(p_payment -> 'allocations') <> 'array' or jsonb_array_length(p_payment -> 'allocations') > 500 then
        v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
      else
        for v_a in select e from jsonb_array_elements(p_payment -> 'allocations') e loop
          v_i := v_i + 1;
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'amount') is distinct from 'number'
             or jsonb_typeof(v_a -> 'document_type') is distinct from 'string' or jsonb_typeof(v_a -> 'document_id') is distinct from 'string'
             or (v_a ->> 'document_id') !~ c_uuid then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
            continue;
          end if;
          v_dtype := v_a ->> 'document_type';
          v_doc := (v_a ->> 'document_id')::uuid;
          v_amt := (v_a ->> 'amount')::numeric;
          if v_amt <= 0 or v_amt <> round(v_amt, 2) or v_amt >= 1000000000000 then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
          elsif (v_dtype || ':' || v_doc::text) = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'duplicate');
          elsif v_dtype = 'purchase_return' then
            -- the direction rule (A): a return is what the supplier owes us; a payment never names it (a supplier receipt does)
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'wrong_direction');
          elsif v_dtype = 'purchase_invoice' then
            select i.currency, i.invoice_date, i.status into v_icur, v_idate, v_istatus from public.purchase_invoices i
             where i.company_id = p_company_id and i.id = v_doc and i.supplier_id is not distinct from v_sup_id
               and private.can_access_branch(p_company_id, i.branch_id);
            if not found then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
            elsif v_istatus <> 'posted' then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_open', 'document_id', v_doc);
            elsif v_idate > v_date then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_invoice', 'invoice_date', v_idate);
            elsif v_box_id is not null and v_sup_id is not null
                  and not (v_icur = v_box.currency or (v_icur = 'USD' and v_box.currency = 'SDG' and v_sup.currency = 'USD')) then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
            else
              v_list := v_list || jsonb_build_object('document_type', 'purchase_invoice', 'document_id', v_doc, 'amount', v_amt);
              if v_icur = 'USD' then v_susd := v_susd + v_amt; else v_ssdg := v_ssdg + v_amt; end if;
            end if;
          elsif v_dtype = 'supplier_credit' then
            -- a live credit line of THIS supplier (an opening line, ...) on a branch the caller covers, in his currency
            select /*T13-4b was "l.entry_date into v_cdate"*/l.entry_date, e.source_type = 'purchase_expense' into v_cdate, v_bill/*<T13-4b*/
              from public.journal_lines l
              join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
             where l.company_id = p_company_id and l.id = v_doc and l.party_type = 'supplier' and l.party_id = v_sup_id and l.credit > 0
               and e.status = 'posted' and e.source_type not in ('reversal', 'purchase_invoice')
               and (v_sup.currency = 'SDG' or l.currency = 'USD')
               and private.can_access_branch(p_company_id, l.branch_id);
            if not found then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
            elsif v_cdate > v_date then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_credit', 'credit_date', v_cdate);
            elsif v_box_id is not null and v_box.currency <> v_sup.currency/*T13-4b>*/ and not v_bill/*<T13-4b*/ then
              -- the S29 mirror: an SDG payment to a USD supplier settles USD invoices only; a USD opening is paid from a USD box
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
            else
              -- at most what the line still owes (after the payments naming it and the debits on account oldest first, company-wide)
              select o.owed into v_owed from private.supplier_open_items(p_company_id, v_sup_id) o where o.kind = 'credit' and o.doc_id = v_doc;
              if v_amt > coalesce(v_owed, 0) then
                v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'exceeds_open', 'document_id', v_doc,
                                                           'open', coalesce(v_owed, 0));
              else
                v_list := v_list || jsonb_build_object('document_type', 'supplier_credit', 'document_id', v_doc, 'amount', v_amt);
                v_ssdg := v_ssdg + case when v_sup.currency = 'SDG' then v_amt else 0 end;
                v_susd := v_susd + case when v_sup.currency = 'USD' then v_amt else 0 end;
              end if;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'unknown_document_type');
          end if;
          v_seen := v_seen || (v_dtype || ':' || v_doc::text);
        end loop;
      end if;
    end if;

    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- one instant: the rate in force on the PAYMENT date (private.sales_rate_at, the receipts' rule) for the plan and the posting alike
    v_at := private.sales_rate_at(p_company_id, v_date);
    if v_box.currency = 'SDG' and v_sup.currency = 'USD' then
      v_rate := private.current_rate(p_company_id, 'USD', v_at);
    end if;
    v_total := v_amount + v_disc;   -- what settles: the money and the earned discount (C)

    -- the automatic plan (D): the OLDEST DEBT first, openings included (the O39 mirror), over the caller's branches, dated on or before the
    -- payment: the supplier's items still owed in private.supplier_open_items (an invoice: what it still owes after the debits on account,
    -- so a purchase return or an earlier advance nets against it; never above what is not yet allocated to it), ordered by due date (nulls
    -- last), date, a credit line before an invoice of the same day, posting time, number, id. A credit line's part stays on account.
    if v_auto then
      v_left := v_total;
      select array_agg(b.id) into v_scope from public.branches b
       where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id);
      for r in
        select x.kind, x.id, x.open/*T13-4b>*/, x.num/*<T13-4b*/ from (
          select o.kind, o.doc_id as id,
                 case when o.kind = 'invoice'
                      then least(o.owed, i.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', i.id)) /*T13-4b was "else o.owed"*/else least(o.owed, b.free)/*<T13-4b*/ end as open,
                 o.due_date as due, o.doc_date as dt, case when o.kind = 'invoice' then 1 else 0 end as k, /*T13-4b was "i.posted_at as pa, i.number as num"*/coalesce(i.posted_at, b.created_at) as pa, coalesce(i.number, b.number) as num/*<T13-4b*/
            from private.supplier_open_items(p_company_id, v_sup.id, v_scope) o
            left join public.purchase_invoices i on o.kind = 'invoice' and i.company_id = p_company_id and i.id = o.doc_id
/*T13-4b>*/            left join lateral (select pe.created_at, pe.number, pe.amount + pe.tax_amount - private.document_allocated(p_company_id, 'supplier_credit', o.doc_id) as free
                                 from public.journal_lines jl join public.purchase_expenses pe on pe.company_id = jl.company_id and pe.journal_entry_id = jl.entry_id
                                where o.kind = 'credit' and jl.company_id = p_company_id and jl.id = o.doc_id) b on true
/*<T13-4b*/
           where o.kind in ('invoice', 'credit') and o.owed > 0 and o.doc_date <= v_date
             and not (o.kind = 'credit' and v_box.currency = 'SDG' and v_sup.currency = 'USD'/*T13-4b>*/ and b.number is null/*<T13-4b*/)) x
         order by x.due nulls last, x.dt, x.k, x.pa, x.num collate "C", x.id
      loop
        exit when v_left <= 0;
        continue when r.open <= 0;
        if r.kind = 'credit'/*T13-4b>*/ and r.num is null/*<T13-4b*/ then
          v_take := least(r.open, v_left);     -- on account, applied to this line by the open-items rule
          v_left := v_left - v_take;
          continue;
        end if;
        if v_sup.currency = 'USD' and v_box.currency = 'SDG' then
          -- the largest take whose round_money(dollars x rate) the payment covers (the receipts' rule, + 0.005 for a retry with 'expected')
          v_take := least(r.open, trunc((v_total + 0.005) / v_rate, 4) - v_susd);
          while v_take > 0 and private.round_money((v_susd + v_take) * v_rate) > v_total loop
            v_take := v_take - 0.0001;
          end loop;
          exit when v_take <= 0;
          v_susd := v_susd + v_take;
          v_left := v_total - private.round_money(v_susd * v_rate);
        else
          v_take := least(r.open, v_left);
          v_left := v_left - v_take;
          if v_sup.currency = 'USD' then v_susd := v_susd + v_take; else v_ssdg := v_ssdg + v_take; end if;
        end if;
        v_list := v_list || jsonb_build_object(/*T13-4b was "'document_type', 'purchase_invoice'"*/'document_type', case when r.kind = 'credit' then 'supplier_credit' else 'purchase_invoice' end/*<T13-4b*/, 'document_id', r.id, 'amount', v_take);
      end loop;
    end if;

    -- the S29 mirror: an SDG payment to a USD supplier settles USD INVOICES only and in full (no SDG party line on a USD supplier)
    if v_box.currency = 'SDG' and v_sup.currency = 'USD' and v_total is distinct from private.round_money(v_susd * v_rate) then
      if v_auto and v_susd = 0 and exists (select 1 from private.supplier_open_items(p_company_id, v_sup.id) o where o.kind = 'credit' and o.owed > 0/*T13-4b>*/ and not exists (select 1 from public.journal_lines jl join public.purchase_expenses pe on pe.company_id = jl.company_id and pe.journal_entry_id = jl.entry_id where jl.company_id = p_company_id and jl.id = o.doc_id)/*<T13-4b*/) then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'usd_required_for_opening_balance');
      elsif private.round_money(v_susd * v_rate) > v_total then
        v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount',
                                                   'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
      else
        v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'not_fully_allocated',
                                                   'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
      end if;
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- C: an earned discount settles debts: what the allocations take (in the box currency) must cover it, else it would sit on account
    if v_disc > 0 then
      v_taken := case when v_box.currency = 'USD' then v_susd
                      else v_ssdg + coalesce(private.round_money(v_susd * coalesce(v_rate, private.current_rate(p_company_id, 'USD', v_at))), 0) end;
      if v_taken < v_disc then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'discount_earned', 'code', 'exceeds_allocated', 'allocated', v_taken)))::text;
      end if;
    end if;

    v_id := gen_random_uuid();
    -- only this RPC may carry 'supplier_credit' allocations (private.voucher_named_debit_guard, the customer_receipt_post mark)
    perform set_config('mizan.named_debit_voucher', v_id::text, true);
    insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                                 amount, discount_amount, reference, notes, attachment_path, draft_allocations, created_by, client_request_id, request_hash)
    values (v_id, p_company_id, v_box.branch_id, 'payment', 'draft', v_date, v_box.id, 'supplier', v_sup.id, v_box.currency,
            case when v_box.currency = 'SDG' then 1 end, v_amount, v_disc, v_ref, v_notes, v_att,
            case when jsonb_array_length(v_list) > 0 then v_list end, v_uid, v_req, v_hash);
    perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
/*T14-3>*/    -- allocations [] («an advance on his account») is a yes to all of it
    perform set_config('mizan.supplier_surplus', case when p_payment -> 'allocations' = '[]'::jsonb then 'advance' else coalesce(p_payment ->> 'confirm_surplus', '') end, true);/*<T14-3*/
    v_post := private.voucher_post_core(p_company_id, v_id, v_at, clock_timestamp());
/*T14-3>*/    perform set_config('mizan.supplier_surplus', '', true);/*<T14-3*/
    perform set_config('mizan.named_debit_voucher', '', true);
  end if;

  -- the result, from the stored rows (a replay returns the same figures)
  select jsonb_build_object(
    'id', v.id, 'number', v.number, 'status', v.status, 'supplier_id', v.party_id, 'payment_date', v.voucher_date,
    'cash_account_id', v.cash_account_id, 'currency', v.currency, 'amount', v.amount, 'discount_earned', v.discount_amount,
    'exchange_rate', v.exchange_rate, 'amount_base', v.amount_base, 'journal_entry_id', v.journal_entry_id,
    'reference', v.reference, 'attachment_path', v.attachment_path,
    'allocations', coalesce(al.list, '[]'::jsonb),
    'unallocated', v.amount + v.discount_amount
                   - case when v.currency = 'USD' then al.usd else al.sdg + coalesce(private.round_money(al.usd * al.rate_usd), 0) end,
    'fx_diff_base', al.fx)
    into v_res
    from public.vouchers v
    cross join lateral (
      select jsonb_agg(jsonb_build_object('document_type', a.document_type, 'document_id', a.document_id, /*T13-4b was "'number', i.number"*/'number', coalesce(i.number, pe.number)/*<T13-4b*/,
                                          'supplier_invoice_no', i.supplier_invoice_no, 'doc_date', coalesce(i.invoice_date, l.entry_date),
                                          'currency', a.currency, 'amount', a.amount, 'rate_doc', a.rate_doc, 'rate_pay', a.rate_pay,
                                          'fx_diff_base', a.fx_diff_base)
                       order by coalesce(i.invoice_date, l.entry_date), i.posted_at nulls first, i.number collate "C", a.document_id) as list,
             coalesce(sum(a.amount) filter (where a.currency = 'SDG'), 0) as sdg,
             coalesce(sum(a.amount) filter (where a.currency = 'USD'), 0) as usd,
             max(a.rate_pay) filter (where a.currency = 'USD') as rate_usd,
             coalesce(sum(a.fx_diff_base), 0) as fx
        from public.voucher_allocations a
        left join public.purchase_invoices i on a.document_type = 'purchase_invoice' and i.company_id = a.company_id and i.id = a.document_id
        left join public.journal_lines l on a.document_type = 'supplier_credit' and l.company_id = a.company_id and l.id = a.document_id
/*T13-4b>*/        left join public.purchase_expenses pe on pe.company_id = l.company_id and pe.journal_entry_id = l.entry_id
/*<T13-4b*/
       where a.company_id = v.company_id and a.voucher_id = v.id) al
   where v.company_id = p_company_id and v.id = v_id;

  if v_replay then
    return v_res || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
  end if;
  perform private.audit_event(p_company_id, 'supplier_payment_post', 'vouchers', v_id, v_res ->> 'number',
    jsonb_build_object('supplier_id', v_sup.id, 'amount', v_amount, 'discount_earned', v_disc, 'currency', v_box.currency,
                       'allocations', jsonb_array_length(v_res -> 'allocations'), 'auto', v_auto));
  return v_res || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzspay$;
