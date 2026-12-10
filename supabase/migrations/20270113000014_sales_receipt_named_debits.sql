-- N6 item 2 (owner question, 2026-12-10 13:48): a receipt may pay a SPECIFIC debt that is not an invoice. Until now the explicit allocations of
-- customer_receipt_post named invoices only; an opening line, a refund or payment voucher to the customer and other non-invoice debits were collected
-- only on account, oldest first (O39).
-- Decisions:
--  A. The key of a non-invoice debit is its JOURNAL LINE id: the stable identity private.customer_open_items already gives each 'debit' item (doc_id)
--     and report_ar_aging shows (items[].debit_id, new). A journal line never changes (posted entries are immutable) and is unique per debit.
--  B. Storage: an allocation row of the receipt, voucher_allocations (document_type 'customer_debit', document_id = the line), written by
--     private.allocate_settlement through the registry (private.settlement_sources): NEW view private.settlement_customer_debits (id, company_id,
--     party_id, currency = the customer's, exchange_rate = 1 for an SDG customer else the line's rate, total = the line's amount in the customer's
--     currency exactly as the open-items rule counts it, is_open = the entry is posted and not a reversal nor an invoice entry, a debit line, and for a
--     USD customer a USD line). So the released engine does the locking (the journal line row, FOR UPDATE), the exceeds_open check (named
--     settlements of posted vouchers <= the line's amount), the exceeds_amount check and, for a USD customer paying by a USD box, the exchange
--     difference to fx_gain / fx_loss exactly as for a USD invoice. Cancelling the receipt (voucher_cancel: status 'cancelled') releases its rows
--     everywhere they are read (posted vouchers only), so the debit is open again.
--  C. customer_receipt_post (latest body 20270113000011; same signature, checks, idempotency, automatic plan (O39) and result keys): an `allocations`
--     line is {invoice_id, amount} (unchanged) OR {debit_id, amount} (new; exactly one of the two, else allocations/invalid). A debit line must be a
--     live debit of THAT customer on a branch the caller covers (else not_found), not dated after the receipt (before_debit {debit_date}), and in the
--     receipt's currency: an SDG receipt of a USD customer still settles USD invoices only (S29 unchanged: currency_mismatch). duplicate, invalid,
--     exceeds_open {document_id}, exceeds_amount as for invoices. Automatic receipts (no `allocations`) are unchanged: their debit part stays on account.
--  D. THE OPEN-ITEMS RULE (private.customer_open_items, latest body 20270113000005; same signature and columns): a debit's named settlements are
--     counted FIRST (its base = its amount - its named settlements of posted vouchers in scope, while the debit is live), and the credits on account
--     U = the ledger credits - the invoice allocations - the debit allocations are then applied oldest first over the bases. `amount` of a debit
--     item stays the line's own amount; `owed` is what is still owed. With no named settlement (every receipt posted before this migration) every
--     base equals the released amount and U is the released U: the released result, row for row (tested against the released query).
--     check_credit, report_ar_aging, the dashboard receivables (report_ar_aging) and customer_opening_undo (a named settlement makes owed <> amount:
--     not_reversible) read it; the statement and customer_balance read the ledger, which is unchanged; sales_invoice_open reads invoice allocations
--     only, which are unchanged.
--  E. private.customer_receipt_result (latest body 20270112000004): adds `debit_allocations: [{debit_id, source_type, doc_date, currency, amount,
--     rate_doc, rate_pay, fx_diff_base}]`; `unallocated` and `fx_diff_base` count them. Receipts without one: the released result plus
--     `debit_allocations: []`.
--  F. report_ar_aging (latest body 20270113000011; same signature, filters, rows and totals): each item of a customer (filter customer_id) adds
--     debit_id (the key of C; null for an invoice), source_type ('sales_invoice' | the debit entry's source: 'customer_opening', 'voucher', ...),
--     entry_number, reference (an opening line's), currency (the customer's), original (an invoice's credit portion / the debit line's amount) and
--     open (what a receipt may still allocate to it: original - the named allocations of posted vouchers, company-wide, the bound of exceeds_open).
--     This is the customer's open-debts list of the collect screen (it already reads this report); no new function.
--  G. Fix round 1: a debit may be named up to what it still OWES (customer_open_items.owed, company-wide: after its named settlements and the
--     credits on account oldest first), not only up to what is not yet named: allocations/exceeds_open {document_id, open}. report_ar_aging's
--     items[].open is that bound for a debit.
--  J. (controller, after the UI review) every amount of a receipt, the receipt amount and each allocation line (invoice_id or debit_id), has at most
--     2 decimals in SDG and in USD, the rule the invoices' payments use (^[0-9]{1,12}(\.[0-9]{1,2})?$): before, an allocation took 4 decimals
--     (33.335 named on a 100.00 invoice left 66.665 open for good) and a USD receipt 4. Refused with the receipt's own codes: amount/invalid,
--     allocations/invalid {line}. The automatic plan (O39 / S29) is unchanged.
--  H. Fix round 1: only customer_receipt_post names a debit. NEW trigger private.voucher_named_debit_guard on vouchers (insert, or an update of
--     draft_allocations) refuses a draft whose allocations hold document_type 'customer_debit' unless customer_receipt_post marked THAT voucher
--     (transaction-local setting mizan.named_debit_voucher = its id, written only there, cleared after posting): the accounting voucher_save_draft /
--     voucher_post path answers VALIDATION_FAILED {field:'allocations', code:'not_allowed', document_type:'customer_debit'}.
--  I. Fix round 1: a named debit's entry cannot be reversed while a POSTED receipt names one of its lines (cancel the receipt first). NEW trigger
--     private.journal_named_debit_guard on journal_entries (posted -> reversed) raises IN_USE {reason:'has_settlements', document_type:
--     'customer_debit'}, the invoices' code; it covers every reversal path (voucher_cancel of a refund voucher, journal reversal; the customer
--     opening undo already refuses earlier, opening_id/not_reversible). Chosen over releasing the settlement silently: the receipt and its result
--     never point at a dead debt.
-- Same signatures, security definer, search_path and grants; changes marked "N6".
set local lock_timeout = '5s';

-- ================================================================ private.settlement_customer_debits + registry (B)
-- Only journal_lines is in FROM, so allocate_settlement's FOR UPDATE locks just the debit line; the customer and entry are read by scalar lookups.
create view private.settlement_customer_debits with (security_invoker = true) as
  select l.id, l.company_id, l.party_id,
         (select c.currency from public.customers c where c.company_id = l.company_id and c.id = l.party_id) as currency,
         case when (select c.currency from public.customers c where c.company_id = l.company_id and c.id = l.party_id) = 'SDG' then 1::numeric
              else l.exchange_rate end as exchange_rate,
         case when (select c.currency from public.customers c where c.company_id = l.company_id and c.id = l.party_id) = 'SDG' then l.debit
              else l.amount_currency end as total,
         coalesce(l.debit > 0
                  and ((select c.currency from public.customers c where c.company_id = l.company_id and c.id = l.party_id) = 'SDG' or l.currency = 'USD')
                  and (select e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
                         from public.journal_entries e where e.company_id = l.company_id and e.id = l.entry_id), false) as is_open
    from public.journal_lines l
   where l.party_type = 'customer';
revoke all on private.settlement_customer_debits from public, anon, authenticated;
insert into private.settlement_sources (document_type, relation, party_type)
values ('customer_debit', 'private.settlement_customer_debits'::regclass, 'customer')
on conflict (document_type) do update set relation = excluded.relation, party_type = excluded.party_type;

-- ================================================================ private.voucher_named_debit_guard (H)
create or replace function private.voucher_named_debit_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if current_setting('mizan.named_debit_voucher', true) is distinct from new.id::text then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'allocations', 'code', 'not_allowed', 'document_type', 'customer_debit')))::text;
  end if;
  return new;
