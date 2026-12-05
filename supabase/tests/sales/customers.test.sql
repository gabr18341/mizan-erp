-- T004 Task 1: customers and credit checks (migration 20270112000001): customers, customer_branches, customer_upsert,
-- customer_deactivate, customer_statement, private.customer_balance, private.check_credit, the cash customer created by onboarding
-- and its backfill. Uses tests.acc_new_company (accounts.test.sql) and tests.inv_err / inv_verrs (catalog.test.sql);
-- every helper is created before any test runs.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a company through onboarding plus a second branch B2: {user, company, branch (MAIN), b2}
create or replace function tests.sal_new(p_email text, p_activity text default 'supermarket')
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company(p_email, p_activity);
  c uuid := (r ->> 'company')::uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  return r || jsonb_build_object('b2', (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid);
end $$;

-- the company-local date of today
create or replace function tests.sal_today()
returns date language sql stable as $$ select (now() at time zone 'Africa/Khartoum')::date $$;

-- the first day of the current year (the fiscal year onboarding opens) - dates of the fixtures stay inside it
create or replace function tests.sal_year_start()
returns date language sql stable as $$ select date_trunc('year', tests.sal_today())::date $$;

-- the customer's ledger line in SDG: positive p_amount = the customer owes more (Dr ar), negative = he paid (Cr ar). Runs as postgres.
create or replace function tests.sal_post(p_company uuid, p_branch uuid, p_customer uuid, p_date date, p_amount numeric)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  perform private.post_journal(p_company, p_branch, p_date, 'test_sales', gen_random_uuid(), 'sales fixture',
    jsonb_build_array(
      jsonb_build_object('account_key', 'ar', 'party_type', 'customer', 'party_id', p_customer,
                         case when p_amount > 0 then 'debit' else 'credit' end, abs(p_amount)),
      jsonb_build_object('account_key', 'sales', case when p_amount > 0 then 'credit' else 'debit' end, abs(p_amount))));
end $$;

-- the same in USD at an explicit rate (the base side goes to sales in SDG)
create or replace function tests.sal_post_usd(p_company uuid, p_branch uuid, p_customer uuid, p_date date, p_amount numeric, p_rate numeric default 600)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  perform private.post_journal(p_company, p_branch, p_date, 'test_sales', gen_random_uuid(), 'sales fixture usd',
    jsonb_build_array(
      jsonb_build_object('account_key', 'ar', 'party_type', 'customer', 'party_id', p_customer, 'currency', 'USD', 'exchange_rate', p_rate,
                         case when p_amount > 0 then 'debit' else 'credit' end, abs(p_amount)),
      jsonb_build_object('account_key', 'sales', 'currency', 'SDG', case when p_amount > 0 then 'credit' else 'debit' end, abs(p_amount) * p_rate)));
end $$;

-- a customer through the RPC, as the given user; returns its id
create or replace function tests.sal_cust(p_company uuid, p_user uuid, p_payload jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.set_claims(p_user);
  return (public.customer_upsert(p_company, p_payload) ->> 'id')::uuid;
end $$;

-- the migration's backfill block (a copy; scripts/__tests__/sales-backfill-drift.test.mjs keeps the copy identical)
-- ==== BEGIN BACKFILL T004-1 ====
create or replace function tests.sal_run_backfill()
returns void language plpgsql as $$
declare
  r record;
begin
  for r in select c.id from public.companies c order by c.created_at, c.id loop
    if not exists (select 1 from public.customers x where x.company_id = r.id and x.is_cash_customer) then
      insert into public.customers (company_id, code, name, currency, all_branches, is_cash_customer, price_list_id)
      values (r.id, 'CASH', 'عميل نقدي', 'SDG', true, true,
              (select l.id from public.price_lists l where l.company_id = r.id and l.is_default));
    end if;
  end loop;
end $$;
-- ==== END BACKFILL T004-1 ====

-- ------------------------------------------------------------------ 01 onboarding creates the cash customer
create or replace function tests.test_customers_01_onboarding_cash_customer()
returns setof text language plpgsql as $$
declare
  v_act text; r jsonb; c uuid; v_row public.customers%rowtype;
begin
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    r := tests.sal_new('sal01' || v_act || '@x.test', v_act);
    c := (r ->> 'company')::uuid;
    return next is((select count(*)::int from public.customers where company_id = c), 1, v_act || ': one customer after onboarding');
    select * into v_row from public.customers where company_id = c;
    return next is(v_row.name, 'عميل نقدي', v_act || ': it is «عميل نقدي»');
    return next ok(v_row.is_cash_customer, '... is_cash_customer');
    return next ok(v_row.is_active and v_row.all_branches, '... active and open to every branch');
    return next is(v_row.currency, 'SDG', '... in SDG');
    return next is(v_row.credit_limit, null, '... without a credit limit');
    return next is(v_row.price_list_id, (select id from public.price_lists where company_id = c and is_default), '... on the default price list');
    return next is((select count(*)::int from public.customer_branches where company_id = c), 0, '... no restriction rows');
    return next is((select count(*)::int from audit.log where company_id = c and table_name = 'customers' and action = 'insert'), 1,
                   '... the insert is audited');
  end loop;
  c := (tests.sal_new('sal01b@x.test') ->> 'company')::uuid;
  perform tests.as_postgres();
  return next throws_ok(format($q$insert into public.customers (company_id, code, name, is_cash_customer) values (%L, 'CASH2', 'x', true)$q$, c),
    '23505', null, 'a second cash customer is refused by the database');
  return next throws_ok(format($q$update public.customers set currency = 'USD' where company_id = %L and is_cash_customer$q$, c),
    '23514', null, '... and so is a cash customer in USD');
  return next throws_ok(format($q$update public.customers set credit_limit = 5 where company_id = %L and is_cash_customer$q$, c),
    '23514', null, '... or with a credit limit');
end $$;

-- ------------------------------------------------------------------ 02 customer_upsert: create, update, validation
create or replace function tests.test_customers_02_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal02@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_main uuid := (r ->> 'branch')::uuid; v_b2 uuid := (r ->> 'b2')::uuid;
  v_retail uuid := (select id from public.price_lists where company_id = c and name_ar = 'قطاعي');
  v_res jsonb; v_id uuid; v_row public.customers%rowtype; v_e jsonb;
begin
  perform tests.set_claims(v_o);
  v_res := public.customer_upsert(c, jsonb_build_object('name', ' أحمد ', 'phone', '0912345678', 'address', 'الخرطوم', 'price_list_id', v_retail,
             'currency', 'SDG', 'credit_limit', 100000, 'payment_terms_days', 30, 'notes', 'ملاحظة'));
  v_id := (v_res ->> 'id')::uuid;
  return next is(v_res ->> 'code', 'C00001', 'the first generated code is C00001');
  return next is((v_res ->> 'created')::boolean, true, '... created');
  select * into v_row from public.customers where id = v_id;
  return next is(v_row.name, 'أحمد', 'the name is trimmed');
  return next ok(v_row.phone = '0912345678' and v_row.address = 'الخرطوم' and v_row.price_list_id = v_retail and v_row.currency = 'SDG'
                 and v_row.credit_limit = 100000 and v_row.payment_terms_days = 30 and v_row.notes = 'ملاحظة', 'every field is stored');
  return next ok(v_row.all_branches and not v_row.is_cash_customer and v_row.is_active, 'open to all branches, not cash, active by default');
  return next is((public.customer_upsert(c, '{"name":"ب"}'::jsonb) ->> 'code'), 'C00002', 'the next code is C00002');
  return next is((public.customer_upsert(c, '{"name":"ج","code":"VIP-1"}'::jsonb) ->> 'code'), 'VIP-1', 'an explicit code is kept');
  return next is((public.customer_upsert(c, '{"name":"د"}'::jsonb) ->> 'code'), 'C00003', 'generated codes ignore explicit non-C codes');
  perform public.customer_upsert(c, '{"name":"صغير","code":"c00007"}'::jsonb);
  return next is((public.customer_upsert(c, '{"name":"تالي"}'::jsonb) ->> 'code'), 'C00008', 'a manual c00007 (any case) moves the generated sequence on, no DUPLICATE');

  -- update: only the keys present change; json null clears
  v_res := public.customer_upsert(c, jsonb_build_object('id', v_id, 'name', 'أحمد علي'));
  return next is((v_res ->> 'created')::boolean, false, 'an update reports created = false');
  select * into v_row from public.customers where id = v_id;
  return next ok(v_row.name = 'أحمد علي' and v_row.phone = '0912345678' and v_row.credit_limit = 100000 and v_row.payment_terms_days = 30,
                 'absent keys keep their value');
  perform public.customer_upsert(c, jsonb_build_object('id', v_id, 'credit_limit', null, 'phone', null, 'price_list_id', null));
  select * into v_row from public.customers where id = v_id;
  return next ok(v_row.credit_limit is null and v_row.phone is null and v_row.price_list_id is null and v_row.payment_terms_days = 30,
                 'json null clears a nullable field');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'customers' and record_id = v_id and action = 'update'), 2,
                 'both updates are audited');

  -- restriction set
  perform public.customer_upsert(c, jsonb_build_object('id', v_id, 'branch_ids', jsonb_build_array(v_main)));
  select * into v_row from public.customers where id = v_id;
  return next ok(not v_row.all_branches, 'a restriction set clears all_branches');
  return next is((select array_agg(branch_id) from public.customer_branches where customer_id = v_id), array[v_main], '... and stores the branch');
  perform public.customer_upsert(c, jsonb_build_object('id', v_id, 'branch_ids', jsonb_build_array(v_b2, v_main)));
  return next is((select count(*)::int from public.customer_branches where customer_id = v_id), 2, 'the set is replaced as a whole (two branches)');
  perform public.customer_upsert(c, jsonb_build_object('id', v_id, 'branch_ids', jsonb_build_array(v_b2)));
  return next is((select array_agg(branch_id) from public.customer_branches where customer_id = v_id), array[v_b2], '... a branch left out is removed');
  perform public.customer_upsert(c, jsonb_build_object('id', v_id, 'name', 'x'));
  return next is((select count(*)::int from public.customer_branches where customer_id = v_id), 1, 'an update without branch_ids keeps the set');
  perform public.customer_upsert(c, jsonb_build_object('id', v_id, 'branch_ids', '[]'::jsonb));
  select * into v_row from public.customers where id = v_id;
  return next ok(v_row.all_branches and not exists (select 1 from public.customer_branches where customer_id = v_id), '[] = all branches again, rows removed');

  -- validation
  v_e := tests.inv_verrs(format($q$select public.customer_upsert(%L, '{}'::jsonb)$q$, c));
  return next is(v_e, '[{"field":"name","code":"invalid"}]'::jsonb, 'a new customer needs a name');
  v_e := tests.inv_verrs(format($q$select public.customer_upsert(%L, %L::jsonb)$q$, c,
    '{"name":"x","phone":"abc","currency":"EUR","credit_limit":-1,"payment_terms_days":1.5,"price_list_id":"00000000-0000-0000-0000-000000000001","branch_ids":["x"]}'));
  return next is((select array_agg(e ->> 'field' order by e ->> 'field' collate "C") from jsonb_array_elements(v_e) e),
                 array['branch_ids', 'credit_limit', 'currency', 'payment_terms_days', 'phone', 'price_list_id'], 'every bad field is reported');
  return next is(tests.inv_verrs(format($q$select public.customer_upsert(%L, '{"name":"x","credit_limit":10.555}'::jsonb)$q$, c)),
                 '[{"field":"credit_limit","code":"invalid"}]'::jsonb, 'an SDG limit has at most 2 decimals');
  return next is(tests.inv_verrs(format($q$select public.customer_upsert(%L, '{"name":"x","currency":"USD","credit_limit":10.5555}'::jsonb)$q$, c)), null,
                 'a USD limit may have 4');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"y","code":"vip-1"}'::jsonb)$q$, c)) ->> 'code', 'DUPLICATE',
                 'a duplicate code (any case) is DUPLICATE');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"y","code":"CASH"}'::jsonb)$q$, c)) -> 'detail' ->> 'field', 'code',
                 '... also against the cash customer code');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"id":"00000000-0000-0000-0000-000000000001","name":"y"}'::jsonb)$q$, c)) ->> 'code',
                 'NOT_FOUND', 'an unknown id is NOT_FOUND');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '[1]'::jsonb)$q$, c)) ->> 'code', 'VALIDATION_FAILED', 'a non-object payload is refused');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('name','y','branch_ids', jsonb_build_array(%L)))$q$, c, gen_random_uuid())) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'a branch of another company is refused');
  -- the flag of the cash customer cannot be set from the payload
  v_id := (public.customer_upsert(c, '{"name":"حاول","is_cash_customer":true}'::jsonb) ->> 'id')::uuid;
  return next is((select is_cash_customer from public.customers where id = v_id), false, 'is_cash_customer in the payload is ignored');
