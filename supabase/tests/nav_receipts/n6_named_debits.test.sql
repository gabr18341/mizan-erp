-- (Its own test group: the receivables and nav_openings bundles are near the 1.9 MB limit of scripts/db-test-bundle.mjs.)
-- N6 item 2 (migration 20270113000014): a receipt allocation may name a non-invoice debit of the customer ({debit_id, amount}, debit_id = the debit's
-- journal line, the key of private.customer_open_items and of report_ar_aging items). Named settlements count first, the credits on account then go
-- oldest first; statement, aging, check_credit and balance agree; cancelling the receipt restores the debit; S29 and O39 unchanged; receipts of the
-- old shape keep their exact effect (the open items equal the RELEASED query, copied below verbatim from 20270113000005, on such data).
-- Dates do not depend on the calendar (the opening date is the fiscal year's first day; "today" is the company's).
-- Helpers: nav_openings/n5_openings.test.sql (tests.n5o_*), receivables/receipts_rules.test.sql (tests.rcp_*), sales/invoices.test.sql (tests.sinv_*),
-- sales/share_links.test.sql (tests.shr_*),
-- inventory/transfers.test.sql (tests.tr_*), inventory/catalog.test.sql (tests.inv_err).

-- the RELEASED open-items rule (20270113000005, private.customer_open_items), verbatim but for its name: the reference for the old shape
create or replace function tests.n6r_released_items(p_company uuid, p_customer uuid default null, p_branches uuid[] default null)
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
  itm as (
    select x.cid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id,
           greatest(x.balance_due - coalesce(al.amt, 0), 0) as amt
      from inv x left join al on al.document_id = x.id
    union all
    select y.cid, 'debit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end, y.entry_date + c.payment_terms_days),   -- N5: an opening line's own due date, else O38
           y.branch_id, y.dr
      from led y join cust c on c.id = y.cid
     where y.dr > 0),
  ledc as (select y.cid, sum(y.cr_amt) as cr from led y group by y.cid),
  alc as (select x.cid, sum(al.amt) as amt from al join inv x on x.id = al.document_id group by x.cid),
  cru as (
    select c.id as cid, greatest(coalesce(lc.cr, 0) - coalesce(ac.amt, 0), 0) as u
      from cust c left join ledc lc on lc.cid = c.id left join alc ac on ac.cid = c.id),
  ow as (
    select t.cid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt,
           greatest(t.amt - greatest(cru.u - coalesce(sum(t.amt) over (partition by t.cid order by t.due nulls last, t.dt, t.id
                                                                        rows between unbounded preceding and 1 preceding), 0), 0), 0) as owed
      from itm t join cru on cru.cid = t.cid
     where t.amt > 0),
  ab as (select o.cid, sum(o.amt - o.owed) as absorbed from ow o group by o.cid)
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

-- open items as text, new rule: kind:due:amount:owed (credits too), ordered
create or replace function tests.n6r_items(c uuid, p_cust uuid, p_br uuid[] default null)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(string_agg(o.kind || ':' || coalesce(o.due_date::text, '-') || ':' || trim_scale(o.amount) || ':' || trim_scale(o.owed), ' '
                                     order by o.customer_id, (o.kind = 'credit'), o.due_date nulls last, o.doc_date, o.kind collate "C", o.doc_id), '')
            from private.customer_open_items(c, p_cust, p_br) o);
end $$;

-- the opening's debit lines (journal line ids) by line_no
create or replace function tests.n6r_lines(p_opening jsonb)
returns uuid[] language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select array_agg(l.id order by l.line_no) from public.journal_lines l
           where l.entry_id = (p_opening ->> 'entry_id')::uuid and l.party_type = 'customer');
end $$;

-- a posted payment voucher (a refund) of p_amount to the customer from the SDG box; returns its debit line on the customer
create or replace function tests.n6r_refund(r jsonb, p_cust uuid, p_amount numeric)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := (public.voucher_save_draft(tests.tr_k(r, 'company'), jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'amount', p_amount,
          'party_type', 'customer', 'party_id', p_cust)) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_post(tests.tr_k(r, 'company'), v);
  perform tests.as_postgres();
  return (select l.id from public.vouchers x join public.journal_lines l on l.entry_id = x.journal_entry_id and l.party_type = 'customer' where x.id = v);
