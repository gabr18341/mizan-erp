-- T005 Task 2 (migration 20270120000001, decision C): import_customers_validate / import_customers_apply.
-- Helpers: sales/invoices.test.sql (tests.sinv_new: owner `user`, branches MAIN and B, a USD rate 2650), inventory (tests.tr_k, tests.inv_err).

create or replace function tests.imc_v(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.import_customers_validate(tests.tr_k(r, 'company'), p_rows);
end $$;

create or replace function tests.imc_a(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.import_customers_apply(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_rows));
end $$;

create or replace function tests.imc_apply(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.import_customers_apply(tests.tr_k(r, 'company'), p_rows);
end $$;

create or replace function tests.imc_n(r jsonb)
returns int language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select count(*)::int from public.customers where company_id = tests.tr_k(r, 'company'));
end $$;

-- ------------------------------------------------------------------ imc_01 the wrong rows are pointed out, row by row
create or replace function tests.test_imc_01_row_errors()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('imc01@x.test'); v jsonb; x jsonb;
begin
  v := tests.imc_v(r, 'user', jsonb_build_array(
         jsonb_build_object('name', 'عميل صحيح', 'phone', '٠٩١٢٣٤٥٦٧٨'),
         jsonb_build_object('name', ' ', 'phone', 'abc'),
         jsonb_build_object('name', 'ج', 'branches', 'فرع غير موجود'),
         jsonb_build_object('name', 'د', 'opening_balance', -5),
         jsonb_build_object('name', 'هـ', 'currency', 'EUR', 'color', 'red'),
         jsonb_build_object('name', 'و', 'credit_limit', '10.555', 'payment_terms_days', 4000)));
  return next is(v ->> 'valid', 'false', 'a file with wrong rows is not valid');
  return next is((select string_agg((e ->> 'row') || ':' || (e ->> 'field') || '/' || (e ->> 'code'), ' ' order by n) from jsonb_array_elements(v -> 'errors') with ordinality x(e, n)),
                 '2:name/required 2:phone/invalid 3:branches/not_found 4:opening_balance/credit_not_supported 5:color/unknown 5:currency/invalid 6:credit_limit/invalid 6:payment_terms_days/invalid',
                 'each wrong cell is named by row and field (a credit opening is refused: O40)');
  return next is(v ->> 'customers', '0', 'nothing would be created');
  v := tests.imc_v(r, 'user', jsonb_build_array(jsonb_build_object('name', 'عميل صحيح', 'phone', '٠٩١٢٣٤٥٦٧٨', 'branches', 'B', 'credit_limit', 5000)));
  return next is(v ->> 'valid', 'true', 'a clean file is valid');
  return next is(v -> 'preview' -> 0 ->> 'phone', '0912345678', 'Arabic-Indic digits are read as ASCII');
  return next is(v -> 'preview' -> 0 -> 'branch_ids' ->> 0, r ->> 'b', 'a branch is found by its code');
  -- fix round 1 (I3): at most 500 rows may carry an opening (each posts an entry)
  x := tests.inv_err(format($q$select public.import_customers_validate(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'),
         (select jsonb_agg(jsonb_build_object('name', 'ع' || g, 'opening_balance', 10)) from generate_series(1, 501) g)));
  return next is((x -> 'detail' -> 'errors' -> 0 ->> 'code') || ':' || (x -> 'detail' -> 'errors' -> 0 ->> 'max'), 'too_many_openings:500',
                 '501 rows with an opening: too_many_openings, max 500');
end $$;

-- ------------------------------------------------------------------ imc_02 apply is atomic
create or replace function tests.test_imc_02_apply_atomic()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('imc02@x.test'); n0 int; e jsonb;
begin
  n0 := tests.imc_n(r);
  e := tests.imc_a(r, 'user', jsonb_build_array(jsonb_build_object('name', 'أ'), jsonb_build_object('name', 'ب', 'currency', 'EUR')));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'one wrong row refuses the import');
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'row', '2', '... naming the row');
  return next is(tests.imc_n(r), n0, '... and no customer of the file is created');
  -- a refusal met while writing (the opening of a row in a closed period) rolls everything back, with its row number
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = tests.tr_k(r, 'company');
  e := tests.imc_a(r, 'user', jsonb_build_array(jsonb_build_object('name', 'أ'), jsonb_build_object('name', 'ب', 'branches', 'B', 'opening_balance', 100)));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'row'), 'PERIOD_CLOSED:2', 'a refusal while writing is raised with its row');
  return next is(tests.imc_n(r), n0, '... and the first row is rolled back too');