end $$;

-- ------------------------------------------------------------------ 03 permissions
create or replace function tests.test_customers_03_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal03@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_cashier uuid := tests.create_user('sal03c@x.test'); v_acct uuid := tests.create_user('sal03a@x.test');
  v_out uuid := tests.create_user('sal03x@x.test'); v_cust uuid; v_cash uuid;
begin
  v_cust := tests.sal_cust(c, v_o, '{"name":"عميل"}'::jsonb);
  v_cash := (select id from public.customers where company_id = c and is_cash_customer);
  perform tests.add_member(c, v_cashier, 'cashier', null);
  perform tests.add_member(c, v_acct, 'accountant', null);
  perform tests.create_user('sal03y@x.test');

  perform tests.set_claims(v_cashier);
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"x"}'::jsonb)$q$, c)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'a cashier cannot create a customer');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"x"}'::jsonb)$q$, c)) -> 'detail' ->> 'permission', 'sales.customers.manage',
                 '... it names sales.customers.manage');
  return next is(tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, v_cust)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'a cashier cannot deactivate');
  return next is(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_cust)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'a cashier cannot read a statement (sales.customers.view)');

  perform tests.set_claims(v_out);
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"x"}'::jsonb)$q$, c)) ->> 'code', 'NOT_A_MEMBER', 'a stranger is NOT_A_MEMBER (upsert)');
  return next is(tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, v_cust)) ->> 'code', 'NOT_A_MEMBER', '... (deactivate)');
  return next is(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_cust)) ->> 'code', 'NOT_A_MEMBER', '... (statement)');

  perform tests.set_claims(null);
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"x"}'::jsonb)$q$, c)) ->> 'code', 'NOT_AUTHENTICATED', 'no identity is NOT_AUTHENTICATED');

  perform tests.set_claims(v_acct);
  return next ok(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"محاسب"}'::jsonb)$q$, c)) is null, 'an accountant can create a customer');
  return next ok(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_cust)) is null, '... and read a statement');

  -- an expired subscription is read-only: writes are refused, the statement is still readable
  perform tests.as_postgres();
  update public.companies set trial_ends_at = now() - interval '30 days' where id = c;
  perform tests.set_claims(v_o);
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, '{"name":"x"}'::jsonb)$q$, c)) ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'read-only company: upsert refused');
  return next is(tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, v_cust)) ->> 'code', 'SUBSCRIPTION_READ_ONLY', '... deactivate refused');
  return next ok(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_cust)) is null, '... the statement is still readable');
