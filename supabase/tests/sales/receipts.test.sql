-- T004 Task 4: customer receipts and AR aging (migration 20270112000004): customer_receipt_post (automatic oldest-first allocation, explicit allocations,
-- on account, the request id, the exchange difference of a USD invoice) and report_ar_aging. Helpers: invoices.test.sql (tests.sinv_*).

create or replace function tests.srcp_pl(r jsonb, p_customer uuid, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql volatile as $$
  select jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', p_customer, 'cash_account_id', r ->> 'box', 'amount', p_amount, 'currency', 'SDG')
         || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.srcp_post(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.customer_receipt_post(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.srcp_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.customer_receipt_post(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

-- a credit invoice of one unit of A at p_amount for the customer, posted by the owner (USD when p_cur = 'USD'); returns its id
create or replace function tests.srcp_credit(r jsonb, p_customer uuid, p_amount numeric, p_cur text default 'SDG')
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, p_amount)),
            jsonb_build_array(tests.sinv_p('credit', p_amount, jsonb_build_object('currency', p_cur))), jsonb_build_object('customer_id', p_customer)));
  perform tests.sinv_post(r, 'user', v_id);
  return v_id;
end $$;

-- what is still owed on an invoice: balance_due - the posted allocations
create or replace function tests.srcp_open(p_company uuid, p_inv uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select i.balance_due - private.document_allocated(p_company, 'sales_invoice', i.id) from public.sales_invoices i where i.id = p_inv);
end $$;

-- the allocations of a receipt result as 'invoice:amount' in result order
create or replace function tests.srcp_allocs(o jsonb, VARIADIC p_invs uuid[])
returns text language sql immutable as $$
  select coalesce(string_agg(coalesce('inv' || array_position(p_invs, (a ->> 'invoice_id')::uuid), '?') || ':' || trim(trailing '.' from trim(trailing '0' from (a ->> 'amount'))), ' ' order by n), '')
    from jsonb_array_elements(o -> 'allocations') with ordinality t(a, n) $$;

-- ------------------------------------------------------------------ 01 automatic allocation, oldest first; the entry; the request id; permissions
create or replace function tests.test_srcp_01_auto_oldest_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('rc01@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc');
  i1 uuid; i2 uuid; o jsonb; o2 jsonb; e jsonb; p jsonb;
begin
  i1 := tests.srcp_credit(r, cc, 100000);
  i2 := tests.srcp_credit(r, cc, 80000);

  e := tests.srcp_err(r, 'cash_u', tests.srcp_pl(r, cc, 1000));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier does not collect debts (sales.receipt.post)');

  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 150000));
  return next is(o ->> 'status', 'posted', 'the receipt is posted at once');
  return next ok((o ->> 'number') like 'RCV-%', 'numbered as a receipt voucher (RCV)');
  return next is(tests.srcp_allocs(o, i1, i2), 'inv1:100000 inv2:50000', 'no allocations given: the oldest invoice first, then the next');
  return next is((o ->> 'unallocated')::numeric, 0::numeric, 'nothing left on account');
  return next is(tests.srcp_open(c, i1), 0::numeric, 'the first invoice is settled');
  return next is(tests.srcp_open(c, i2), 30000::numeric, 'the second keeps 30,000');
  return next is((select balance_due from public.sales_invoices where id = i1), 100000.00::numeric(20, 2), 'balance_due stays frozen (the open-amount rule)');
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:150000 cash:D:150000', 'Dr the box / Cr receivables');
  return next is((select count(*)::int from public.journal_lines where entry_id = (o ->> 'journal_entry_id')::uuid and party_type = 'customer' and party_id = cc), 1,
                 'the receivable line carries the customer');
  perform tests.as_postgres();
  return next is(private.customer_balance(c, cc), 30000::numeric, 'the customer owes 30,000');

  -- more than is open: the rest stays on account
  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 40000));
  return next is(tests.srcp_allocs(o, i1, i2), 'inv2:30000', 'only the open invoice takes money');
  return next is((o ->> 'unallocated')::numeric, 10000::numeric, '10,000 on account');
  perform tests.as_postgres();
  return next is(private.customer_balance(c, cc), -10000::numeric, 'a credit balance of 10,000');

  -- the request id: a repeat is replayed, a changed payload conflicts, another user is a duplicate
  p := tests.srcp_pl(r, cc, 500);
  o := tests.srcp_post(r, 'user', p);
  o2 := tests.srcp_post(r, 'user', p);
  return next is((o2 ->> 'replayed')::boolean, true, 'the same request again is replayed');
  return next is(o2 - 'replayed', o - 'replayed', '... with the same result');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.vouchers where company_id = c and party_id = cc), 3, '... and no second voucher');
  e := tests.srcp_err(r, 'user', p || '{"amount": 600}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request id with another payload');
  e := tests.srcp_err(r, 'mgr_u', p);
  return next is(e ->> 'code', 'DUPLICATE', 'the same request id from another user');
  e := tests.srcp_err(r, 'user', p - 'request_id');
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"required"}]'::jsonb, 'the request id is required');
end $$;

