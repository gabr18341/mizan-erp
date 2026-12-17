-- T005 Task 3 (migration 20270120000002, decision F): import_suppliers_validate / import_suppliers_apply (the import_customers pattern).
--   isp_01 the wrong cells are named row by row; a clean file is previewed
--   isp_02 apply: atomic (a refusal while writing rolls everything back, with its row), replay / DUPLICATE / conflict, the job and its audit
--   isp_03 balances: a USD supplier's opening through supplier_opening_set; a file with balances needs accounting.opening
-- Helpers: purchases_suppliers/suppliers.test.sql (tests.sup_*), sales/invoices.test.sql (tests.sinv_new), inventory (tests.tr_k, tests.inv_err).

create or replace function tests.isp_v(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.import_suppliers_validate(tests.tr_k(r, 'company'), p_rows);
end $$;

create or replace function tests.isp_a(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.sup_err(r, p_user, format($q$select public.import_suppliers_apply(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_rows));
end $$;

create or replace function tests.isp_apply(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.import_suppliers_apply(tests.tr_k(r, 'company'), p_rows);
end $$;

create or replace function tests.isp_n(r jsonb)
returns int language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select count(*)::int from public.suppliers where company_id = tests.tr_k(r, 'company'));
end $$;

-- ------------------------------------------------------------------ isp_01 the wrong cells, row by row
create or replace function tests.test_isp_01_row_errors()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('isp01@x.test'); v jsonb;
begin
  perform tests.sup_up(r, 'acc_u', '{"name":"مورد قائم","phone":"0912000300"}'::jsonb);
  v := tests.isp_v(r, 'acc_u', jsonb_build_array(
         jsonb_build_object('name', 'مورد صحيح', 'phone', '٠٩١٢٣٤٥٦٧٨'),
         jsonb_build_object('name', ' ', 'phone', 'abc'),
         jsonb_build_object('name', 'ج', 'branch', 'فرع غير موجود', 'opening_balance', 10),
         jsonb_build_object('name', 'د', 'opening_balance', -5),
         jsonb_build_object('name', 'هـ', 'currency', 'EUR', 'color', 'red'),
         jsonb_build_object('name', 'و', 'payment_terms_days', 4000, 'opening_balance', 100),
         jsonb_build_object('name', 'مورد صحيح', 'phone', '0912345678'),
         jsonb_build_object('name', 'مورد قائم', 'phone', '0912-000-300'),
         jsonb_build_object('name', ' مورد قائم', 'phone', '0912 000 300')));
  return next is(v ->> 'valid', 'false', 'a file with wrong rows is not valid');
  return next is((select string_agg((e ->> 'row') || ':' || (e ->> 'field') || '/' || (e ->> 'code'), ' ' order by n) from jsonb_array_elements(v -> 'errors') with ordinality x(e, n)),
                 '2:name/required 2:phone/invalid 3:branch/not_found 4:opening_balance/credit_not_supported 5:color/unknown 5:currency/invalid '
                 || '6:payment_terms_days/invalid 6:opening_balance/branch_required 7:name/duplicate_row 8:name/duplicate 9:name/duplicate_row',
                 'each wrong cell is named by row and field (a debit opening is deferred; a balance needs a branch in a two-branch company; '
                 || 'the phone is compared by its digits: spaces and dashes make no other supplier)');
  return next is(v ->> 'suppliers', '0', 'nothing would be created');
  v := tests.isp_v(r, 'acc_u', jsonb_build_array(jsonb_build_object('name', 'مورد صحيح', 'phone', '٠٩١٢٣٤٥٦٧٨', 'branch', 'B', 'opening_balance', '١٥٠٠٫٥٠',
                                                                     'payment_terms_days', '30', 'address', 'بحري')));
  return next is(v ->> 'valid', 'true', 'a clean file is valid');
  return next is((v -> 'preview' -> 0 ->> 'phone') || ':' || (v -> 'preview' -> 0 ->> 'opening_balance') || ':' || (v -> 'preview' -> 0 ->> 'payment_terms_days'),
                 '0912345678:1500.50:30', 'Arabic-Indic digits and the Arabic decimal separator are read');
  return next is(v -> 'preview' -> 0 ->> 'opening_branch_id', r ->> 'b', 'the branch of the balance is found by its code');
  return next is((v ->> 'suppliers') || '/' || (v ->> 'openings'), '1/1', 'one supplier, one opening');
end $$;

-- ------------------------------------------------------------------ isp_02 apply: atomic, replay
create or replace function tests.test_isp_02_apply_atomic_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('isp02@x.test'); c uuid := tests.tr_k(r, 'company'); n0 int; e jsonb; q uuid := gen_random_uuid(); p jsonb; o jsonb; o2 jsonb; n1 int;
begin
  n0 := tests.isp_n(r);
  e := tests.isp_a(r, 'acc_u', jsonb_build_array(jsonb_build_object('name', 'أ'), jsonb_build_object('name', 'ب', 'currency', 'EUR')));
  return next is((e ->> 'code') || ':' || (e -> 'detail' -> 'errors' -> 0 ->> 'row'), 'VALIDATION_FAILED:2', 'one wrong row refuses the import, naming the row');
  return next is(tests.isp_n(r), n0, '... and no supplier of the file is created');
  -- replay
  p := jsonb_build_object('request_id', q, 'file_name', 'suppliers.xlsx', 'rows', jsonb_build_array(
         jsonb_build_object('name', 'شركة النيل للتوريدات', 'phone', '0912000001', 'payment_terms_days', 30, 'notes', 'مورد رئيسي'),
         jsonb_build_object('name', 'مخازن الأمل', 'phone', '0912000002')));
  o := tests.isp_apply(r, 'acc_u', p);
  return next is((o ->> 'status') || ':' || (o ->> 'suppliers') || ':' || (o ->> 'openings'), 'applied:2:0', 'the import creates two suppliers');
  perform tests.as_postgres();
  return next is((select string_agg(code || '/' || coalesce(payment_terms_days::text, '-') || '/' || coalesce(notes, '-'), ' ' order by code) from public.suppliers where company_id = c),
                 'S00001/30/مورد رئيسي S00002/-/-', 'with the next codes, the terms and the notes');
  return next is((select kind || ':' || file_name from public.import_jobs where company_id = c and client_request_id = q), 'suppliers:suppliers.xlsx', 'one import job');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'import_suppliers_apply'), 1, 'one import_suppliers_apply audit event');
  return next is(tests.sup_count(r, 'acc_u', 'import_jobs') || '/' || tests.sup_count(r, 'bm_u', 'import_jobs'), '1/0',
                 'the job is read with purchases.suppliers.manage (an accountant), not by a branch manager');
  n1 := tests.isp_n(r);
  o2 := tests.isp_apply(r, 'acc_u', p);
  return next is(o2 ->> 'replayed', 'true', 'the same request again is replayed');
  return next is(o2 - 'replayed', o, '... with the stored result');
  return next is(tests.isp_n(r), n1, '... and nothing is written');
  e := tests.isp_a(r, 'user', p);
  return next is(e ->> 'code', 'DUPLICATE', 'another user with the same request id: DUPLICATE');
  e := tests.isp_a(r, 'acc_u', jsonb_set(p, '{rows,1,name}', '"غيره"'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'conflict', 'other rows with the same request id: request_id/conflict');
  e := tests.isp_a(r, 'acc_u', p - 'request_id');
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'duplicate', 'the same suppliers again without a request id: name/duplicate');
  -- a refusal met while writing (the opening of row 2 in a closed period) rolls everything back, with its row number
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c;
  e := tests.isp_a(r, 'acc_u', jsonb_build_array(jsonb_build_object('name', 'أ'), jsonb_build_object('name', 'ب', 'branch', 'B', 'opening_balance', 100)));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'row'), 'PERIOD_CLOSED:2', 'a refusal while writing is raised with its row');
  return next is(tests.isp_n(r), n1, '... and the first row is rolled back too');
