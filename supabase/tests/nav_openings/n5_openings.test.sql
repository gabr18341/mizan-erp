-- (Its own test group: the nav bundle is close to the 1.9 MB limit of scripts/db-test-bundle.mjs.)
-- N5 item 5 (migration 20270113000005): customer opening balances. customer_opening_set posts Dr ar (party = the customer) / Cr opening_balance on the
-- opening date; the opening shows in the statement, the balance, private.customer_open_items (aging, credit check; due on its own date), is
-- collected by receipts (credit on account), and is undone by the owner while no credit touched it. Dates do not depend on the calendar: the
-- opening date is read from the company's current fiscal year.
-- Helpers: receipts_rules.test.sql (tests.rcp_*), invoices.test.sql (tests.sinv_*), transfers.test.sql (tests.tr_*), catalog.test.sql (tests.inv_err).

create or replace function tests.n5o_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.rcp_new(p_email); c uuid := tests.tr_k(r, 'company'); v_acc uuid; v_tz text;
begin
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.' || p_email);
  perform tests.add_member(c, v_acc, 'accountant', null);
  select timezone into v_tz from public.companies where id = c;
  return r || jsonb_build_object('acc_u', v_acc,
    'od', (select f.start_date from public.fiscal_years f where f.company_id = c and f.start_date <= (now() at time zone v_tz)::date
                                                          and f.end_date >= (now() at time zone v_tz)::date),
    'today', (now() at time zone v_tz)::date);
end $$;

create or replace function tests.n5o_set(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.customer_opening_set(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.n5o_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.customer_opening_set(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

create or replace function tests.n5o_undo_err(r jsonb, p_user text, p_id uuid, p_reason text default 'خطأ إدخال')
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.customer_opening_undo(%L, %L, %L)$q$, tests.tr_k(r, 'company'), p_id, p_reason));
end $$;

create or replace function tests.n5o_pl(r jsonb, p_cust text, p_lines jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> p_cust, 'branch_id', r ->> 'main', 'lines', p_lines) $$;

-- the customer's open items: kind:due_date:amount:owed, oldest first
create or replace function tests.n5o_items(r jsonb, p_cust text)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(string_agg(o.kind || ':' || coalesce(o.due_date::text, '-') || ':' || trim_scale(o.amount) || ':' || trim_scale(o.owed), ' '
                                     order by o.due_date nulls last, o.doc_date, o.doc_id), '')
            from private.customer_open_items(tests.tr_k(r, 'company'), tests.tr_k(r, p_cust)) o);
end $$;

-- what the customer still owes over the open items (credits excluded)
create or replace function tests.n5o_owed(r jsonb, p_cust text)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(sum(o.owed), 0) from private.customer_open_items(tests.tr_k(r, 'company'), tests.tr_k(r, p_cust)) o where o.kind <> 'credit');
end $$;

-- ------------------------------------------------------------------ 09 set: the entry, the statement, the open items, the aging, replay and refusals
create or replace function tests.test_n5_09_opening_set()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n509@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date; td date := (r ->> 'today')::date;
  p jsonb; o jsonb; o2 jsonb; e jsonb; s jsonb; g jsonb; rw record;