-- ------------------------------------------------------------------ 02 explicit allocations, on account, refusals, cancel releases
create or replace function tests.test_srcp_02_explicit_and_refusals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('rc02@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc');
  i1 uuid; i2 uuid; i3 uuid; cc2 uuid; o jsonb; e jsonb;
begin
  i1 := tests.srcp_credit(r, cc, 60000);
  i2 := tests.srcp_credit(r, cc, 40000);
  perform tests.as_user(tests.tr_k(r, 'user'));
  cc2 := (public.customer_upsert(c, '{"name":"عميل ثان","currency":"SDG","credit_limit":100000}'::jsonb) ->> 'id')::uuid;
  i3 := tests.srcp_credit(r, cc2, 5000);

  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 50000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', i2, 'amount', 10000)))));
  return next is(tests.srcp_allocs(o, i1, i2), 'inv2:10000', 'an explicit allocation settles the named invoice only');
  return next is((o ->> 'unallocated')::numeric, 40000::numeric, 'the rest on account');
  return next is((tests.srcp_open(c, i1), tests.srcp_open(c, i2)), (60000::numeric, 30000::numeric), 'open: 60,000 and 30,000');

  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 7000, '{"allocations": []}'::jsonb));
  return next is(o -> 'allocations', '[]'::jsonb, 'an empty list keeps the whole receipt on account');
  return next is((o ->> 'unallocated')::numeric, 7000::numeric, '... 7,000');

  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 50000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', i2, 'amount', 30000.01)))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'exceeds_open', 'more than the invoice owes');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 1000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', i1, 'amount', 2000)))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'exceeds_amount', 'more than the receipt');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 1000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', i3, 'amount', 1000)))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'party_mismatch', 'another customer''s invoice');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 1000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', i1, 'amount', 500),
                                                                                                                jsonb_build_object('invoice_id', i1, 'amount', 500)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"allocations","line":2,"code":"duplicate"}]'::jsonb, 'an invoice named twice');

  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, tests.tr_k(r, 'cash_cust'), 1000));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"cash_customer"}]'::jsonb, 'the cash customer owes nothing');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 1000, '{"currency":"USD"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"currency","code":"mismatch"}]'::jsonb, 'the currency is the box''s');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 10, jsonb_build_object('currency', 'USD', 'cash_account_id', r ->> 'usdbox')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"cash_account_id","code":"currency_mismatch"}]'::jsonb, 'dollars do not settle an SDG customer');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 1000, jsonb_build_object('receipt_date', ((select (now() at time zone co.timezone)::date from public.companies co where co.id = c) + 1)::text)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"receipt_date","code":"future"}]'::jsonb, 'not in the future');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, cc, 0));
  return next is(e -> 'detail' -> 'errors', '[{"field":"amount","code":"invalid"}]'::jsonb, 'the amount is above zero');
  e := tests.srcp_err(r, 'user', tests.srcp_pl(r, gen_random_uuid(), 1000));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"not_found"}]'::jsonb, 'an unknown customer');

  -- cancelling the receipt (a voucher) releases its allocation
  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 30000));
  return next is(tests.srcp_allocs(o, i1, i2), 'inv1:30000', 'auto: the oldest open invoice');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, (o ->> 'id')::uuid, 'خطأ');
  return next is(tests.srcp_open(c, i1), 60000::numeric, 'a cancelled receipt gives the invoice back its open amount');
