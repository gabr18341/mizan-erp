-- N5 fix round 1, owner decisions of 2026-12-10 on customer openings (review I-1):
--  * O39: the automatic receipt allocation (customer_receipt_post with no `allocations`) pays the OLDEST debt first, openings included. Redefined:
--    customer_receipt_post (latest body 20270112000004; same signature, grants, security definer, search_path, checks, idempotency and result). Only
--    the automatic plan changes (marked "O39"): the customer's non-invoice debits still owed join the invoices in one oldest-first list (the order
--    of private.customer_open_items); what a debit takes stays on account (`unallocated`) and the open-items rule applies it to that debit.
--    Explicit allocation lists are unchanged. S29 unchanged: an SDG receipt of a USD customer settles USD invoices only, in full; a USD opening is
--    collected by a USD receipt (with no invoice to take an SDG receipt: currency/usd_required_for_opening_balance, as before).
--    For an invoices-only customer the order is the released one.
--  * O38: an opening line without its own due date is due on the opening date + payment terms (20270113000005), and a non-invoice debit without a
--    due date (null terms) is never overdue. check_credit already says so (`due_date < today` is false for null); report_ar_aging aged such an item
--    from its own date. Redefined: report_ar_aging (latest body 20270112000004; same signature, grants, result) puts a 'debit' item without a due
--    date in not_due (days_past_due 0), so aging and check_credit agree. Invoices without a due date keep the released aging (from their date).
set local lock_timeout = '5s';