begin
  p := tests.n5o_pl(r, 'n', jsonb_build_array(jsonb_build_object('amount', 1000, 'reference', ' F-1 '),
                                              jsonb_build_object('amount', 500.5, 'due_date', od + 60)));
  o := tests.n5o_set(r, 'acc_u', p);
  return next is(o - 'id' - 'entry_id' - 'lines',
                 jsonb_build_object('status', 'posted', 'customer_id', r -> 'n', 'branch_id', r -> 'main', 'entry_date', od, 'currency', 'SDG',
                                    'amount', 1500.5, 'exchange_rate', 1, 'amount_base', 1500.5),
                 'an accountant sets the opening of an SDG customer: posted on the opening date (the first day of the fiscal year)');
  return next is(o -> 'lines', jsonb_build_array(jsonb_build_object('line_no', 1, 'amount', 1000, 'due_date', null, 'reference', 'F-1'),
                                                 jsonb_build_object('line_no', 2, 'amount', 500.5, 'due_date', od + 60, 'reference', null)),
                 '... with its lines (reference trimmed)');
  return next is(tests.sinv_lines((o ->> 'entry_id')::uuid), 'ar:D:1000 ar:D:500.5 opening_balance:C:1500.5', 'the entry: Dr ar per line / Cr opening balance');
  perform tests.as_postgres();
  return next is((select source_type || ':' || entry_date from public.journal_entries where id = (o ->> 'entry_id')::uuid), 'customer_opening:' || od,
                 'source customer_opening, dated the opening date');
  return next is((select count(*)::int from public.journal_lines where entry_id = (o ->> 'entry_id')::uuid and party_type = 'customer' and party_id = tests.tr_k(r, 'n')), 2,
                 'the ar lines carry the customer');
  -- statement, balance, open items, aging, credit check
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.customer_statement(c, tests.tr_k(r, 'n'));
  return next is((s ->> 'closing_balance')::numeric, 1500.5, 'the statement shows it');
  return next is((select string_agg(q ->> 'source_type', ',') from jsonb_array_elements(s -> 'rows') q), 'customer_opening,customer_opening', '... as customer_opening rows');
  return next is(tests.n5o_items(r, 'n'), 'debit:' || (od + 30) || ':1000:1000 debit:' || (od + 60) || ':500.5:500.5',
                 'open items: due on the line''s own date, else opening date + the customer''s terms (O38: 30 days)');
  return next is(tests.rcp_eq(r, 'user', tests.tr_k(r, 'n')), array[1500.5, 1500.5, 1500.5]::numeric[], 'aging = statement = balance');
  g := tests.rcp_aging(r, 'user', jsonb_build_object('customer_id', r -> 'n'));
  return next is((g -> 'rows' -> 0 ->> 'not_due')::numeric + (g -> 'rows' -> 0 ->> 'overdue')::numeric, 1500.5, 'the aging buckets hold it all');
  return next is((g -> 'rows' -> 0 ->> 'overdue')::numeric, case when td > od + 60 then 1500.5 when td > od + 30 then 1000 else 0 end,
                 'overdue = the lines whose due date has passed');
  perform tests.as_postgres();
  return next is((private.check_credit(c, tests.tr_k(r, 'n'), 0) ->> 'overdue')::boolean, td > od + 30, 'the credit check sees it overdue after opening date + terms');
  -- replay, conflict, another user, a second opening
  o2 := tests.n5o_set(r, 'acc_u', p);
  return next is(o2, o || '{"replayed": true}'::jsonb, 'the same request replays the stored result');
  e := tests.n5o_err(r, 'acc_u', p || '{"lines": [{"amount": 1}]}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request with other lines: conflict');
  e := tests.n5o_err(r, 'user', p);
  return next is(e ->> 'code', 'DUPLICATE', 'the same request by another user: DUPLICATE');
  e := tests.n5o_err(r, 'acc_u', tests.n5o_pl(r, 'n', '[{"amount": 5}]'::jsonb));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'customer_id', 'code', 'already_opened', 'opening_id', o -> 'id')),
                 'one live opening per customer');
  -- refusals
  for rw in select * from (values
      (tests.n5o_pl(r, 'cash_cust', '[{"amount": 5}]'::jsonb), '[{"field":"customer_id","code":"cash_customer"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 0}]'::jsonb), '[{"line":1,"field":"amount","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": -250}]'::jsonb), '[{"line":1,"field":"amount","code":"credit_not_supported"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 1.234}]'::jsonb), '[{"line":1,"field":"amount","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": "5"}]'::jsonb), '[{"line":1,"field":"amount","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', jsonb_build_array(jsonb_build_object('due_date', od))), '[{"line":1,"field":"amount","code":"required"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', jsonb_build_array(jsonb_build_object('amount', 5, 'due_date', od + 4000))), '[{"line":1,"field":"due_date","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 5, "due_date": "01/02/2026"}]'::jsonb), '[{"line":1,"field":"due_date","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', jsonb_build_array(jsonb_build_object('amount', 5, 'reference', repeat('x', 61)))), '[{"line":1,"field":"reference","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 5, "note": "x"}]'::jsonb), '[{"line":1,"field":"note","code":"unknown"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[]'::jsonb), '[{"field":"lines","code":"invalid"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', (select jsonb_agg(jsonb_build_object('amount', 1)) from generate_series(1, 201))), '[{"field":"lines","code":"too_many","max":200}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 5}]'::jsonb) - 'branch_id', '[{"field":"branch_id","code":"required"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 5}]'::jsonb) || '{"memo": "x"}'::jsonb, '[{"field":"memo","code":"unknown"}]'::jsonb),
      (jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', gen_random_uuid(), 'branch_id', r -> 'main', 'lines', '[{"amount": 5}]'::jsonb),
       '[{"field":"customer_id","code":"not_found"}]'::jsonb),
      (tests.n5o_pl(r, 'cc', '[{"amount": 5}]'::jsonb) - 'request_id', '[{"field":"request_id","code":"required"}]'::jsonb)) t(pl, err) loop
    e := tests.n5o_err(r, 'acc_u', rw.pl);
    return next is(e -> 'detail' -> 'errors', rw.err, 'refused: ' || left((rw.pl - 'request_id' - 'customer_id' - 'branch_id')::text, 70));
  end loop;
  -- an inactive customer, the USD precision
  perform tests.as_postgres();
  update public.customers set is_active = false where id = tests.tr_k(r, 'cc');
  e := tests.n5o_err(r, 'acc_u', tests.n5o_pl(r, 'cc', '[{"amount": 5}]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"inactive"}]'::jsonb, 'an inactive customer: refused');
  e := tests.n5o_err(r, 'acc_u', tests.n5o_pl(r, 'nu', '[{"amount": 1.234}]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"amount","code":"invalid"}]'::jsonb, 'USD: at most 2 decimals (N6 ruling: to the cent)');
  e := tests.n5o_err(r, 'acc_u', tests.n5o_pl(r, 'cc', '[{"amount": 33.335}]'::jsonb));
  return next ok(e -> 'detail' -> 'errors' @> '[{"line":1,"field":"amount","code":"invalid"}]'::jsonb, 'SDG: 33.335 refused too (the customer is inactive here as well)');
  -- who: accounting.opening (a branch manager lacks it)
  e := tests.n5o_err(r, 'mgr_u', tests.n5o_pl(r, 'nu', '[{"amount": 5}]'::jsonb));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:accounting.opening', 'a branch manager cannot');
  -- reads: who sees customers reads the opening; a cashier does not
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.customer_openings where company_id = c), 1, 'a branch manager (sales.customers.view) reads the opening');
  return next is((select count(*)::int from public.customer_opening_lines where company_id = c), 2, '... and its lines');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.customer_openings where company_id = c), 0, 'a cashier reads none');
  return next is((select count(*)::int from public.customer_opening_lines where company_id = c), 0, '... nor their lines');