end $$;
revoke execute on function private.voucher_named_debit_guard() from public, anon, authenticated;
create trigger vouchers_named_debit_guard before insert or update of draft_allocations on public.vouchers
  for each row when (jsonb_typeof(new.draft_allocations) = 'array' and new.draft_allocations @> '[{"document_type": "customer_debit"}]'::jsonb)
  execute function private.voucher_named_debit_guard();

-- ================================================================ private.journal_named_debit_guard (I)
create or replace function private.journal_named_debit_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if exists (select 1 from public.journal_lines l
               join public.voucher_allocations a on a.company_id = l.company_id and a.document_type = 'customer_debit' and a.document_id = l.id
               join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id and v.status = 'posted'
              where l.company_id = old.company_id and l.entry_id = old.id) then
    raise exception using errcode = 'P0001', message = 'IN_USE',
      detail = jsonb_build_object('reason', 'has_settlements', 'document_type', 'customer_debit')::text;
  end if;
  return new;
end $$;
revoke execute on function private.journal_named_debit_guard() from public, anon, authenticated;
create trigger journal_entries_named_debit_guard before update of status on public.journal_entries
  for each row when (old.status = 'posted' and new.status = 'reversed')
  execute function private.journal_named_debit_guard();

-- ================================================================ private.customer_open_items (latest earlier body: 20270113000005) (D)
create or replace function private.customer_open_items(p_company uuid, p_customer uuid default null, p_branches uuid[] default null)
returns table (customer_id uuid, kind text, doc_id uuid, doc_date date, due_date date, branch_id uuid, amount numeric, owed numeric)
language plpgsql stable security definer set search_path = ''
as $fn$
begin
  -- Executed dynamically on purpose: the statement is planned with the ACTUAL arguments, so a call for one customer is driven by that customer's
  -- indexes (journal_lines_party_idx, sales_invoices_open_idx, voucher_allocations_document_idx) and a call for the company is one pass; a plan
  -- made for "p_customer is null or ..." could do neither. Per-customer totals are computed ONCE (group by) and joined, never as a subquery per customer.
  return query execute $q$
  with cust as (
    select c.id, c.currency, c.payment_terms_days
      from public.customers c
     where c.company_id = $1 $q$ || case when p_customer is null then '' else 'and c.id = $2' end || $q$),
  inv as (
    select i.customer_id as cid, i.id, i.branch_id, i.balance_due, i.invoice_date,
           coalesce(i.due_date, i.invoice_date + c.payment_terms_days) as due
      from public.sales_invoices i
      join cust c on c.id = i.customer_id
     where i.company_id = $1 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3))),
  al as (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
     where a.company_id = $1 and a.document_type = 'sales_invoice' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and a.document_id in (select x.id from inv x)
     group by a.document_id),
  led as (
    select l.id, l.party_id as cid, l.entry_date, l.branch_id,
           case when c.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
           case when c.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr_amt,
           -- N5: a customer opening line and its due date (a scalar lookup on the lines' primary key, evaluated for opening lines only, so the
           -- plan of the ledger scan is the one of 20270112000004)
           e.source_type = 'customer_opening' as op,
           case when e.source_type = 'customer_opening'
                then (select ol.due_date from public.customer_opening_lines ol
                       where ol.company_id = l.company_id and ol.opening_id = e.source_id and ol.line_no = l.line_no) end as op_due
      from public.journal_lines l
      join cust c on c.id = l.party_id
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where l.company_id = $1 and l.party_type = 'customer'
       and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
       and ($3 is null or l.branch_id = any ($3))),
  -- N6: the named settlements of a non-invoice debit (receipt allocations of document_type 'customer_debit', document_id = the debit's journal
  -- line), of posted vouchers in scope, counted only while that debit is live (its entry posted): a settlement of a debit whose entry was later
  -- reversed is again a credit on account
  ald as (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
     where a.company_id = $1 and a.document_type = 'customer_debit' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and a.document_id in (select y.id from led y where y.dr > 0)
     group by a.document_id),
  -- base = what credits on account may still take (an invoice: its open amount, as released; a debit, N6: its amount less its named settlements);
  -- amt = the item's amount in the result (an invoice: the same; a debit: the line's own amount, as released)
  itm as (
    select x.cid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id,
           greatest(x.balance_due - coalesce(al.amt, 0), 0) as amt, greatest(x.balance_due - coalesce(al.amt, 0), 0) as base
      from inv x left join al on al.document_id = x.id
    union all
    select y.cid, 'debit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end, y.entry_date + c.payment_terms_days),   -- N5: an opening line's own due date, else O38
           y.branch_id, y.dr, greatest(y.dr - coalesce(ad.amt, 0), 0)
      from led y join cust c on c.id = y.cid left join ald ad on ad.document_id = y.id
     where y.dr > 0),
  ledc as (select y.cid, sum(y.cr_amt) as cr from led y group by y.cid),
  alc as (select x.cid, sum(al.amt) as amt from al join inv x on x.id = al.document_id group by x.cid),
  alcd as (select y.cid, sum(ad.amt) as amt from ald ad join led y on y.id = ad.document_id group by y.cid),   -- N6
  cru as (
    select c.id as cid, greatest(coalesce(lc.cr, 0) - coalesce(ac.amt, 0) - coalesce(ad.amt, 0), 0) as u
      from cust c left join ledc lc on lc.cid = c.id left join alc ac on ac.cid = c.id left join alcd ad on ad.cid = c.id),
  -- the named settlements first (in base), then U oldest first down the items (N6: over base)
  ow as (
    select t.cid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt, t.base,
           greatest(t.base - greatest(cru.u - coalesce(sum(t.base) over (partition by t.cid order by t.due nulls last, t.dt, t.id
                                                                          rows between unbounded preceding and 1 preceding), 0), 0), 0) as owed
      from itm t join cru on cru.cid = t.cid
     where t.base > 0),
  ab as (select o.cid, sum(o.base - o.owed) as absorbed from ow o group by o.cid)
  select z.cid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.cid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed from ow o
          union all
          select cru.cid, 'credit'::text, null::uuid, null::date, null::date, null::uuid, cru.u, cru.u - coalesce(ab.absorbed, 0)
            from cru left join ab on ab.cid = cru.cid
           where cru.u - coalesce(ab.absorbed, 0) > 0) z
   order by z.cid, (z.kind = 'credit'), z.due nulls last, z.dt, z.id
  $q$ using p_company, p_customer, p_branches;