end $$;

-- ------------------------------------------------------------------ 04 credit limit (SDG)
create or replace function tests.test_customers_04_credit_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal04@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_cust uuid; v_free uuid; v_res jsonb;
begin
  v_cust := tests.sal_cust(c, v_o, '{"name":"تاجر","credit_limit":100000}'::jsonb);
  v_free := tests.sal_cust(c, v_o, '{"name":"بلا حد"}'::jsonb);
  perform tests.sal_post(c, v_main, v_cust, tests.sal_today(), 90000);
  perform tests.as_postgres();
  return next is(private.customer_balance(c, v_cust), 90000::numeric, 'the balance is the ledger balance of the customer');
  v_res := private.check_credit(c, v_cust, 20000);
  return next is((v_res ->> 'ok')::boolean, false, 'limit 100,000, balance 90,000, new 20,000: ok = false');
  return next ok((v_res ->> 'limit')::numeric = 100000 and (v_res ->> 'balance')::numeric = 90000 and (v_res ->> 'overdue')::boolean = false,
                 '... with limit, balance and overdue = false');
  return next is(array(select jsonb_object_keys(v_res) order by 1), array['balance', 'limit', 'ok', 'overdue'], '... the result has exactly these four keys');
  return next is((private.check_credit(c, v_cust, 10000) ->> 'ok')::boolean, true, 'exactly at the limit is allowed');
  return next is((private.check_credit(c, v_cust, 10000.01) ->> 'ok')::boolean, false, '... a cent more is not');
  return next is((private.check_credit(c, v_cust, 0) ->> 'ok')::boolean, true, 'no new amount: still under the limit');
  perform tests.sal_post(c, v_main, v_cust, tests.sal_today(), -30000);
  perform tests.as_postgres();
  return next is(private.customer_balance(c, v_cust), 60000::numeric, 'a receipt lowers the balance');
  return next is((private.check_credit(c, v_cust, 20000) ->> 'ok')::boolean, true, '... and the same 20,000 now passes');
  -- no limit, no terms
  perform tests.sal_post(c, v_main, v_free, tests.sal_today(), 5000000);
  perform tests.as_postgres();
  v_res := private.check_credit(c, v_free, 1000000);
  return next ok((v_res ->> 'ok')::boolean and v_res -> 'limit' = 'null'::jsonb, 'a customer without a limit always passes');
  -- a credit balance
  perform tests.sal_post(c, v_main, v_free, tests.sal_today(), -6000000);
  perform tests.as_postgres();
  return next is(private.customer_balance(c, v_free), -1000000::numeric, 'a credit balance is negative');
  -- the balance is per customer and per company
  return next is(private.customer_balance(c, v_cust), 60000::numeric, 'other customers do not change it');
  return next is(tests.inv_err(format($q$select private.check_credit(%L, %L, 1)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'an unknown customer is NOT_FOUND');
  return next is(tests.inv_err(format($q$select private.check_credit(%L, %L, -1)$q$, c, v_cust)) ->> 'code', 'VALIDATION_FAILED', 'a negative amount is refused');
  return next is(tests.inv_err(format($q$select private.customer_balance(%L, %L)$q$, gen_random_uuid(), v_cust)) ->> 'code', 'NOT_FOUND',
                 'the balance is read inside the company: another company id finds nothing');
  return next is(has_function_privilege('authenticated', 'private.check_credit(uuid, uuid, numeric)', 'execute'), false, 'authenticated cannot execute check_credit');
  return next is(has_function_privilege('anon', 'private.customer_balance(uuid, uuid)', 'execute'), false, '... nor customer_balance');
end $$;

-- ------------------------------------------------------------------ 05 USD customer: limit and balance in USD
create or replace function tests.test_customers_05_usd_customer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal05@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_cust uuid; v_res jsonb;
begin
  v_cust := tests.sal_cust(c, v_o, '{"name":"دولاري","currency":"USD","credit_limit":1000}'::jsonb);
  perform tests.sal_post_usd(c, v_main, v_cust, tests.sal_today(), 900, 600);
  perform tests.as_postgres();
  return next is(private.customer_balance(c, v_cust), 900::numeric, 'the balance of a USD customer is in USD (900, not 540,000)');
  v_res := private.check_credit(c, v_cust, 200);
  return next ok(not (v_res ->> 'ok')::boolean and (v_res ->> 'limit')::numeric = 1000 and (v_res ->> 'balance')::numeric = 900, '900 + 200 > 1,000 USD: not ok');
  return next is((private.check_credit(c, v_cust, 100) ->> 'ok')::boolean, true, '900 + 100 = 1,000 USD: ok');
  -- an SDG adjustment line on the party account (what a receipt writes to settle a rate difference) is base-only: it does not move the USD balance
  perform tests.sal_post(c, v_main, v_cust, tests.sal_today(), 5000);
  perform tests.as_postgres();
  return next is(private.customer_balance(c, v_cust), 900::numeric, 'an SDG line does not change a USD balance');
  perform tests.sal_post_usd(c, v_main, v_cust, tests.sal_today(), -400, 650);
  perform tests.as_postgres();
  return next is(private.customer_balance(c, v_cust), 500::numeric, 'a USD receipt lowers it (500)');
  return next is(tests.inv_verrs(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'currency', 'SDG'))$q$, c, v_cust)), null,
                 'a currency change with ledger lines is no validation error (it is IN_USE, test 11)');