end $$;

create or replace function tests.n6r_al(p_debit uuid, p_amount numeric)
returns jsonb language sql immutable as $$ select jsonb_build_object('debit_id', p_debit, 'amount', p_amount) $$;

-- ------------------------------------------------------------------ n6_06 a receipt names an opening line and a refund; named first, then oldest first
create or replace function tests.test_n6_06_named_debits_sdg()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n606@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid := tests.tr_k(r, 'n'); od date := (r ->> 'od')::date;
  td date := (r ->> 'today')::date; op jsonb; l uuid[]; v_ref uuid; v_inv uuid; v_idate date; rc jsonb; rc2 jsonb; g jsonb; it jsonb; e jsonb; rw record;
begin
  -- the first line falls due a day before what is made today, so it is the oldest debt on 1 January too, when today = od
  op := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'n', jsonb_build_array(jsonb_build_object('amount', 1000, 'reference', 'F-9', 'due_date', od + 29),
                                                                         jsonb_build_object('amount', 500, 'due_date', od + 60))));
  l := tests.n6r_lines(op);
  v_inv := tests.rcp_inv(r, n, 300);
  v_ref := tests.n6r_refund(r, n, 250);
  perform tests.as_postgres();
  v_idate := (select invoice_date from public.sales_invoices where id = v_inv);
  -- the open-debts list of the collect screen: report_ar_aging items of the customer
  g := tests.rcp_aging(r, 'user', jsonb_build_object('customer_id', n));
  select x into it from jsonb_array_elements(g -> 'rows' -> 0 -> 'items') x where x ->> 'debit_id' = l[1]::text;
  return next is(it - 'days_past_due' - 'due_date' - 'doc_date' - 'entry_number',
                 jsonb_build_object('kind', 'debit', 'invoice_id', null, 'number', null, 'amount', 1000, 'owed', 1000, 'debit_id', l[1],
                                    'source_type', 'customer_opening', 'reference', 'F-9', 'currency', 'SDG', 'original', 1000, 'open', 1000),
                 'aging items carry the debit key, its source, reference, currency, original and open amount');
  return next ok((it ->> 'entry_number') is not null, '... and the entry number');
  return next is((select string_agg(coalesce(x ->> 'debit_id', x ->> 'invoice_id') || '/' || (x ->> 'source_type'), ' ' order by x ->> 'source_type' collate "C")
                    from jsonb_array_elements(g -> 'rows' -> 0 -> 'items') x),
                 l[1] || '/customer_opening ' || l[2] || '/customer_opening ' || v_inv || '/sales_invoice ' || v_ref || '/voucher',
                 '... the openings, the invoice and the refund (a payment voucher to him) are listed');
  -- name the NEWER opening line and the refund, 700 for 750 named + nothing: 500 + 200 of the refund
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 700, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(l[2], 500), tests.n6r_al(v_ref, 200)))));
  return next is(jsonb_array_length(rc -> 'allocations') || ':' || trim_scale((rc ->> 'unallocated')::numeric) || ':' || trim_scale((rc ->> 'fx_diff_base')::numeric), '0:0:0',
                 'a receipt of 700 naming two debits: no invoice allocation, nothing on account');
  return next is((select string_agg((x ->> 'debit_id') || ':' || trim_scale((x ->> 'amount')::numeric) || ':' || (x ->> 'source_type'), ' ' order by x ->> 'doc_date', x ->> 'debit_id')
                    from jsonb_array_elements(rc -> 'debit_allocations') x),
                 (select string_agg(k, ' ' order by d, k) from (values (l[2] || ':500:customer_opening', od), (v_ref || ':200:voucher', td)) v(k, d)),
                 '... its debit_allocations');
  return next is(tests.n6r_items(c, n), (select string_agg(k, ' ' order by d, dt, k collate "C") from (values ('debit:' || (od + 29) || ':1000:1000', od + 29, od),
                   ('invoice:' || (v_idate + 30) || ':300:300', v_idate + 30, v_idate), ('debit:' || (td + 30) || ':250:50', td + 30, td)) v(k, d, dt)),
                 'THAT line is settled (gone), the refund owes 50, the older line and the invoice untouched');
  return next is(tests.rcp_eq(r, 'user', n), array[1350, 1350, 1350]::numeric[], 'aging = statement = balance');
  perform tests.as_postgres();
  return next is((private.check_credit(c, n, 0) ->> 'balance')::numeric, 1350::numeric, 'check_credit agrees');
  -- named first, then on account oldest first: 400 naming the refund's 50, 350 on account -> the oldest line
  rc2 := tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 400, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(v_ref, 50)))));
  return next is(trim_scale((rc2 ->> 'unallocated')::numeric), 350::numeric, 'a receipt of 400 naming the refund''s last 50: 350 on account');
  return next is(tests.n6r_items(c, n), 'debit:' || (od + 29) || ':1000:650 invoice:' || (v_idate + 30) || ':300:300',
                 '... the refund is settled, the 350 goes to the oldest debt');
  return next is(tests.rcp_eq(r, 'user', n), array[950, 950, 950]::numeric[], 'aging = statement = balance');
  -- the open bound: what is not yet named, whatever on-account credit absorbed; the opening cannot be undone once named
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 1001, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(l[1], 1001)))));
  return next ok(e -> 'detail' -> 'errors' @> jsonb_build_array(jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'document_id', l[1])),
                 'more than the line''s open amount: exceeds_open');
  e := tests.n5o_undo_err(r, 'user', (op ->> 'id')::uuid);
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"opening_id","code":"not_reversible","reason":"collected"}]', 'a named settlement makes the opening not reversible');
  -- cancelling the receipt restores the named debts
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, (rc ->> 'id')::uuid, 'خطأ');
  return next is(tests.n6r_items(c, n), (select string_agg(k, ' ' order by d, dt, k collate "C") from (values ('debit:' || (od + 29) || ':1000:650', od + 29, od), ('debit:' || (od + 60) || ':500:500', od + 60, od),
                   ('invoice:' || (v_idate + 30) || ':300:300', v_idate + 30, v_idate), ('debit:' || (td + 30) || ':250:200', td + 30, td)) v(k, d, dt)),
                 'the cancelled receipt gives the opening line and the refund back (the second receipt stays: 50 named on the refund, 350 on the oldest)');
  return next is(tests.rcp_eq(r, 'user', n), array[1650, 1650, 1650]::numeric[], 'aging = statement = balance');
  -- refusals
  for rw in select * from (values
      (jsonb_build_array(jsonb_build_object('invoice_id', v_inv, 'debit_id', l[1], 'amount', 1)), '[{"line":1,"field":"allocations","code":"invalid"}]'::jsonb, 'both keys'),
      (jsonb_build_array(jsonb_build_object('amount', 1)), '[{"line":1,"field":"allocations","code":"invalid"}]'::jsonb, 'no key'),
      (jsonb_build_array(jsonb_build_object('debit_id', 'x', 'amount', 1)), '[{"line":1,"field":"allocations","code":"invalid"}]'::jsonb, 'a malformed key'),
      (jsonb_build_array(tests.n6r_al(l[1], 0)), '[{"line":1,"field":"allocations","code":"invalid"}]'::jsonb, 'a zero amount'),
      (jsonb_build_array(tests.n6r_al(l[1], 1), tests.n6r_al(l[1], 1)), '[{"line":2,"field":"allocations","code":"duplicate"}]'::jsonb, 'the same debit twice'),
      (jsonb_build_array(tests.n6r_al(gen_random_uuid(), 1)), '[{"line":1,"field":"allocations","code":"not_found"}]'::jsonb, 'an unknown debit'),
      (jsonb_build_array(tests.n6r_al((select id from public.journal_lines where party_id = n and party_type = 'customer' and credit > 0 limit 1), 1)),
       '[{"line":1,"field":"allocations","code":"not_found"}]'::jsonb, 'a credit line'),
      (jsonb_build_array(tests.n6r_al((select jl.id from public.sales_invoices si join public.journal_entries je on je.source_type = 'sales_invoice' and je.source_id = si.id
                                         join public.journal_lines jl on jl.entry_id = je.id and jl.party_type = 'customer' where si.id = v_inv limit 1), 1)),
       '[{"line":1,"field":"allocations","code":"not_found"}]'::jsonb, 'an invoice''s own ledger line (name the invoice instead)')) t(al, err, what) loop
    e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 1, jsonb_build_object('allocations', rw.al)));
    return next is(e -> 'detail' -> 'errors', rw.err, 'refused: ' || rw.what);
  end loop;
  -- another customer's debit; a debit dated after a back-dated receipt
  op := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'cc', '[{"amount": 80}]'::jsonb));
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 1, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al((tests.n6r_lines(op))[1], 1)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"allocations","code":"not_found"}]'::jsonb, 'refused: another customer''s debit');
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 1, jsonb_build_object('receipt_date', td - 1, 'allocations', jsonb_build_array(tests.n6r_al(v_ref, 1)))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'allocations', 'code', 'before_debit', 'debit_date', td)),
                 'refused: a receipt dated before the debit (before_debit)');