end
$fn$;
revoke execute on function private.customer_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;

-- ================================================================ private.customer_receipt_result (latest earlier body: 20270112000004) (E)
create or replace function private.customer_receipt_result(p_company uuid, p_voucher uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', v.id, 'number', v.number, 'status', v.status, 'customer_id', v.party_id, 'receipt_date', v.voucher_date,
    'cash_account_id', v.cash_account_id, 'currency', v.currency, 'amount', v.amount, 'exchange_rate', v.exchange_rate,
    'amount_base', v.amount_base, 'journal_entry_id', v.journal_entry_id,
    'allocations', coalesce(al.list, '[]'::jsonb),
    'debit_allocations', coalesce(dl.list, '[]'::jsonb),                                                  -- N6
    'unallocated', v.amount - case when v.currency = 'USD' then al.usd + dl.usd
                                   else al.sdg + dl.sdg + coalesce(private.round_money((al.usd + dl.usd) * coalesce(al.rate_usd, dl.rate_usd)), 0) end,
    'fx_diff_base', al.fx + dl.fx,
    'warnings', '[]'::jsonb)
    from public.vouchers v
    cross join lateral (
      select jsonb_agg(jsonb_build_object('invoice_id', a.document_id, 'number', i.number, 'currency', a.currency, 'amount', a.amount,
                                          'rate_doc', a.rate_doc, 'rate_pay', a.rate_pay, 'fx_diff_base', a.fx_diff_base)
                       order by coalesce(i.due_date, i.invoice_date + c.payment_terms_days) nulls last, i.invoice_date, i.posted_at, i.number collate "C", i.id) as list,
             coalesce(sum(a.amount) filter (where a.currency = 'SDG'), 0) as sdg,
             coalesce(sum(a.amount) filter (where a.currency = 'USD'), 0) as usd,
             max(a.rate_pay) filter (where a.currency = 'USD') as rate_usd,
             coalesce(sum(a.fx_diff_base), 0) as fx
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
        join public.customers c on c.company_id = i.company_id and c.id = i.customer_id
       where a.company_id = v.company_id and a.voucher_id = v.id and a.document_type = 'sales_invoice') al
    -- N6: the named non-invoice debits it settles (document_type 'customer_debit', document_id = the debit's journal line)
    cross join lateral (
      select jsonb_agg(jsonb_build_object('debit_id', a.document_id, 'source_type', e.source_type, 'doc_date', l.entry_date, 'currency', a.currency,
                                          'amount', a.amount, 'rate_doc', a.rate_doc, 'rate_pay', a.rate_pay, 'fx_diff_base', a.fx_diff_base)
                       order by l.entry_date, l.id) as list,
             coalesce(sum(a.amount) filter (where a.currency = 'SDG'), 0) as sdg,
             coalesce(sum(a.amount) filter (where a.currency = 'USD'), 0) as usd,
             max(a.rate_pay) filter (where a.currency = 'USD') as rate_usd,
             coalesce(sum(a.fx_diff_base), 0) as fx
        from public.voucher_allocations a
        join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
        join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
       where a.company_id = v.company_id and a.voucher_id = v.id and a.document_type = 'customer_debit') dl
   where v.company_id = p_company and v.id = p_voucher
$$;
revoke execute on function private.customer_receipt_result(uuid, uuid) from public, anon, authenticated;

-- ================================================================ customer_receipt_post (latest earlier body: 20270113000011) (C)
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
  v_ddate date;     -- N6: a named debit's date
  v_owed numeric;   -- N6 fix round 1: what that debit still owes, company-wide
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
       or v_amount <> round(v_amount, 2) then   -- N6 fix (controller): to the cent in SDG and USD, the invoices' payment rule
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
        -- N6: a line names EITHER an invoice (invoice_id) OR a non-invoice debit of the customer (debit_id = its journal line, the key of
        -- private.customer_open_items and of report_ar_aging items)
        if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'amount') is distinct from 'number' or (v_a ? 'invoice_id') = (v_a ? 'debit_id')
           or jsonb_typeof(coalesce(v_a -> 'invoice_id', v_a -> 'debit_id')) is distinct from 'string'
           or coalesce(v_a ->> 'invoice_id', v_a ->> 'debit_id') !~ c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
          continue;
        end if;
        v_inv := coalesce(v_a ->> 'invoice_id', v_a ->> 'debit_id')::uuid;
        v_amt := (v_a ->> 'amount')::numeric;
        if v_amt <= 0 or v_amt <> round(v_amt, 2) or v_amt >= 1000000000000 then   -- N6 fix: at most 2 decimals (invoices are kept to the cent)
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
        elsif v_inv = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'duplicate');
        elsif v_a ? 'debit_id' then
          -- N6: a live non-invoice debit line of THIS customer (an opening line, a refund / payment to him, ...) on a branch the caller covers,
          -- counted in his currency as the open-items rule counts it; the exceeds_open / exceeds_amount checks are allocate_settlement's
          select l.entry_date into v_ddate
            from public.journal_lines l
            join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
           where l.company_id = p_company_id and l.id = v_inv and l.party_type = 'customer' and l.party_id = v_cust_id and l.debit > 0
             and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
             and (v_cust.currency = 'SDG' or l.currency = 'USD')
             and private.can_access_branch(p_company_id, l.branch_id);
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
          elsif v_ddate > v_date then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_debit', 'debit_date', v_ddate);
          elsif v_box_id is not null and v_box.currency <> v_cust.currency then
            -- ruling S29 unchanged: an SDG receipt of a USD customer settles USD invoices only; a USD debit is settled by a USD receipt
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
          else
            -- fix round 1: at most what the debit still OWES (after its named settlements and the credits on account oldest first, company-wide),
            -- so a name never pulls back credit that already paid it
            select o.owed into v_owed from private.customer_open_items(p_company_id, v_cust.id) o where o.kind = 'debit' and o.doc_id = v_inv;
            if v_amt > coalesce(v_owed, 0) then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'exceeds_open', 'document_id', v_inv, 'open', coalesce(v_owed, 0));
            else
              v_list := v_list || jsonb_build_object('document_type', 'customer_debit', 'document_id', v_inv, 'amount', v_amt);
            end if;
          end if;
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
  -- fix round 1 (H): only this receipt may carry 'customer_debit' allocations (private.voucher_named_debit_guard)
  perform set_config('mizan.named_debit_voucher', v_id::text, true);
  insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                               amount, reference, notes, attachment_path, draft_allocations, created_by, client_request_id, request_hash)
  values (v_id, p_company_id, v_box.branch_id, 'receipt', 'draft', v_date, v_box.id, 'customer', v_cust.id, v_box.currency,
          case when v_box.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att,
          case when jsonb_array_length(v_list) > 0 then v_list end, v_uid, v_req, v_hash);
  perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
  -- the rate instant of the receipt date for the conversion; the real time for posted_at (review I-1)
  v_post := private.voucher_post_core(p_company_id, v_id, v_at, clock_timestamp());
  perform set_config('mizan.named_debit_voucher', '', true);                    -- fix round 1 (H): set before the insert above

  return private.customer_receipt_result(p_company_id, v_id) || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzrcp$;