end $$;

-- ------------------------------------------------------------------ 06 overdue (payment terms)
create or replace function tests.test_customers_06_overdue()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal06@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_old date := tests.sal_year_start(); v_today date := tests.sal_today();
  v_cust uuid; v_noterms uuid; v_res jsonb;
begin
  if v_today - v_old < 3 then
    return next skip('the first days of the year: no fixture date older than the terms fits the open fiscal year', 1);
    return;
  end if;
  v_cust := tests.sal_cust(c, v_o, '{"name":"آجل","payment_terms_days":1,"credit_limit":1000000}'::jsonb);
  v_noterms := tests.sal_cust(c, v_o, '{"name":"بلا مدة"}'::jsonb);

  -- only a recent debit: not overdue
  perform tests.sal_post(c, v_main, v_cust, v_today, 1000);
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_cust, 0) ->> 'overdue')::boolean, false, 'a debit within the terms is not overdue');
  -- an old unpaid debit: overdue, and ok is false although the limit is far
  perform tests.sal_post(c, v_main, v_cust, v_old, 50000);
  perform tests.as_postgres();
  v_res := private.check_credit(c, v_cust, 0);
  return next is((v_res ->> 'overdue')::boolean, true, 'an unpaid debit older than payment_terms_days: overdue = true');
  return next is((v_res ->> 'ok')::boolean, false, '... and ok = false although the limit is far');
  return next is((v_res ->> 'balance')::numeric, 51000::numeric, '... balance 51,000');
  -- payments clear the oldest debits first
  perform tests.sal_post(c, v_main, v_cust, v_today, -20000);
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_cust, 0) ->> 'overdue')::boolean, true, 'a partial payment (20,000 of 50,000): still overdue');
  perform tests.sal_post(c, v_main, v_cust, v_today, -30000);
  perform tests.as_postgres();
  v_res := private.check_credit(c, v_cust, 0);
  return next is((v_res ->> 'overdue')::boolean, false, 'the old debt fully paid (only the recent 1,000 is open): not overdue');
  return next is((v_res ->> 'ok')::boolean, true, '... ok again');
  -- without payment terms nothing is overdue
  perform tests.sal_post(c, v_main, v_noterms, v_old, 70000);
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_noterms, 0) ->> 'overdue')::boolean, false, 'no payment_terms_days: never overdue');
  -- terms long enough to cover the old debit
  perform tests.set_claims(v_o);
  perform public.customer_upsert(c, jsonb_build_object('id', v_noterms, 'payment_terms_days', (v_today - v_old) + 1));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_noterms, 0) ->> 'overdue')::boolean, false, 'a debit exactly at its due date is not overdue yet');
  perform tests.set_claims(v_o);
  perform public.customer_upsert(c, jsonb_build_object('id', v_noterms, 'payment_terms_days', (v_today - v_old) - 1));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_noterms, 0) ->> 'overdue')::boolean, true, '... a day past it is');
  -- an old debit reversed by a credit note is cleared
  perform tests.sal_post(c, v_main, v_noterms, v_old, -70000);
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_noterms, 0) ->> 'overdue')::boolean, false, 'a settled customer (balance 0) is not overdue');
end $$;