end $$;

-- ------------------------------------------------------------------ isp_03 balances
create or replace function tests.test_isp_03_balances()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('isp03@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; v_id uuid; e jsonb; f jsonb;
begin
  o := tests.isp_apply(r, 'acc_u', jsonb_build_array(
         jsonb_build_object('name', 'مستورد', 'currency', 'دولار', 'branch', 'B', 'opening_balance', '١٢٠٫٥٠'),
         jsonb_build_object('name', 'مورد بلا رصيد', 'opening_balance', 0)));
  return next is((o ->> 'suppliers') || '/' || (o ->> 'openings'), '2/1', 'two suppliers, one opening');
  perform tests.as_postgres();
  select id into v_id from public.suppliers where company_id = c and name = 'مستورد';
  return next is((select currency from public.suppliers where id = v_id), 'USD', 'the supplier is in USD');
  return next is((select currency || ' ' || trim_scale(amount) || ' ' || status || ' ' || (branch_id = tests.tr_k(r, 'b')) from public.supplier_openings where supplier_id = v_id),
                 'USD 120.5 posted true', 'its opening of 120.50 USD at branch B (supplier_opening_set)');
  return next is(tests.sop_ledger(r, v_id), 120.5::numeric, 'the ledger owes him 120.50 USD');
  -- a file with a balance needs accounting.opening (here withdrawn from the accountant)
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'accounting.opening', false);
  f := jsonb_build_array(jsonb_build_object('name', 'مورد جديد', 'branch', 'MAIN', 'opening_balance', 50));
  e := tests.sup_err(r, 'acc_u', format($q$select public.import_suppliers_validate(%L, %L)$q$, c, f));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:accounting.opening', 'validate: a balance needs accounting.opening');
  e := tests.isp_a(r, 'acc_u', f);
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:accounting.opening', 'apply too');
  o := tests.isp_apply(r, 'acc_u', jsonb_build_array(jsonb_build_object('name', 'مورد جديد')));
  return next is(o ->> 'suppliers', '1', 'without a balance the accountant still imports');
  -- at most 500 rows carry an opening (each posts an entry)
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and role_code = 'accountant' and permission = 'accounting.opening';
  f := (select jsonb_agg(jsonb_build_object('name', 'مورد ' || i, 'branch', 'B', 'opening_balance', 1)) from generate_series(1, 501) i);
  e := tests.sup_err(r, 'acc_u', format($q$select public.import_suppliers_validate(%L, %L)$q$, c, f));
  return next is(e -> 'detail' -> 'errors', '[{"field":"rows","code":"too_many_openings","max":500}]'::jsonb, '501 rows with an opening: too_many_openings (max 500)');
  e := tests.sup_err(r, 'cash_u', format($q$select public.import_suppliers_validate(%L, '[{"name":"x"}]')$q$, c));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.suppliers.manage', 'a cashier cannot import suppliers');
end $$;