end $$;

-- ------------------------------------------------------------------ n6_07 USD: a USD receipt names the USD opening (exchange difference as an invoice); S29
create or replace function tests.test_n6_07_named_debit_usd()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n607@x.test'); c uuid := tests.tr_k(r, 'company'); nu uuid := tests.tr_k(r, 'nu'); op jsonb; l uuid[]; rc jsonb; e jsonb;
begin
  op := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'nu', '[{"amount": 100}, {"amount": 40}]'::jsonb));
  l := tests.n6r_lines(op);
  -- S29 unchanged: an SDG receipt of the USD customer cannot name the USD debit
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, nu, 10000, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(l[2], 10)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"allocations","code":"currency_mismatch"}]'::jsonb, 'an SDG receipt naming a USD debit: currency_mismatch (S29)');
  -- the rate moves from 2650 to 2700; a USD receipt names the SECOND line: settled, with the exchange difference booked as for an invoice
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, nu, 40, jsonb_build_object('cash_account_id', r -> 'usdbox', 'currency', 'USD',
                                                                                 'allocations', jsonb_build_array(tests.n6r_al(l[2], 40)))));
  return next is(trim_scale((rc ->> 'unallocated')::numeric) || ':' || trim_scale((rc ->> 'fx_diff_base')::numeric) || ':' || (rc -> 'debit_allocations' -> 0 ->> 'currency'),
                 '0:2000:USD', 'a USD receipt of 40 names the 40 line: nothing on account, a 2,000 SDG gain (40 x 50)');
  perform tests.as_postgres();
  return next is((select string_agg(a.code || ':' || trim_scale(jl.debit) || ':' || trim_scale(jl.credit), ' ' order by jl.line_no)
                    from public.journal_lines jl join public.accounts a on a.id = jl.account_id
                   where jl.entry_id = (rc ->> 'journal_entry_id')::uuid and a.system_key = 'fx_gain'), (select code from public.accounts where company_id = c and system_key = 'fx_gain') || ':0:2000',
                 '... credited to fx_gain');
  return next is(tests.n6r_items(c, nu), 'debit:' || ((r ->> 'od')::date + 30) || ':100:100', 'the 40 line is settled, the 100 line untouched');
  return next is(tests.rcp_eq(r, 'user', nu), array[100, 100, 100]::numeric[], 'aging = statement = balance (USD)');