end $$;

-- ------------------------------------------------------------------ 03 a USD invoice collected at another rate: the exchange difference
create or replace function tests.test_srcp_03_usd_exchange_difference()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('rc03@x.test'); c uuid := tests.tr_k(r, 'company'); cu uuid := tests.tr_k(r, 'cu');
  u1 uuid; u2 uuid; o jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2500);
  u1 := tests.srcp_credit(r, cu, 100, 'USD');
  u2 := tests.srcp_credit(r, cu, 50, 'USD');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);

  -- USD 100 from the dollar box at 2700, booked at 2500
  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cu, 100, jsonb_build_object('currency', 'USD', 'cash_account_id', r ->> 'usdbox')));
  return next is(tests.srcp_allocs(o, u1, u2), 'inv1:100', 'the oldest dollar invoice');
  return next is((o ->> 'fx_diff_base')::numeric, 20000::numeric, 'difference 100 x (2700 - 2500) = 20,000');
  return next is((o -> 'allocations' -> 0 ->> 'fx_diff_base')::numeric, 20000::numeric, '... on the allocation');
  return next is((select string_agg(x, ' ' order by x collate "C") from unnest(string_to_array(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), ' ')) x
                   where x like 'fx_%'), 'fx_gain:C:20000', 'the gain is credited to fx_gain');
  return next ok(tests.sinv_balanced((o ->> 'journal_entry_id')::uuid), 'the entry balances');
  perform tests.as_postgres();
  return next is(private.customer_balance(c, cu), 50::numeric, 'the dollar customer owes USD 50');

  -- SDG 135,000 from the main box: 50 dollars at 2700 settle the second invoice (booked at 2500)
  o := tests.srcp_post(r, 'user', tests.srcp_pl(r, cu, 135000));
  return next is(tests.srcp_allocs(o, u1, u2), 'inv2:50', 'an SDG receipt settles a dollar invoice at the current rate');
  return next is((o ->> 'unallocated')::numeric, 0::numeric, 'nothing on account');
  return next is((o ->> 'fx_diff_base')::numeric, 10000::numeric, 'difference 50 x 200 = 10,000');
  perform tests.as_postgres();
  return next is(private.customer_balance(c, cu), 0::numeric, 'the dollar customer owes nothing');
  return next is((tests.srcp_open(c, u1), tests.srcp_open(c, u2)), (0::numeric, 0::numeric), 'both settled');
end $$;

-- ------------------------------------------------------------------ 04 AR aging: buckets by DAYS PAST DUE (fix wave 1, E1 I-2), credits on account oldest first, the statement
create or replace function tests.test_srcp_04_ar_aging()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('rc04@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc'); cu uuid := tests.tr_k(r, 'cu');
  i1 uuid; i2 uuid; i3 uuid; i4 uuid; cc2 uuid; v_today date := (select (now() at time zone co.timezone)::date from public.companies co where co.id = c); o jsonb; row jsonb; e jsonb;