-- ------------------------------------------------------------------ 07 the cash customer
create or replace function tests.test_customers_07_cash_customer_rules()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal07@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_cash uuid := (select id from public.customers where company_id = c and is_cash_customer); v_res jsonb; v_e jsonb;
begin
  perform tests.set_claims(v_o);
  v_e := tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, v_cash));
  return next is(v_e ->> 'code', 'IN_USE', 'the cash customer cannot be deactivated');
  return next is(v_e -> 'detail' ->> 'reason', 'cash_customer', '... reason cash_customer');
  return next is((select is_active from public.customers where id = v_cash), true, '... and stays active');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'is_active', false))$q$, c, v_cash)) -> 'detail' ->> 'reason',
                 'cash_customer', 'is_active = false through customer_upsert is refused too');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'credit_limit', 100))$q$, c, v_cash)) -> 'detail' ->> 'field',
                 'credit_limit', 'no credit limit on the cash customer');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'currency', 'USD'))$q$, c, v_cash)) -> 'detail' ->> 'field',
                 'currency', 'no USD cash customer');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'branch_ids', jsonb_build_array(%L::uuid)))$q$, c, v_cash, v_main))
                   -> 'detail' ->> 'field', 'branch_ids', 'the cash customer cannot be restricted to a branch');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'code', 'ZZ'))$q$, c, v_cash)) -> 'detail' ->> 'field',
                 'code', 'its code is fixed');
  return next ok(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'name', 'زبون نقدي', 'phone', '0911111111'))$q$, c, v_cash)) is null,
                 'its name and phone may be edited');
  -- credit checks never block it
  perform tests.sal_post(c, v_main, v_cash, tests.sal_today(), 7000000);
  perform tests.as_postgres();
  v_res := private.check_credit(c, v_cash, 9000000);
  return next ok((v_res ->> 'ok')::boolean and not (v_res ->> 'overdue')::boolean and v_res -> 'limit' = 'null'::jsonb, 'check_credit is always ok for the cash customer');
end $$;

-- ------------------------------------------------------------------ 08 a branch-restricted customer and the members of other branches
create or replace function tests.test_customers_08_branch_restriction()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal08@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_main uuid := (r ->> 'branch')::uuid; v_b2 uuid := (r ->> 'b2')::uuid;
  v_m1u uuid := tests.create_user('sal08m1@x.test'); v_m2u uuid := tests.create_user('sal08m2@x.test'); v_k2u uuid := tests.create_user('sal08k2@x.test');
  v_other uuid := tests.create_user('sal08o@x.test');
  v_rm uuid; v_rb uuid; v_all uuid; v_n uuid; v_x uuid; v_e jsonb;
  v_o2 jsonb := tests.sal_new('sal08z@x.test'); c2 uuid := (v_o2 ->> 'company')::uuid;
begin
  v_rm := tests.sal_cust(c, v_o, jsonb_build_object('name', 'للرئيسي فقط', 'branch_ids', jsonb_build_array(v_main)));
  v_rb := tests.sal_cust(c, v_o, jsonb_build_object('name', 'لفرع 2 فقط', 'branch_ids', jsonb_build_array(v_b2)));
  v_all := tests.sal_cust(c, v_o, '{"name":"للجميع"}'::jsonb);
  perform tests.add_member(c, v_m1u, 'branch_manager', array['MAIN']);
  perform tests.add_member(c, v_m2u, 'branch_manager', array['B2']);
  perform tests.add_member(c, v_k2u, 'cashier', array['B2']);
  perform tests.sal_post(c, v_main, v_rm, tests.sal_today(), 1000);

  -- RLS: what each member sees
  perform tests.as_user(v_o);
  return next is((select count(*)::int from public.customers where company_id = c), 4, 'the owner sees all four customers (cash, restricted x2, open)');
  perform tests.as_user(v_m1u);
  return next is((select array_agg(name order by name collate "C") from public.customers where company_id = c), (select array_agg(x order by x collate "C") from unnest(array['للجميع', 'للرئيسي فقط', 'عميل نقدي']) x),
                 'a MAIN manager sees the open ones and his own, not the B2 one');
  return next is((select array_agg(branch_id) from public.customer_branches where company_id = c), array[v_main], '... and only the restriction rows of his branch');
  perform tests.as_user(v_m2u);
  return next is((select array_agg(name order by name collate "C") from public.customers where company_id = c), (select array_agg(x order by x collate "C") from unnest(array['للجميع', 'لفرع 2 فقط', 'عميل نقدي']) x),
                 'a B2 manager sees the B2 one, not the MAIN one');
  perform tests.as_user(v_k2u);
  return next is((select count(*)::int from public.customers where id = v_rm), 0, 'a cashier of branch B2 does not see a customer restricted to MAIN');
  return next is((select count(*)::int from public.customers where id = v_rb), 1, '... and sees the one allowed at B2');
  return next is((select count(*)::int from public.customers where id = v_all), 1, '... and the open one');
  perform tests.as_user(v_other);
  return next is((select count(*)::int from public.customers where company_id = c), 0, 'a user of no company sees nothing');
  perform tests.as_user((v_o2 ->> 'user')::uuid);
  return next is((select count(*)::int from public.customers where company_id = c), 0, 'the owner of another company sees nothing');
  return next is((select count(*)::int from public.customers where company_id = c2), 1, '... only his own cash customer');
  perform tests.as_postgres();

  -- the RPC reads and writes follow the same rule
  perform tests.set_claims(v_m2u);
  v_e := tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_rm));
  return next is(v_e ->> 'code', 'NOT_FOUND', 'a B2 manager reading the statement of a MAIN customer: NOT_FOUND');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'name', 'سطو'))$q$, c, v_rm)) ->> 'code', 'NOT_FOUND',
                 '... updating it: NOT_FOUND');
  return next is(tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, v_rm)) ->> 'code', 'NOT_FOUND', '... deactivating it: NOT_FOUND');
  return next is((select name from public.customers where id = v_rm), 'للرئيسي فقط', '... nothing changed');
  perform tests.set_claims(v_m1u);
  return next ok(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_rm)) is null, 'the MAIN manager reads the statement of his customer');
  return next ok(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'name', 'جديد'))$q$, c, v_all)) is null,
                 '... and edits an open customer');
  -- a limited member's restriction sets stay inside his scope
  v_x := tests.sal_cust(c, v_m1u, '{"name":"افتراضي"}'::jsonb);
  return next is((select array_agg(branch_id) from public.customer_branches where customer_id = v_x), array[v_main],
                 'a limited member creating a customer without branch_ids gets one restricted to his scope');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('name', 'x', 'branch_ids', jsonb_build_array(%L::uuid)))$q$, c, v_b2)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'nor restrict one to a branch outside his scope');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'branch_ids', jsonb_build_array(%L::uuid, %L::uuid)))$q$, c, v_rm, v_main, v_b2)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'nor widen his customer to a foreign branch');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'branch_ids', '[]'::jsonb))$q$, c, v_rm)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'nor remove the last restriction of his customer (making it company-wide)');
  return next is((select array_agg(branch_id) from public.customer_branches where customer_id = v_rm), array[v_main], '... nothing was written');
  v_n := tests.sal_cust(c, v_m1u, jsonb_build_object('name', 'فرعي', 'branch_ids', jsonb_build_array(v_main)));
  return next is((select all_branches from public.customers where id = v_n), false, 'he creates a customer restricted to his branch');
  -- the owner (all branches) opens it again
  perform tests.set_claims(v_o);
  perform public.customer_upsert(c, jsonb_build_object('id', v_n, 'branch_ids', '[]'::jsonb));
  perform tests.set_claims(v_m2u);
  return next ok(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_n)) is null, 'once opened to all branches the B2 manager reads it');