end $$;

-- ------------------------------------------------------------------ n6_08 the old shape: receipts posted as before keep their exact effect
create or replace function tests.test_n6_08_old_shape_unchanged()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n608@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid := tests.tr_k(r, 'n'); cc uuid := tests.tr_k(r, 'cc');
  v1 uuid; v2 uuid; v3 uuid; rc jsonb; v_main uuid := tests.tr_k(r, 'main');
begin
  -- a mix of every released shape: openings, invoices, a refund, explicit and automatic receipts, partial and on account
  -- The released rule orders debts of one due date and one date by their random ids, so it defines no "owed" for a tie that the money on account
  -- reaches. On the fiscal year's first day (today = the opening date) the openings, invoices and refund would all tie. The first opening line has
  -- an earlier due date of its own: it is the oldest debt on every day, and it alone takes all of n's 650 on account (the second line keeps the default).
  perform tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'n', jsonb_build_array(
    jsonb_build_object('amount', 1000, 'due_date', (r ->> 'od')::date + 10), jsonb_build_object('amount', 200))));
  v1 := tests.rcp_inv(r, n, 300); v2 := tests.rcp_inv(r, n, 450); v3 := tests.rcp_inv(r, cc, 900);
  perform tests.n6r_refund(r, n, 120);
  perform tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 650));
  perform tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 200, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', v2, 'amount', 200)))));
  perform tests.rcp_post(r, 'user', tests.rcp_pl(r, cc, 1200));
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, cc, 100, jsonb_build_object('allocations', '[]'::jsonb)));
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    (select * from private.customer_open_items(c) except all select * from tests.n6r_released_items(c))
                    union all
                    (select * from tests.n6r_released_items(c) except all select * from private.customer_open_items(c))) x), 0,
                 'company-wide: the open items equal the released rule row for row');
  return next is((select count(*)::int from (
                    (select * from private.customer_open_items(c, n, array[v_main]) except all select * from tests.n6r_released_items(c, n, array[v_main]))
                    union all
                    (select * from tests.n6r_released_items(c, n, array[v_main]) except all select * from private.customer_open_items(c, n, array[v_main]))) x), 0,
                 'one customer, one branch: equal too');
  return next ok((select count(*) from private.customer_open_items(c)) >= 5, '... over a non-trivial set');
  return next is(rc -> 'debit_allocations', '[]'::jsonb, 'an old-shape receipt result: debit_allocations is empty');
  return next is(trim_scale((rc ->> 'unallocated')::numeric), 100::numeric, '... and its unallocated is unchanged');