end $$;

-- ------------------------------------------------------------------ imc_03 the request id: replay, another user, other rows
create or replace function tests.test_imc_03_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('imc03@x.test'); c uuid := tests.tr_k(r, 'company'); q uuid := gen_random_uuid(); p jsonb; o jsonb; o2 jsonb; n1 int; e jsonb;
begin
  p := jsonb_build_object('request_id', q, 'file_name', 'customers.xlsx', 'rows', jsonb_build_array(
         jsonb_build_object('name', 'متجر الأمل', 'phone', '0912000001', 'credit_limit', 50000, 'payment_terms_days', 30, 'branches', 'B'),
         jsonb_build_object('name', 'بقالة النور', 'phone', '0912000002')));
  o := tests.imc_apply(r, 'user', p);
  return next is(o ->> 'status' || ':' || (o ->> 'customers'), 'applied:2', 'the import creates two customers');
  perform tests.as_postgres();
  return next is((select credit_limit || '/' || payment_terms_days || '/' || all_branches from public.customers where company_id = c and name = 'متجر الأمل'),
                 '50000.0000/30/false', 'with the credit limit, the terms and the branch restriction');
  return next ok((select code ~ '^C[0-9]{5}$' from public.customers where company_id = c and name = 'بقالة النور'), '... and the next customer code');
  return next is((select kind || ':' || file_name from public.import_jobs where company_id = c and client_request_id = q), 'customers:customers.xlsx', 'one import job');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'import_customers_apply'), 1, 'one import_customers_apply audit event');
  n1 := tests.imc_n(r);
  o2 := tests.imc_apply(r, 'user', p);
  return next is(o2 ->> 'replayed', 'true', 'the same request again is replayed');
  return next is(o2 - 'replayed', o, '... with the stored result');
  return next is(tests.imc_n(r), n1, '... and nothing is written');
  e := tests.imc_a(r, 'mgr_u', p);
  return next is(e ->> 'code', 'DUPLICATE', 'another user with the same request id: DUPLICATE');
  e := tests.imc_a(r, 'user', jsonb_set(p, '{rows,1,name}', '"غيره"'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'conflict', 'other rows with the same request id: request_id/conflict');
  -- without a request id the same file again is refused (the customers exist)
  e := tests.imc_a(r, 'user', p - 'request_id');
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'duplicate', 'the same customers again without a request id: name/duplicate');
end $$;