-- ================================================================ customer_receipt_post (latest earlier body: 20270112000004)
create or replace function public.customer_receipt_post(p_company_id uuid, p_receipt jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzrcp$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_hash text;
  v_prev public.vouchers%rowtype;
  v_cust public.customers%rowtype;
  v_cust_id uuid;
  v_box public.cash_accounts%rowtype;
  v_box_id uuid;
  v_amount numeric;
  v_date date;
  v_today date;
  v_ref text;
  v_notes text;
  v_att text;
  v_auto boolean := true;
  v_list jsonb := '[]'::jsonb;
  v_a jsonb;
  v_i int := 0;
  v_seen uuid[] := '{}';
  v_inv uuid;
  v_amt numeric;
  v_at timestamptz;
  v_rate numeric;
  v_left numeric;
  v_susd numeric := 0;
  v_take numeric;
  v_icur text;
  v_idate date;
  r record;
  v_id uuid;
  v_post jsonb;
  v_scope uuid[];   -- O39: the caller's branches (the open items of the automatic plan)
begin
  perform private.authorize(p_company_id, 'sales.receipt.post');
  if p_receipt is null or jsonb_typeof(p_receipt) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'receipt', 'code', 'invalid')))::text;
  end if;

  -- the request id first: a repeat is answered before anything is judged again (decision E)
  if coalesce(jsonb_typeof(p_receipt -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_receipt -> 'request_id') <> 'string' or (p_receipt ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_receipt ->> 'request_id')::uuid;
  v_hash := md5((p_receipt - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('customer_receipt_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'sales.receipt.post', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash or v_prev.status <> 'posted' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    return private.customer_receipt_result(p_company_id, v_prev.id) || jsonb_build_object('replayed', true);
  end if;

  -- the box (scope is judged the moment it is found)
  if coalesce(jsonb_typeof(p_receipt -> 'cash_account_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  elsif jsonb_typeof(p_receipt -> 'cash_account_id') <> 'string' or (p_receipt ->> 'cash_account_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
  else
    v_box_id := (p_receipt ->> 'cash_account_id')::uuid;
    select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = v_box_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      v_box_id := null;
    else
      perform private.authorize(p_company_id, 'sales.receipt.post', v_box.branch_id);
      if not v_box.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
      end if;
    end if;
  end if;

  -- the customer (decision C)
  if coalesce(jsonb_typeof(p_receipt -> 'customer_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
  elsif jsonb_typeof(p_receipt -> 'customer_id') <> 'string' or (p_receipt ->> 'customer_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
  else
    v_cust_id := (p_receipt ->> 'customer_id')::uuid;
    select * into v_cust from public.customers c
     where c.company_id = p_company_id and c.id = v_cust_id
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id
                                         and private.can_access_branch(c.company_id, cb.branch_id)))
       for no key update;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
      v_cust_id := null;
    elsif v_cust.is_cash_customer then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'cash_customer');
    elsif v_box_id is not null and not v_cust.all_branches
          and not exists (select 1 from public.customer_branches cb
                           where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_box.branch_id) then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
    end if;
  end if;

  -- currency (decision B)
  if coalesce(jsonb_typeof(p_receipt -> 'currency'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'currency') <> 'string' or (p_receipt ->> 'currency') not in ('SDG', 'USD') then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    elsif v_box_id is not null and (p_receipt ->> 'currency') <> v_box.currency then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
    end if;
  end if;
  if v_box_id is not null and v_cust_id is not null and v_box.currency <> v_cust.currency and v_box.currency <> 'SDG' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
  end if;

  -- amount
  if coalesce(jsonb_typeof(p_receipt -> 'amount'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
  elsif jsonb_typeof(p_receipt -> 'amount') <> 'number' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
  else
    v_amount := (p_receipt ->> 'amount')::numeric;
    if v_amount <= 0 or v_amount >= 1000000000000
       or (v_box_id is not null and v_amount <> round(v_amount, case when v_box.currency = 'SDG' then 2 else 4 end)) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
      v_amount := null;
    end if;
  end if;

  -- date
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_date := v_today;
  if coalesce(jsonb_typeof(p_receipt -> 'receipt_date'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_receipt -> 'receipt_date') <> 'string' or (p_receipt ->> 'receipt_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_receipt ->> 'receipt_date')::date;
      if v_date > v_today then
        v_errors := v_errors || jsonb_build_object('field', 'receipt_date', 'code', 'future');
      end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'receipt_date', 'code', 'invalid');
      v_date := v_today;
    end;
  end if;

  -- texts (the voucher rules)
  if coalesce(jsonb_typeof(p_receipt -> 'reference'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'reference') = 'string' and char_length(btrim(p_receipt ->> 'reference')) <= 120 then
      v_ref := nullif(btrim(p_receipt ->> 'reference'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_receipt -> 'notes'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'notes') = 'string' and char_length(btrim(p_receipt ->> 'notes')) <= 500 then
      v_notes := nullif(btrim(p_receipt ->> 'notes'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_receipt -> 'attachment_path'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'attachment_path') = 'string'
       and char_length(p_receipt ->> 'attachment_path') <= 500
       and (p_receipt ->> 'attachment_path') like (p_company_id::text || '/_%')
       and (p_receipt ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
      v_att := p_receipt ->> 'attachment_path';
    else
      v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
    end if;
  end if;

  -- explicit allocations (decision D)
  if coalesce(jsonb_typeof(p_receipt -> 'allocations'), 'null') <> 'null' then
    v_auto := false;
    if jsonb_typeof(p_receipt -> 'allocations') <> 'array' or jsonb_array_length(p_receipt -> 'allocations') > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
    else
      for v_a in select e from jsonb_array_elements(p_receipt -> 'allocations') e loop
        v_i := v_i + 1;
        if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'invoice_id') is distinct from 'string' or (v_a ->> 'invoice_id') !~ c_uuid
           or jsonb_typeof(v_a -> 'amount') is distinct from 'number' then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
          continue;
        end if;
        v_inv := (v_a ->> 'invoice_id')::uuid;
        v_amt := (v_a ->> 'amount')::numeric;
        if v_amt <= 0 or v_amt <> round(v_amt, 4) or v_amt >= 1000000000000 then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
        elsif v_inv = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'duplicate');
        else
          select i.currency, i.invoice_date into v_icur, v_idate from public.sales_invoices i
           where i.company_id = p_company_id and i.id = v_inv and private.can_access_branch(p_company_id, i.branch_id);
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
          elsif v_idate > v_date then
            -- a back-dated receipt cannot settle an invoice made after it (decision D)
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_invoice', 'invoice_date', v_idate);
          elsif v_box_id is not null and v_cust_id is not null
                and not (v_icur = v_box.currency or (v_icur = 'USD' and v_box.currency = 'SDG' and v_cust.currency = 'USD')) then
            -- an SDG box settles a USD invoice only of a USD customer (decision S29): never a USD party line on an SDG customer
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
          else
            v_list := v_list || jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_inv, 'amount', v_amt);
            if v_icur = 'USD' then
              v_susd := v_susd + v_amt;
            end if;
          end if;
        end if;
        v_seen := v_seen || v_inv;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- one instant for the conversion below and for the posting: the rate in force on the RECEIPT date (private.sales_rate_at, as the invoices do;
  -- today = now), so a back-dated receipt converts at the rate of its own day (fix wave 1, E1 I-1)
  v_at := private.sales_rate_at(p_company_id, v_date);
  if v_box.currency = 'SDG' and v_cust.currency = 'USD' then
    v_rate := private.current_rate(p_company_id, 'USD', v_at);
  end if;

  -- automatic allocation, oldest first (decision D); an invoice dated after a back-dated receipt is skipped.
  -- O39 (owner, 2026-12-10): the OLDEST DEBT first, openings included: the customer's non-invoice debits still owed (customer opening lines, manual
  -- debits; private.customer_open_items over the caller's branches, dated on or before the receipt) join the invoices in ONE list ordered by due
  -- date (nulls last), date, then a debit before an invoice of the same day, posting time, number, id: the order in which the open-items rule
  -- applies a credit on account, so what this plan leaves for a debit is absorbed by that debit. The part taken by a debit is not an allocation
  -- (allocations name invoices): it stays on account (`unallocated`). An SDG receipt of a USD customer takes USD invoices only (ruling S29): its
  -- list has no debit, and a USD opening is collected by a USD receipt.
  if v_auto then
    v_left := v_amount;
    select array_agg(b.id) into v_scope from public.branches b
     where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id);
    for r in
      select x.kind, x.id, x.currency, x.open from (
        select 'invoice'::text as kind, i.id, i.currency, i.balance_due - private.document_allocated(p_company_id, 'sales_invoice', i.id) as open,
               coalesce(i.due_date, i.invoice_date + v_cust.payment_terms_days) as due, i.invoice_date as dt, 1 as k, i.posted_at as pa, i.number as num
          from public.sales_invoices i
         where i.company_id = p_company_id and i.customer_id = v_cust.id and i.status = 'posted' and i.balance_due > 0
           and i.invoice_date <= v_date
           and private.can_access_branch(p_company_id, i.branch_id)
        union all
        select 'debit'::text, o.doc_id, v_cust.currency, o.owed, o.due_date, o.doc_date, 0, null::timestamptz, null::text
          from private.customer_open_items(p_company_id, v_cust.id, v_scope) o
         where o.kind = 'debit' and o.owed > 0 and o.doc_date <= v_date
           and not (v_box.currency = 'SDG' and v_cust.currency = 'USD')) x
       order by x.due nulls last, x.dt, x.k, x.pa, x.num collate "C", x.id
    loop
      exit when v_left <= 0;
      continue when r.open <= 0;
      if r.kind = 'debit' then
        -- O39: on account, applied to this debit by the open-items rule
        v_take := least(r.open, v_left);
        v_left := v_left - v_take;
        continue;
      end if;
      if r.currency = 'USD' and v_box.currency = 'SDG' then
        -- the largest take whose round_money(dollars x rate) the receipt covers; + 0.005 so that a retry with 'expected' (a rounded figure) finds
        -- the same dollars again (re-review I-3: trunc(expected / rate) alone can fall one 0.0001 short)
        v_take := least(r.open, trunc((v_amount + 0.005) / v_rate, 4) - v_susd);
        while v_take > 0 and private.round_money((v_susd + v_take) * v_rate) > v_amount loop
          v_take := v_take - 0.0001;
        end loop;
        exit when v_take <= 0;
        v_susd := v_susd + v_take;
        v_left := v_amount - private.round_money(v_susd * v_rate);
      else
        v_take := least(r.open, v_left);
        v_left := v_left - v_take;
      end if;
      v_list := v_list || jsonb_build_object('document_type', 'sales_invoice', 'document_id', r.id, 'amount', v_take);
    end loop;
  end if;

  -- ruling S29: an SDG receipt of a USD customer settles USD INVOICES only and in full. What they do not take would be an SDG line on the
  -- customer that a USD customer's balance, statement and aging never count, so it is refused with the amount the invoices can take
  -- ('expected'); with no invoice to take it but a non-invoice USD debit owed (an opening balance, a manual debit) the code says a USD receipt
  -- settles that debit. No SDG party line for a USD customer, ever.
  if v_box.currency = 'SDG' and v_cust.currency = 'USD' and v_amount is distinct from private.round_money(v_susd * v_rate) then
    if v_auto and v_susd = 0 and exists (select 1 from private.customer_open_items(p_company_id, v_cust.id) o where o.kind = 'debit' and o.owed > 0) then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'usd_required_for_opening_balance');
    elsif private.round_money(v_susd * v_rate) > v_amount then
      -- named allocations worth MORE than the receipt (review m-6): their own code, with what they would need
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount',
                                                 'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
    else
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'not_fully_allocated',
                                                 'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
    end if;
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  v_id := gen_random_uuid();
  insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                               amount, reference, notes, attachment_path, draft_allocations, created_by, client_request_id, request_hash)
  values (v_id, p_company_id, v_box.branch_id, 'receipt', 'draft', v_date, v_box.id, 'customer', v_cust.id, v_box.currency,
          case when v_box.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att,
          case when jsonb_array_length(v_list) > 0 then v_list end, v_uid, v_req, v_hash);
  perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
  -- the rate instant of the receipt date for the conversion; the real time for posted_at (review I-1)
  v_post := private.voucher_post_core(p_company_id, v_id, v_at, clock_timestamp());

  return private.customer_receipt_result(p_company_id, v_id) || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzrcp$;
revoke execute on function public.customer_receipt_post(uuid, jsonb) from public, anon;
grant execute on function public.customer_receipt_post(uuid, jsonb) to authenticated;

-- ================================================================ report_ar_aging (latest earlier body: 20270112000004)
create or replace function public.report_ar_aging(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzaging$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_cust uuid;
  v_limit int := 1000;
  v_scope uuid[];
  v_nall int;
  v_today date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, 'sales.customers.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k not in ('branch_ids', 'customer_id', 'limit') then
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'customer_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'customer_id') <> 'string' or (v_f ->> 'customer_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
    else
      v_cust := (v_f ->> 'customer_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
       or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 5000 then
      v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  -- the caller's branches of this company, then the requested ones inside them (the accounting reports' rule)
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;

  -- ONE pass over the open items of every customer (private.customer_open_items, the rule check_credit reads too); null = every branch
  with cust as (
    select c.id, c.code, c.name, c.currency
      from public.customers c
     where c.company_id = p_company_id and (v_cust is null or c.id = v_cust)
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope)))),
  it as (
    select o.customer_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.branch_id, o.amount, o.owed,
           -- O38: a non-invoice debit without a due date (null payment terms) is never overdue, as check_credit says
           case when o.kind = 'debit' and o.due_date is null then 0 else v_today - coalesce(o.due_date, o.doc_date) end as dpd
      from private.customer_open_items(p_company_id, v_cust, case when cardinality(v_scope) = v_nall then null else v_scope end) o),
  agg as (
    select cu.id, cu.code, cu.name, cu.currency,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd > 90), 0) as b4,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit'), 0) as owed,
           coalesce(sum(t.owed) filter (where t.kind = 'credit'), 0) as credit
      from cust cu join it t on t.customer_id = cu.id
     group by cu.id, cu.code, cu.name, cu.currency),
  fin as (
    select agg.*, agg.b1 + agg.b2 + agg.b3 + agg.b4 as overdue, row_number() over (order by agg.code collate "C", agg.id) as rn
      from agg where agg.owed > 0 or agg.credit > 0)
  select (select coalesce(jsonb_agg(jsonb_build_object('customer_id', f.id, 'code', f.code, 'name', f.name, 'currency', f.currency,
                                                       'balance', f.owed - f.credit, 'not_due', f.nd, 'd0_30', f.b1, 'd31_60', f.b2, 'd61_90', f.b3,
                                                       'd90_plus', f.b4, 'overdue', f.overdue, 'credit', f.credit)
                                    || case when v_cust is null then '{}'::jsonb else jsonb_build_object('items', (
                                         select coalesce(jsonb_agg(jsonb_build_object(
                                                  'kind', t.kind, 'invoice_id', case when t.kind = 'invoice' then t.doc_id end, 'number', si.number,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.sales_invoices si on t.kind = 'invoice' and si.company_id = p_company_id and si.id = t.doc_id
                                          where t.customer_id = f.id and t.kind <> 'credit' and t.owed > 0)) end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_limit),
         (select count(*) > v_limit from fin),
         (select coalesce(jsonb_agg(t.j order by t.currency), '[]'::jsonb) from (
            select f.currency, jsonb_build_object('currency', f.currency, 'customers', count(*), 'balance', sum(f.owed - f.credit), 'not_due', sum(f.nd),
                                                  'd0_30', sum(f.b1), 'd31_60', sum(f.b2), 'd61_90', sum(f.b3), 'd90_plus', sum(f.b4),
                                                  'overdue', sum(f.overdue), 'credit', sum(f.credit)) as j
              from fin f group by f.currency) t)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('as_of', v_today, 'branch_scoped', cardinality(v_scope) < v_nall, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzaging$;
revoke execute on function public.report_ar_aging(uuid, jsonb) from public, anon;
grant execute on function public.report_ar_aging(uuid, jsonb) to authenticated;