end $$;

-- ------------------------------------------------------------------ n6_10 fix round 1: owed cap, scope, USD bound, guards, branch view, share page
create or replace function tests.test_n6_10_bounds_guards_share()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n610@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid := tests.tr_k(r, 'n'); od date := (r ->> 'od')::date;
  op jsonb; l uuid[]; v_ref uuid; v_refv uuid; rc jsonb; e jsonb; g jsonb; v_boxb uuid; v_tok text; pv jsonb;
begin
  op := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'n', jsonb_build_array(jsonb_build_object('amount', 1000, 'reference', 'OLD-7', 'due_date', od + 29))));
  l := tests.n6r_lines(op);
  -- an automatic receipt of 300 goes on account to the opening (O39): it owes 700, so at most 700 may be named
  perform tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 300));
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 800, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(l[1], 800)))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'allocations', 'code', 'exceeds_open', 'document_id', l[1], 'open', 700)),
                 'naming more than the debit still owes: exceeds_open {open: owed}');
  g := tests.rcp_aging(r, 'user', jsonb_build_object('customer_id', n));
  return next is((select (x ->> 'open')::numeric from jsonb_array_elements(g -> 'rows' -> 0 -> 'items') x where x ->> 'debit_id' = l[1]::text), 700::numeric,
                 'aging items[].open of a debit = what it owes');
  -- a debit of a branch outside the caller's scope: not_found
  perform tests.as_postgres();
  select id into v_boxb from public.cash_accounts where company_id = c and branch_id = tests.tr_k(r, 'b') and kind = 'cash' and currency = 'SDG' order by created_at limit 1;
  e := tests.rcp_err(r, 'bm_u', tests.rcp_pl(r, n, 10, jsonb_build_object('cash_account_id', v_boxb, 'allocations', jsonb_build_array(tests.n6r_al(l[1], 10)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"allocations","code":"not_found"}]'::jsonb, 'a debit on a branch the caller does not cover: not_found');
  -- the accounting voucher path cannot name a customer debit
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c,
         jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box', 'amount', 10, 'party_type', 'customer', 'party_id', n,
                            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'customer_debit', 'document_id', l[1], 'amount', 10)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"allocations","code":"not_allowed","document_type":"customer_debit"}]'::jsonb,
                 'voucher_save_draft naming a customer_debit: allocations/not_allowed');
  -- a named refund cannot be reversed while the receipt stands; after the receipt is cancelled it can
  v_ref := tests.n6r_refund(r, n, 250);
  perform tests.as_postgres();
  v_refv := (select e.source_id from public.journal_lines jl join public.journal_entries e on e.id = jl.entry_id where jl.id = v_ref);
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 250, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(v_ref, 250)))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.voucher_cancel(%L, %L, 'خطأ')$q$, c, v_refv));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'reason'), 'IN_USE:has_settlements', 'cancelling a refund a receipt names: IN_USE has_settlements');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, (rc ->> 'id')::uuid, 'خطأ');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.voucher_cancel(c, v_refv, 'خطأ') ->> 'status', 'cancelled', '... after the receipt is cancelled, the refund can be');
  -- USD: the bound is the USD owed
  op := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'nu', '[{"amount": 100}]'::jsonb));
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'nu'), 150, jsonb_build_object('cash_account_id', r -> 'usdbox', 'currency', 'USD',
         'allocations', jsonb_build_array(tests.n6r_al((tests.n6r_lines(op))[1], 150)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"line":1,"field":"allocations","code":"exceeds_open","open":100}]', 'USD: naming 150 of a 100 debit: exceeds_open');
  -- branch-scoped aging: a main-branch receipt naming a branch-B opening (the released KNOWN LIMIT, as for invoices); the company view is exact
  op := tests.n5o_set(r, 'acc_u', jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc', 'branch_id', r ->> 'b', 'lines', '[{"amount": 400}]'::jsonb));
  perform tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'cc'), 400, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al((tests.n6r_lines(op))[1], 400)))));
  return next is(tests.rcp_eq(r, 'user', tests.tr_k(r, 'cc')), array[0, 0, 0]::numeric[], 'company view: aging = statement = balance = 0');
  g := tests.rcp_aging(r, 'user', jsonb_build_object('customer_id', r ->> 'cc', 'branch_ids', jsonb_build_array(r ->> 'main')));
  return next is((g -> 'rows' -> 0 ->> 'credit')::numeric, 400::numeric, 'main-branch view: the receipt is a credit there (the debit is B''s)');
  g := tests.rcp_aging(r, 'user', jsonb_build_object('customer_id', r ->> 'cc', 'branch_ids', jsonb_build_array(r ->> 'b')));
  return next is((g -> 'rows' -> 0 ->> 'balance')::numeric, 400::numeric, 'B view: the opening still owed there (the settling receipt is main''s)');
  -- the share page of a receipt naming a debt: debit_allocations and on_account, no internal id, read by anon
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 1000, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al(l[1], 700)))));
  v_tok := tests.shr_create(r, 'user', 'customer_receipt', (rc ->> 'id')::uuid);
  pv := tests.shr_view(v_tok);
  return next is(pv -> 'debit_allocations', jsonb_build_array(jsonb_build_object('kind', 'opening_balance', 'date', od, 'reference', 'OLD-7', 'currency', 'SDG', 'amount', 700)),
                 'anon: the share page lists the opening it settled (kind, date, reference, amount)');
  return next is(trim_scale((pv ->> 'on_account')::numeric) || ':' || (pv -> 'allocations')::text, '300:[]', '... and 300 on account, apart; no invoice');
  return next ok(position(l[1]::text in pv::text) = 0 and position(n::text in pv::text) = 0, '... with no internal id');