revoke execute on function public.customer_receipt_post(uuid, jsonb) from public, anon;
grant execute on function public.customer_receipt_post(uuid, jsonb) to authenticated;

-- ================================================================ report_ar_aging (latest earlier body: 20270113000011) (F)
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
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed,
                                                  -- N6: the key a receipt allocation names, the debt's origin, and what may still be allocated to it
                                                  'debit_id', case when t.kind = 'debit' then t.doc_id end,
                                                  'source_type', case when t.kind = 'invoice' then 'sales_invoice' else je.source_type end,
                                                  'entry_number', je.number, 'reference', ol.reference, 'currency', f.currency,
                                                  'original', case when t.kind = 'invoice' then si.balance_due else t.amount end,
                                                  'open', case when t.kind = 'invoice'
                                                               then greatest(si.balance_due - private.document_allocated(p_company_id, 'sales_invoice', t.doc_id), 0)
                                                               else coalesce(w.owed, 0) end)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.sales_invoices si on t.kind = 'invoice' and si.company_id = p_company_id and si.id = t.doc_id
                                           left join public.journal_lines jl on t.kind = 'debit' and jl.company_id = p_company_id and jl.id = t.doc_id
                                           left join public.journal_entries je on je.company_id = p_company_id and je.id = jl.entry_id
                                           left join public.customer_opening_lines ol on je.source_type = 'customer_opening' and ol.company_id = p_company_id
                                                                                     and ol.opening_id = je.source_id and ol.line_no = jl.line_no
                                           -- fix round 1: a debit may be named up to what it still owes company-wide (the bound customer_receipt_post checks)
                                           left join private.customer_open_items(p_company_id, f.id) w on t.kind = 'debit' and w.kind = 'debit' and w.doc_id = t.doc_id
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