begin
  i1 := tests.srcp_credit(r, cc, 10000);
  i2 := tests.srcp_credit(r, cc, 20000);
  i3 := tests.srcp_credit(r, cc, 30000);
  i4 := tests.srcp_credit(r, cc, 40000);
  -- age the invoices (the guard forbids changing a posted invoice: the test steps around it)
  perform tests.as_postgres();
  -- (not session_replication_role: postgres is not a superuser on Supabase nor in CI, so that SET is refused; the user triggers are switched off instead)
  alter table public.sales_invoices disable trigger user;
  update public.sales_invoices set invoice_date = v_today - 100, due_date = v_today - 70 where id = i1;
  update public.sales_invoices set invoice_date = v_today - 75, due_date = v_today - 45 where id = i2;
  update public.sales_invoices set invoice_date = v_today - 40, due_date = v_today - 10 where id = i3;
  update public.sales_invoices set invoice_date = v_today - 5, due_date = v_today + 25 where id = i4;
  alter table public.sales_invoices enable trigger user;
  -- 15,000 on account: applied oldest first (i1 cleared, i2 down to 15,000)
  perform tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 15000, '{"allocations": []}'::jsonb));
  perform tests.as_user(tests.tr_k(r, 'user'));
  cc2 := (public.customer_upsert(c, '{"name":"عميل دائن","currency":"SDG"}'::jsonb) ->> 'id')::uuid;
  perform tests.srcp_post(r, 'user', tests.srcp_pl(r, cc2, 5000));
  perform tests.srcp_credit(r, cu, 70, 'USD');

  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.report_ar_aging(c, '{}'::jsonb);
  select x into row from jsonb_array_elements(o -> 'rows') x where x ->> 'customer_id' = cc::text;
  -- after the credit: i1 (70 days past due) cleared, i2 (45 days past due) 15,000, i3 (10 days past due) 30,000, i4 (due in 25 days) 40,000
  return next is(jsonb_build_object('not_due', row -> 'not_due', 'd0_30', row -> 'd0_30', 'd31_60', row -> 'd31_60', 'd61_90', row -> 'd61_90', 'd90_plus', row -> 'd90_plus'),
                 '{"not_due": 40000, "d0_30": 30000, "d31_60": 15000, "d61_90": 0, "d90_plus": 0}'::jsonb,
                 'buckets by days past DUE after the credit on account (was by invoice age: E1 I-2); an invoice not yet due is not_due');
  return next is((row ->> 'balance')::numeric, 85000::numeric, 'balance 85,000');
  return next is((row ->> 'overdue')::numeric, 45000::numeric, 'overdue = what is owed past its due date (15,000 + 30,000)');
  return next is((row ->> 'overdue')::numeric, (row ->> 'd0_30')::numeric + (row ->> 'd31_60')::numeric + (row ->> 'd61_90')::numeric + (row ->> 'd90_plus')::numeric,
                 '... = the four past-due buckets');
  return next is((row ->> 'credit')::numeric, 0::numeric, 'no unapplied credit');
  return next is((row ->> 'balance')::numeric, (public.customer_statement(c, cc) ->> 'closing_balance')::numeric, 'the aging agrees with the customer''s statement');
  select x into row from jsonb_array_elements(o -> 'rows') x where x ->> 'customer_id' = cc2::text;
  return next is(((row ->> 'balance')::numeric, (row ->> 'credit')::numeric, (row ->> 'd0_30')::numeric), (-5000::numeric, 5000::numeric, 0::numeric),
                 'a customer in credit: negative balance, the credit shown, empty buckets');
  select x into row from jsonb_array_elements(o -> 'rows') x where x ->> 'customer_id' = cu::text;
  return next is((row ->> 'currency', (row ->> 'not_due')::numeric), ('USD'::text, 70::numeric), 'a dollar customer is aged in dollars (no terms, due today: not due)');
  return next is((select count(*)::int from jsonb_array_elements(o -> 'rows') x where x ->> 'customer_id' = (r ->> 'cash_cust')), 0, 'customers with nothing owed are left out');
  return next is((select jsonb_agg(jsonb_build_object('currency', t ->> 'currency', 'balance', (t ->> 'balance')::numeric) order by t ->> 'currency' collate "C")
                    from jsonb_array_elements(o -> 'totals') t),
                 '[{"currency":"SDG","balance":80000},{"currency":"USD","balance":70}]'::jsonb, 'totals per currency, never mixed');
  return next is((select (t ->> 'not_due')::numeric from jsonb_array_elements(o -> 'totals') t where t ->> 'currency' = 'SDG'), 40000::numeric,
                 'totals carry not_due too');

  o := public.report_ar_aging(c, jsonb_build_object('customer_id', cc));
  return next is(jsonb_array_length(o -> 'rows'), 1, 'one customer');
  e := tests.inv_err(format($q$select public.report_ar_aging(%L, '{"bogus": 1}'::jsonb)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"bogus"}]'::jsonb, 'an unknown filter');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.report_ar_aging(%L, '{}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier does not read the aging (sales.customers.view)');
end $$;