end $$;

-- ------------------------------------------------------------------ 10 collected by a receipt (SDG and USD), and the owner's undo
create or replace function tests.test_n5_10_collect_and_undo()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n510@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date;
  o jsonb; ou jsonb; oc jsonb; rc jsonb; e jsonb; v_rate numeric; u jsonb;
begin
  -- SDG: a receipt with no invoice to take it is a credit on account, applied to the opening
  o := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'n', '[{"amount": 1000}]'::jsonb));
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'n'), 400));
  return next is((rc ->> 'unallocated')::numeric, 400::numeric, 'a receipt of 400: nothing to allocate to, on account');
  return next is(tests.n5o_items(r, 'n'), 'debit:' || (od + 30) || ':1000:600', 'the opening owes 600');
  return next is(tests.rcp_eq(r, 'user', tests.tr_k(r, 'n')), array[600, 600, 600]::numeric[], 'aging = statement = balance = 600');
  e := tests.n5o_undo_err(r, 'user', (o ->> 'id')::uuid);
  return next is(e -> 'detail' -> 'errors', '[{"field":"opening_id","code":"not_reversible","reason":"collected"}]'::jsonb,
                 'collected in part: the owner cannot undo it');
  -- USD: at the rate in force on the opening date (none on that day = today's), collected by a USD receipt; an SDG receipt is refused (S29)
  ou := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'nu', '[{"amount": 100}]'::jsonb));
  perform tests.as_postgres();
  v_rate := private.current_rate(c, 'USD', private.sales_rate_at(c, od));
  return next ok(ou ->> 'currency' = 'USD' and (ou ->> 'exchange_rate')::numeric = v_rate and (ou ->> 'amount_base')::numeric = private.round_money(100 * v_rate),
                 'a USD customer: 100 USD at the opening date''s rate (' || trim_scale(v_rate) || ')');
  return next is((select string_agg(l.currency || ':' || trim_scale(l.amount_currency), ' ' order by l.line_no) from public.journal_lines l
                   where l.entry_id = (ou ->> 'entry_id')::uuid), 'USD:100 SDG:' || trim_scale(private.round_money(100 * v_rate)),
                 'the ar line is in USD, the opening-balance line its SDG amount');
  return next is(tests.rcp_stmt_close(r, 'user', tests.tr_k(r, 'nu')), 100::numeric, 'the statement shows 100 (USD)');
  e := tests.rcp_err(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'nu'), 50000));
  return next is(e -> 'detail' -> 'errors', '[{"field":"currency","code":"usd_required_for_opening_balance"}]'::jsonb,
                 'an SDG receipt of the USD customer: usd_required_for_opening_balance');
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'nu'), 40, jsonb_build_object('cash_account_id', r -> 'usdbox', 'currency', 'USD')));
  return next is(tests.n5o_items(r, 'nu'), 'debit:' || (od + 30) || ':100:60', 'a USD receipt of 40 leaves 60 owed');
  -- the undo of an untouched opening: owner only
  oc := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'cc', '[{"amount": 300}]'::jsonb));
  e := tests.n5o_undo_err(r, 'acc_u', (oc ->> 'id')::uuid);
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:owner', 'an accountant cannot undo');
  e := tests.n5o_undo_err(r, 'user', (oc ->> 'id')::uuid, '  ');
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a reason is required');
  perform tests.as_user(tests.tr_k(r, 'user'));
  u := public.customer_opening_undo(c, (oc ->> 'id')::uuid, 'رصيد خاطئ');
  return next is(u ->> 'status', 'undone', 'the owner undoes an untouched opening');
  perform tests.as_postgres();
  return next is((select status || ':' || (undone_reason = 'رصيد خاطئ') || ':' || (undo_entry_id = (u ->> 'undo_entry_id')::uuid) from public.customer_openings where id = (oc ->> 'id')::uuid),
                 'undone:true:true', 'the document stays as history with the reason and the reversing entry');
  return next is((select status from public.journal_entries where id = (oc ->> 'entry_id')::uuid) || ':'
                 || (select entry_date || ':' || source_type from public.journal_entries where id = (u ->> 'undo_entry_id')::uuid),
                 'reversed:' || od || ':reversal', 'the entry is reversed on the opening date');
  return next is(tests.rcp_eq(r, 'user', tests.tr_k(r, 'cc')), array[0, 0, 0]::numeric[], 'the customer owes nothing again');
  return next is(tests.n5o_items(r, 'cc'), '', 'no open item');
  e := tests.n5o_undo_err(r, 'user', (oc ->> 'id')::uuid);
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'status'), 'DOCUMENT_NOT_DRAFT:undone', 'a second undo: DOCUMENT_NOT_DRAFT');
  e := tests.n5o_undo_err(r, 'user', gen_random_uuid());
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown opening: NOT_FOUND');
  oc := tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'cc', '[{"amount": 350}]'::jsonb));
  return next is(oc ->> 'status', 'posted', 'after the undo a new opening may be set');