end $$;

-- ------------------------------------------------------------------ n6_11 (controller) amounts to the cent: allocations and the receipt amount
create or replace function tests.test_n6_11_cent_precision()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n611@x.test'); n uuid := tests.tr_k(r, 'n'); op jsonb; v_inv uuid; e jsonb;
begin
  op := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'n', '[{"amount": 100}]'::jsonb));
  v_inv := tests.rcp_inv(r, n, 100);
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 33.34, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', v_inv, 'amount', 33.335)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"allocations","code":"invalid"}]'::jsonb, '33.335 named on an invoice: allocations/invalid');
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 33.34, jsonb_build_object('allocations', jsonb_build_array(tests.n6r_al((tests.n6r_lines(op))[1], 33.335)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"allocations","code":"invalid"}]'::jsonb, '33.335 named on a debit: allocations/invalid');
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, n, 33.335));
  return next is(e -> 'detail' -> 'errors', '[{"field":"amount","code":"invalid"}]'::jsonb, 'a receipt of 33.335: amount/invalid');
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'nu'), 10.005, jsonb_build_object('cash_account_id', r -> 'usdbox', 'currency', 'USD')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"amount","code":"invalid"}]'::jsonb, 'a USD receipt of 10.005: amount/invalid (to the cent in USD too)');
  return next is(trim_scale((tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 33.34, jsonb_build_object('allocations',
                   jsonb_build_array(jsonb_build_object('invoice_id', v_inv, 'amount', 33.34))))) -> 'allocations' -> 0 ->> 'amount')::numeric), 33.34::numeric,
                 '33.34 is accepted');
end $$;