end $$;

-- ------------------------------------------------------------------ 09 statement
create or replace function tests.test_customers_09_statement()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal09@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_main uuid := (r ->> 'branch')::uuid; v_b2 uuid := (r ->> 'b2')::uuid;
  v_m1u uuid := tests.create_user('sal09m@x.test');
  v_d1 date := tests.sal_year_start(); v_d2 date := tests.sal_year_start() + 1; v_today date := tests.sal_today();
  v_cust uuid; v_usd uuid; s jsonb;
begin
  if v_today - v_d1 < 3 then
    return next skip('the first days of the year: the fixture dates need three distinct days', 1);
    return;
  end if;
  v_cust := tests.sal_cust(c, v_o, '{"name":"كشف"}'::jsonb);
  v_usd := tests.sal_cust(c, v_o, '{"name":"كشف دولاري","currency":"USD"}'::jsonb);
  perform tests.add_member(c, v_m1u, 'branch_manager', array['MAIN']);
  perform tests.sal_post(c, v_main, v_cust, v_d1, 90000);
  perform tests.sal_post(c, v_main, v_cust, v_d2, -30000);
  perform tests.sal_post(c, v_b2, v_cust, v_today, 5000);
  perform tests.sal_post_usd(c, v_main, v_usd, v_d1, 300, 600);
  perform tests.sal_post_usd(c, v_main, v_usd, v_d2, -100, 610);

  perform tests.set_claims(v_o);
  s := public.customer_statement(c, v_cust, null, null);
  return next is(s #>> '{customer,name}', 'كشف', 'the statement names the customer');
  return next ok((s ->> 'opening_balance')::numeric = 0 and jsonb_array_length(s -> 'rows') = 3, 'whole history: opening 0 and three rows');
  return next is((select array_agg((x ->> 'balance')::numeric order by ord) from jsonb_array_elements(s -> 'rows') with ordinality t(x, ord)),
                 array[90000, 60000, 65000]::numeric[], 'the running balance 90,000, 60,000, 65,000');
  return next ok((s #>> '{totals,debit}')::numeric = 95000 and (s #>> '{totals,credit}')::numeric = 30000 and (s ->> 'closing_balance')::numeric = 65000,
                 'totals 95,000 / 30,000 and closing 65,000');
  return next is((s -> 'rows' -> 0 ->> 'source_type'), 'test_sales', 'each row names its source type');
  return next is((s ->> 'closing_balance')::numeric, private.customer_balance(c, v_cust), 'the closing balance equals the customer balance');
  return next is((s ->> 'branch_scoped')::boolean, false, 'an all-branches member: not branch scoped');
  s := public.customer_statement(c, v_cust, v_d2, v_today);
  return next ok((s ->> 'opening_balance')::numeric = 90000 and jsonb_array_length(s -> 'rows') = 2 and (s ->> 'closing_balance')::numeric = 65000,
                 'a range: opening 90,000 (before the range), two rows, closing 65,000');
  s := public.customer_statement(c, v_cust, v_d1, v_d1);
  return next ok(jsonb_array_length(s -> 'rows') = 1 and (s ->> 'closing_balance')::numeric = 90000, 'a one-day range');
  s := public.customer_statement(c, v_cust, v_today + 1, v_today + 5);
  return next ok(jsonb_array_length(s -> 'rows') = 0 and (s ->> 'opening_balance')::numeric = 65000 and (s ->> 'closing_balance')::numeric = 65000,
                 'an empty range carries the balance');
  return next is(tests.inv_err(format($q$select public.customer_statement(%L, %L, %L, %L)$q$, c, v_cust, v_today, v_d1)) -> 'detail' -> 'errors' -> 0 ->> 'field', 'from',
                 'from after to is refused');
  -- USD
  s := public.customer_statement(c, v_usd, null, null);
  return next ok(s ->> 'currency' = 'USD' and (s ->> 'closing_balance')::numeric = 200 and jsonb_array_length(s -> 'rows') = 2, 'a USD statement is in USD (closing 200)');
  -- a branch-limited member: the lines of his branches only
  perform tests.set_claims(v_m1u);
  s := public.customer_statement(c, v_cust, null, null);
  return next ok((s ->> 'branch_scoped')::boolean and jsonb_array_length(s -> 'rows') = 2 and (s ->> 'closing_balance')::numeric = 60000,
                 'a MAIN manager sees the MAIN lines only (closing 60,000), flagged branch_scoped');
  -- a customer of another company
  return next is(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, (select id from public.customers where company_id <> c limit 1))) ->> 'code', 'NOT_FOUND',
                 'a customer of another company is NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ 10 deactivate, reactivate
create or replace function tests.test_customers_10_deactivate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal10@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_cust uuid; v_res jsonb; s jsonb;
begin
  v_cust := tests.sal_cust(c, v_o, '{"name":"سيُعطّل"}'::jsonb);
  perform tests.sal_post(c, v_main, v_cust, tests.sal_today(), 1000);
  perform tests.set_claims(v_o);
  v_res := public.customer_deactivate(c, v_cust);
  return next is((v_res ->> 'is_active')::boolean, false, 'customer_deactivate returns is_active = false');
  return next is((select is_active from public.customers where id = v_cust), false, '... and the customer is inactive');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'customer_deactivate' and record_id = v_cust), 1, 'a customer_deactivate audit event');
  perform public.customer_deactivate(c, v_cust);
  return next is((select count(*)::int from audit.log where company_id = c and action = 'customer_deactivate' and record_id = v_cust), 1, 'deactivating twice writes no second event');
  s := public.customer_statement(c, v_cust, null, null);
  return next is((s ->> 'closing_balance')::numeric, 1000::numeric, 'the ledger of an inactive customer stays readable');
  perform public.customer_upsert(c, jsonb_build_object('id', v_cust, 'is_active', true));
  return next is((select is_active from public.customers where id = v_cust), true, 'customer_upsert {is_active: true} reactivates');
  return next is(tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'an unknown customer is NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ 11 currency lock, isolation, no direct writes
create or replace function tests.test_customers_11_currency_isolation_grants()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal11@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  r2 jsonb := tests.sal_new('sal11b@x.test'); c2 uuid := (r2 ->> 'company')::uuid; v_o2 uuid := (r2 ->> 'user')::uuid;
  v_cust uuid; v_empty uuid; v_other uuid; v_e jsonb;
begin
  v_cust := tests.sal_cust(c, v_o, '{"name":"له قيود"}'::jsonb);
  v_empty := tests.sal_cust(c, v_o, '{"name":"بلا قيود"}'::jsonb);
  v_other := tests.sal_cust(c2, v_o2, '{"name":"شركة أخرى"}'::jsonb);
  perform tests.sal_post(c, v_main, v_cust, tests.sal_today(), 1000);
  perform tests.set_claims(v_o);
  v_e := tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'currency', 'USD'))$q$, c, v_cust));
  return next is(v_e ->> 'code', 'IN_USE', 'the currency of a customer with ledger lines is fixed');
  return next is(v_e -> 'detail' ->> 'reason', 'has_entries', '... reason has_entries');
  return next ok(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'currency', 'USD'))$q$, c, v_empty)) is null,
                 'a customer without lines may change its currency');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'name', 'سطو'))$q$, c, v_other)) ->> 'code', 'NOT_FOUND',
                 'a customer id of another company is NOT_FOUND on update');
  return next is(tests.inv_err(format($q$select public.customer_deactivate(%L, %L)$q$, c, v_other)) ->> 'code', 'NOT_FOUND', '... on deactivate');
  return next is(tests.inv_err(format($q$select public.customer_statement(%L, %L)$q$, c, v_other)) ->> 'code', 'NOT_FOUND', '... on the statement');
  return next is((select name from public.customers where id = v_other), 'شركة أخرى', '... and the other company is untouched');
  -- party lines of one company never count for a customer id of another
  return next is(tests.inv_err(format($q$select private.customer_balance(%L, %L)$q$, c2, v_cust)) ->> 'code', 'NOT_FOUND', 'the balance never crosses companies');

  -- grants: select only, for authenticated only
  perform tests.as_user(v_o);
  return next throws_ok(format($q$insert into public.customers (company_id, code, name) values (%L, 'X1', 'x')$q$, c), '42501', null, 'authenticated cannot insert into customers');
  return next throws_ok(format($q$update public.customers set name = 'x' where id = %L$q$, v_cust), '42501', null, '... nor update');
  return next throws_ok(format($q$delete from public.customers where id = %L$q$, v_cust), '42501', null, '... nor delete');
  return next throws_ok(format($q$insert into public.customer_branches (company_id, customer_id, branch_id) values (%L, %L, %L)$q$, c, v_cust, v_main), '42501', null,
                        'authenticated cannot write customer_branches either');
  perform tests.as_anon();
  return next throws_ok($q$select count(*) from public.customers$q$, '42501', null, 'anon cannot read customers');
  return next throws_ok($q$select count(*) from public.customer_branches$q$, '42501', null, '... nor customer_branches');
  perform tests.as_postgres();
  return next ok((select relrowsecurity and relforcerowsecurity from pg_class where oid = 'public.customers'::regclass), 'customers has RLS enabled and forced');
  return next ok((select relrowsecurity and relforcerowsecurity from pg_class where oid = 'public.customer_branches'::regclass), 'customer_branches has RLS enabled and forced');
  return next is((select count(*)::int from pg_trigger where tgrelid = 'public.customers'::regclass and tgname = 'audit_customers'), 1, 'customers has the audit trigger');
  return next is((select count(*)::int from pg_trigger where tgrelid = 'public.customer_branches'::regclass and tgname = 'audit_customer_branches'), 1,
                 'customer_branches has the audit trigger');
  -- a customer row cannot point at another company's price list
  return next throws_ok(format($q$update public.customers set price_list_id = (select id from public.price_lists where company_id = %L limit 1) where id = %L$q$, c2, v_cust),
                        '23503', null, 'the price list must belong to the same company');
  return next throws_ok(format($q$insert into public.customer_branches (company_id, customer_id, branch_id) values (%L, %L, (select id from public.branches where company_id = %L limit 1))$q$, c, v_cust, c2),
                        '23503', null, 'a restriction row cannot name a branch of another company');