end $$;

-- ------------------------------------------------------------------ 16 O38: no terms = never overdue (aging and check_credit agree); O39: the oldest debt first
create or replace function tests.test_n5_16_terms_and_oldest_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('n516@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date; v_free uuid; g jsonb; rc jsonb;
  v_inv uuid; v_usd uuid; v_rate numeric; v_idate date;
begin
  -- O38: a customer without payment terms
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_free := (public.customer_upsert(c, '{"name":"عميل بلا مدة","currency":"SDG"}'::jsonb) ->> 'id')::uuid;
  perform tests.n5o_set(r, 'acc_u', jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', v_free, 'branch_id', r -> 'main',
                                                       'lines', '[{"amount": 700}]'::jsonb));
  perform tests.as_postgres();
  return next is((select string_agg(coalesce(due_date::text, '-'), ',') from private.customer_open_items(c, v_free)), '-', 'no terms: the opening line has no due date');
  return next is((private.check_credit(c, v_free, 0) ->> 'overdue')::boolean, false, 'check_credit: never overdue');
  g := tests.rcp_aging(r, 'user', jsonb_build_object('customer_id', v_free));
  return next is(array[(g -> 'rows' -> 0 ->> 'not_due')::numeric, (g -> 'rows' -> 0 ->> 'overdue')::numeric], array[700, 0]::numeric[],
                 'aging agrees: all not due, nothing overdue');
  -- O39, SDG: an opening of 1000 (due od + 29) and a newer credit invoice of 300 (today + 30): the opening is the older on 1 January too, when today = od
  perform tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'n', jsonb_build_array(jsonb_build_object('amount', 1000, 'due_date', od + 29))));
  v_inv := tests.rcp_inv(r, tests.tr_k(r, 'n'), 300);
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'n'), 500));
  perform tests.as_postgres();
  v_idate := (select invoice_date from public.sales_invoices where id = v_inv);
  return next is(jsonb_array_length(rc -> 'allocations') || ':' || trim_scale((rc ->> 'unallocated')::numeric), '0:500', 'an automatic receipt of 500 pays the older opening (on account)');
  return next is(tests.n5o_items(r, 'n'), 'debit:' || (od + 29) || ':1000:500 invoice:' || (v_idate + 30) || ':300:300',
                 '... the opening owes 500, the newer invoice is untouched');
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'n'), 800));
  return next is((rc -> 'allocations' -> 0 ->> 'invoice_id') || ':' || trim_scale((rc -> 'allocations' -> 0 ->> 'amount')::numeric) || ':' || trim_scale((rc ->> 'unallocated')::numeric),
                 v_inv || ':300:500', 'the next 800: 500 to the rest of the opening, 300 allocated to the invoice');
  return next is(tests.n5o_owed(r, 'n'), 0::numeric, 'nothing owed');
  return next is(tests.rcp_eq(r, 'user', tests.tr_k(r, 'n')), array[0, 0, 0]::numeric[], 'aging = statement = balance = 0');
  -- an explicit list still names the invoice it pays, opening or not
  v_inv := tests.rcp_inv(r, tests.tr_k(r, 'cc'), 200);
  perform tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'cc', '[{"amount": 900}]'::jsonb));
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'cc'), 200, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', v_inv, 'amount', 200)))));
  return next is(trim_scale((rc -> 'allocations' -> 0 ->> 'amount')::numeric) || ':' || trim_scale((rc ->> 'unallocated')::numeric), '200:0', 'an explicit allocation list is unchanged');
  return next is(tests.rcp_open(v_inv), 0::numeric, '... the invoice is paid, the opening still owed');
  -- O39 with a USD customer: an SDG receipt settles USD invoices only (S29), the USD opening waits for a USD receipt
  perform tests.n5o_set(r, 'acc_u', tests.n5o_pl(r, 'nu', '[{"amount": 100}]'::jsonb));
  v_usd := tests.rcp_inv(r, tests.tr_k(r, 'nu'), 50, null, 'USD');
  perform tests.as_postgres();
  v_rate := private.current_rate(c, 'USD', clock_timestamp());
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'nu'), private.round_money(50 * v_rate)));
  return next is((rc -> 'allocations' -> 0 ->> 'invoice_id') || ':' || trim_scale((rc -> 'allocations' -> 0 ->> 'amount')::numeric), v_usd || ':50',
                 'an SDG receipt of the USD customer pays the USD invoice only (S29), though the opening is older');
  return next is(tests.n5o_items(r, 'nu'), 'debit:' || (od + 30) || ':100:100', '... the USD opening is untouched');
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, tests.tr_k(r, 'nu'), 100, jsonb_build_object('cash_account_id', r -> 'usdbox', 'currency', 'USD')));
  return next is((rc ->> 'unallocated')::numeric, 100::numeric, 'a USD receipt of 100 goes to the USD opening (on account)');
  return next is(tests.n5o_owed(r, 'nu'), 0::numeric, 'nothing owed');
end $$;