-- ------------------------------------------------------------------ imc_04 a USD customer with an opening balance (customer_opening_set)
create or replace function tests.test_imc_04_usd_opening()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('imc04@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; v_id uuid;
begin
  o := tests.imc_apply(r, 'user', jsonb_build_array(
         jsonb_build_object('name', 'مستورد', 'currency', 'دولار', 'branches', 'B', 'opening_balance', '١٢٠٫٥٠'),
         jsonb_build_object('name', 'عميل بلا رصيد', 'opening_balance', 0)));
  return next is((o ->> 'customers') || '/' || (o ->> 'openings'), '2/1', 'two customers, one opening');
  perform tests.as_postgres();
  select id into v_id from public.customers where company_id = c and name = 'مستورد';
  return next is((select currency from public.customers where id = v_id), 'USD', 'the customer is in USD');
  return next is((select currency || ' ' || amount || ' @' || exchange_rate || ' = ' || amount_base || ' ' || status || ' ' || (branch_id = tests.tr_k(r, 'b'))
                    from public.customer_openings where customer_id = v_id),
                 'USD 120.5000 @2650.00000000 = 319325.0000 posted true', 'the opening: 120.50 USD at the rate, posted at the listed branch');
  return next is((select sum(debit) - sum(credit) from public.journal_lines l join public.customer_openings x on x.journal_entry_id = l.entry_id
                   where x.customer_id = v_id), 0::numeric, 'its entry balances (AR against 3214)');
  return next is((select count(*)::int from public.customer_openings where company_id = c), 1, 'a zero balance is no opening');
end $$;

-- ------------------------------------------------------------------ imc_05 the permissions
create or replace function tests.test_imc_05_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('imc05@x.test'); e jsonb;
begin
  e := tests.imc_a(r, 'mgr_u', jsonb_build_array(jsonb_build_object('name', 'أ', 'opening_balance', 100)));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:accounting.opening',
                 'a balance needs accounting.opening (a branch manager has none)');
  e := tests.imc_a(r, 'cash_u', jsonb_build_array(jsonb_build_object('name', 'أ')));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:sales.customers.manage', 'a cashier cannot import customers');
  e := tests.imc_a(r, 'bm_u', jsonb_build_array(jsonb_build_object('name', 'أ', 'branches',
         (select code from public.branches where id = tests.tr_k(r, 'main')))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'out_of_scope', 'a branch outside the caller''s branches is a row error');
end $$;

-- ------------------------------------------------------------------ imc_06 duplicates in the file, the import job's visibility, read-only
create or replace function tests.test_imc_06_duplicates_rls()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('imc06@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; e jsonb; n int;
begin
  v := tests.imc_v(r, 'user', jsonb_build_array(jsonb_build_object('name', 'تكرار', 'phone', '0911111111'), jsonb_build_object('name', 'تكرار', 'phone', '0911111111')));
  return next is((v -> 'errors' -> 0 ->> 'row') || ':' || (v -> 'errors' -> 0 ->> 'code') || ':' || (v -> 'errors' -> 0 ->> 'value'), '2:duplicate_row:1',
                 'the same name and phone twice in the file: the later row names the first');
  -- fix round 1 (m6): the phone is compared by its digits, as customer_upsert stores it as typed
  v := tests.imc_v(r, 'user', jsonb_build_array(jsonb_build_object('name', 'تكرار', 'phone', '0911 111 111'), jsonb_build_object('name', 'تكرار', 'phone', '0911-111-111')));
  return next is((v -> 'errors' -> 0 ->> 'row') || ':' || (v -> 'errors' -> 0 ->> 'code'), '2:duplicate_row', '... also when the phone is spaced or dashed differently');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.customer_upsert(c, '{"name":"قائم","phone":"0922 222 222"}'::jsonb);
  v := tests.imc_v(r, 'user', jsonb_build_array(jsonb_build_object('name', ' قائم ', 'phone', '٠٩٢٢٢٢٢٢٢٢')));
  return next is(v -> 'errors' -> 0 ->> 'code', 'duplicate', 'an existing customer with the same name and phone digits: duplicate');
  perform tests.imc_apply(r, 'user', jsonb_build_array(jsonb_build_object('name', 'عميل')));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  set local role authenticated;
  select count(*)::int into n from public.import_jobs where company_id = c;
  reset role;
  return next is(n, 0, 'a storekeeper (items manager) does not read a customers import job');
  perform tests.as_user(tests.tr_k(r, 'user'));
  set local role authenticated;
  select count(*)::int into n from public.import_jobs where company_id = c;
  reset role;
  return next is(n, 1, 'the owner does');
  perform tests.as_postgres();
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '10 days' where id = c;
  return next is(tests.imc_v(r, 'user', jsonb_build_array(jsonb_build_object('name', 'جديد'))) ->> 'valid', 'true', 'a read-only company may validate');
  e := tests.imc_a(r, 'user', jsonb_build_array(jsonb_build_object('name', 'جديد')));
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', '... but not apply');
end $$;