end $$;

-- ------------------------------------------------------------------ 12 the backfill block of the migration (what CI runs on the upgraded database)
create or replace function tests.test_customers_12_backfill_block()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('sal12@x.test'); c uuid; c_full uuid := (tests.sal_new('sal12f@x.test') ->> 'company')::uuid;
  c_nolist uuid; v_cash_before uuid; v_fp text; v_fp2 text;
begin
  -- a company as T001 left it (no price lists, no customers)
  c := tests.create_company_fixture(v_o);
  -- a company whose cash customer was never created: the onboarded one loses it
  perform tests.as_postgres();
  delete from public.customers where company_id = c_full;
  c_nolist := c;
  return next is((select count(*)::int from public.customers where company_id = c), 0, 'a T001 company has no customers');
  perform tests.set_claims(null);
  perform tests.sal_run_backfill();
  return next is((select count(*)::int from public.customers where company_id = c and is_cash_customer), 1, 'the backfill gives the company a cash customer');
  return next ok((select name = 'عميل نقدي' and code = 'CASH' and all_branches and is_active and currency = 'SDG' and credit_limit is null from public.customers
                   where company_id = c and is_cash_customer), '... «عميل نقدي», all branches, SDG, no limit');
  return next is((select price_list_id from public.customers where company_id = c and is_cash_customer), null, '... without a price list when the company has none');
  return next is((select price_list_id from public.customers where company_id = c_full and is_cash_customer),
                 (select id from public.price_lists where company_id = c_full and is_default), 'a company with a default list: the cash customer is on it');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'customers' and action = 'insert' and user_id is null), 1,
                 'the backfill insert is audited without a user');
  -- a company that already has one is left alone; a second run changes nothing
  select id into v_cash_before from public.customers where company_id = c and is_cash_customer;
  select md5(coalesce(string_agg(id::text || code || name || coalesce(price_list_id::text, ''), ',' order by id), '')) into v_fp from public.customers;
  perform tests.sal_run_backfill();
  select md5(coalesce(string_agg(id::text || code || name || coalesce(price_list_id::text, ''), ',' order by id), '')) into v_fp2 from public.customers;
  return next is(v_fp2, v_fp, 'a second run changes nothing');
  return next is((select id from public.customers where company_id = c and is_cash_customer), v_cash_before, '... the existing cash customer is the same row');
  -- every company has exactly one after the backfill
  return next is((select count(*)::int from public.companies co where (select count(*) from public.customers x where x.company_id = co.id and x.is_cash_customer) <> 1), 0,
                 'every company has exactly one cash customer');
end $$;

-- ------------------------------------------------------------------ 13 branch-limited members and restriction sets / credit terms (fix round 1)
create or replace function tests.test_customers_13_limited_member_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sal_new('sal13@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_main uuid := (r ->> 'branch')::uuid; v_b2 uuid := (r ->> 'b2')::uuid;
  v_m1u uuid := tests.create_user('sal13m1@x.test');
  v_both uuid; v_wide uuid; v_only uuid; v_pl uuid := (select id from public.price_lists where company_id = c and name_ar = 'جملة');
begin
  perform tests.add_member(c, v_m1u, 'branch_manager', array['MAIN']);
  v_both := tests.sal_cust(c, v_o, jsonb_build_object('name', 'فرعين', 'credit_limit', 1000, 'branch_ids', jsonb_build_array(v_main, v_b2)));
  v_wide := tests.sal_cust(c, v_o, '{"name":"عام","credit_limit":2000}'::jsonb);
  v_only := tests.sal_cust(c, v_o, jsonb_build_object('name', 'رئيسي', 'credit_limit', 3000, 'branch_ids', jsonb_build_array(v_main)));

  perform tests.set_claims(v_m1u);
  -- (1) round trip of what he sees: the B2 row survives
  perform public.customer_upsert(c, jsonb_build_object('id', v_both, 'name', 'فرعين معدّل', 'branch_ids', jsonb_build_array(v_main)));
  return next is((select array_agg(branch_id order by branch_id) from public.customer_branches where customer_id = v_both),
                 (select array_agg(x order by x) from unnest(array[v_main, v_b2]) x), '{MAIN,B2} customer, MAIN manager sends [MAIN]: the B2 row survives');
  -- he may drop his own branch while another remains, and add it back
  perform public.customer_upsert(c, jsonb_build_object('id', v_both, 'branch_ids', '[]'::jsonb));
  return next is((select array_agg(branch_id) from public.customer_branches where customer_id = v_both), array[v_b2],
                 'he removes his own branch (the B2 row stays)');
  perform tests.set_claims(v_o);
  perform public.customer_upsert(c, jsonb_build_object('id', v_both, 'branch_ids', jsonb_build_array(v_main, v_b2)));
  perform tests.set_claims(v_m1u);
  -- (2) refusals
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'branch_ids', jsonb_build_array(%L::uuid)))$q$, c, v_wide, v_main)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'a limited member cannot narrow a company-wide customer to his branch');
  return next ok((select all_branches from public.customers where id = v_wide) and not exists (select 1 from public.customer_branches where customer_id = v_wide),
                 '... the customer is unchanged');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'branch_ids', '[]'::jsonb))$q$, c, v_only)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'nor remove the last restriction of a customer');
  return next ok(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'name', 'اسم', 'branch_ids', '[]'::jsonb))$q$, c, v_wide)) is null,
                 'an empty set on a company-wide customer is a no-op, not an error');
  -- (3) credit terms
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'credit_limit', 99999999))$q$, c, v_wide)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'a limited member cannot change the credit limit of a company-wide customer');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'payment_terms_days', 90))$q$, c, v_both)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', '... nor the payment terms of a customer also open to B2');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_list_id', %L::uuid))$q$, c, v_both, v_pl)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', '... nor the price list');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'currency', 'USD'))$q$, c, v_wide)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', '... nor the currency of a company-wide customer');
  return next is(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'currency', 'USD'))$q$, c, v_both)) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', '... nor of one also open to B2');
  return next is((select currency from public.customers where id in (v_wide)), 'SDG', '... currency unchanged');
  return next ok((select credit_limit = 2000 from public.customers where id = v_wide) and (select payment_terms_days is null and credit_limit = 1000 from public.customers where id = v_both),
                 '... nothing was written');
  return next ok(tests.inv_err(format($q$select public.customer_upsert(%L, jsonb_build_object('id', %L::uuid, 'name', 'نفس القيم', 'credit_limit', 1000))$q$, c, v_both)) is null,
                 'resending the unchanged credit limit is not a change');
  -- allowed: a customer restricted to branches inside his scope only
  perform public.customer_upsert(c, jsonb_build_object('id', v_only, 'credit_limit', 4000, 'payment_terms_days', 15, 'price_list_id', v_pl));
  return next ok((select credit_limit = 4000 and payment_terms_days = 15 and price_list_id = v_pl from public.customers where id = v_only),
                 'he changes the credit terms of a customer whose branches are all inside his scope');
  -- the owner (all branches) keeps full replace semantics and can change anything
  perform tests.set_claims(v_o);
  perform public.customer_upsert(c, jsonb_build_object('id', v_both, 'credit_limit', 5000, 'branch_ids', jsonb_build_array(v_b2)));
  return next ok((select credit_limit = 5000 from public.customers where id = v_both) and (select array_agg(branch_id) from public.customer_branches where customer_id = v_both) = array[v_b2],
                 'an all-branches member replaces the whole set and changes credit terms');
  perform public.customer_upsert(c, jsonb_build_object('id', v_both, 'branch_ids', '[]'::jsonb));
  return next ok((select all_branches from public.customers where id = v_both), '... and may open a customer to all branches');
end $$;
