-- Mizan missing fields, wave-2 merge of M5 (20270121000005) and M6 (20270121000006): audit_log_list's latest body (20270121000006) is M5's
-- body plus M6's lines, over M4's (20270121000004). One answer must keep all three filters at once:
--   ali_01 one call, three callers: the owner (every right) sees the national ID in the customers row images, the supplier_bank rows and
--          the employee_identity rows of both branches; an all-branch auditor without sales.customers.manage, the bank rights or
--          hr.employees.manage gets the customers rows without the national ID, no supplier_bank row and no employee_identity row; an
--          auditor of B1 only with every right (hr.employees.manage by override) gets the national ID, the supplier_bank rows and the
--          identity rows of the employee of B1, never those of the employee of B2
--   ali_02 the filters are independent: a bank right given back alone shows the supplier_bank rows and nothing else; sales.customers.manage
--          given back alone shows the national ID and nothing else
-- Self-contained (only supabase/tests/_helpers.sql), so this directory's bundle stays small: the rows are written as postgres, straight into
-- the tables, and the audit triggers write the audit.log rows audit_log_list reads.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a company of two branches (B1, B2; tests.create_company_fixture, owner `user`), a customer with a national ID (every branch), a supplier
-- with bank data, employees e1 (B1) and e2 (B2) with an identity each, and two auditors: `ext` (external_accountant, every branch) and
-- `accm` (accountant, B1 only). Overrides: external_accountant loses sales.customers.manage, purchases.suppliers.manage and
-- purchases.payment.post (it never had hr.employees.manage); accountant gains hr.employees.manage.
create or replace function tests.ali_new(p_email text)
returns jsonb language plpgsql as $$
declare
  v_u uuid; c uuid; v_cu uuid; v_su uuid; e1 uuid; e2 uuid; v_ext uuid; v_accm uuid;
begin
  perform tests.as_postgres();
  v_u := tests.create_user(p_email);
  c := tests.create_company_fixture(v_u, 2);
  insert into public.customers (company_id, code, name, national_id, tax_number) values (c, 'ALI1', 'عميل الدمج', 'NID-ALI-501', '300-501')
    returning id into v_cu;
  insert into public.suppliers (company_id, code, name, tax_number) values (c, 'SALI1', 'مورد الدمج', '300-502') returning id into v_su;
  insert into public.supplier_bank (company_id, supplier_id, bank_name, bank_account_no) values (c, v_su, 'بنك الدمج', '7770001112');
  insert into public.employees (company_id, branch_id, code, full_name, hired_on)
  values (c, tests.branch_id(c, 'B1'), 'EALI1', 'موظف الفرع الأول', date '2020-01-01') returning id into e1;
  insert into public.employees (company_id, branch_id, code, full_name, hired_on)
  values (c, tests.branch_id(c, 'B2'), 'EALI2', 'موظف الفرع الثاني', date '2020-01-01') returning id into e2;
  insert into public.employee_identity (company_id, employee_id, id_type, id_number) values (c, e1, 'national_id', 'IDALI0001'), (c, e2, 'national_id', 'IDALI0002');
  v_ext := tests.create_user('ext.' || p_email); perform tests.add_member(c, v_ext, 'external_accountant', null);
  v_accm := tests.create_user('accm.' || p_email); perform tests.add_member(c, v_accm, 'accountant', array['B1']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (c, 'external_accountant', 'sales.customers.manage', false), (c, 'external_accountant', 'purchases.suppliers.manage', false),
         (c, 'external_accountant', 'purchases.payment.post', false), (c, 'accountant', 'hr.employees.manage', true);
  if (select count(*) from audit.log l where l.company_id = c and l.table_name in ('customers', 'supplier_bank', 'employee_identity')) <> 4 then
    raise exception 'ali_new: the audit rows of the fixture were not written';
  end if;
  return jsonb_build_object('company', c, 'user', v_u, 'cu', v_cu, 'su', v_su, 'e1', e1, 'e2', e2, 'ext', v_ext, 'accm', v_accm);
end $$;

-- audit_log_list as a user, every table (limit 200): the items
create or replace function tests.ali_items(r jsonb, p_user text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user((r ->> p_user)::uuid);
  v := public.audit_log_list((r ->> 'company')::uuid, jsonb_build_object('limit', 200)) -> 'items';
  perform tests.as_postgres();
  return v;
end $$;

-- the items of one table
create or replace function tests.ali_of(p_items jsonb, p_table text)
returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(e order by n), '[]'::jsonb) from jsonb_array_elements(p_items) with ordinality x(e, n) where e ->> 'table_name' = p_table
$$;

-- whether a row image of the employee_identity items names an employee
create or replace function tests.ali_has_emp(p_items jsonb, p_employee text)
returns boolean language sql immutable as $$
  select exists (select 1 from jsonb_array_elements(tests.ali_of(p_items, 'employee_identity')) e
                  where coalesce(e -> 'new_data', e -> 'old_data') ->> 'employee_id' = p_employee)
$$;

-- whether some customers item of the customer carries national_id in its images
create or replace function tests.ali_cust_nid(p_items jsonb, p_customer text)
returns boolean language sql immutable as $$
  select exists (select 1 from jsonb_array_elements(tests.ali_of(p_items, 'customers')) e
                  where e ->> 'record_id' = p_customer and ((e -> 'new_data') ? 'national_id' or (e -> 'old_data') ? 'national_id'))
$$;

-- ------------------------------------------------------------------ ali_01 all three filters in one answer
create or replace function tests.test_ali_01_three_filters()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ali_new('ali01@x.test'); v jsonb; v_cu text; v_e1 text; v_e2 text;
begin
  v_cu := r ->> 'cu'; v_e1 := r ->> 'e1'; v_e2 := r ->> 'e2';
  -- the owner: every right at every branch
  v := tests.ali_items(r, 'user');
  return next ok(tests.ali_cust_nid(v, v_cu) and v::text ~ 'NID-ALI-501', 'ali_01: the owner sees the national ID in the customers row images');
  return next ok(jsonb_array_length(tests.ali_of(v, 'supplier_bank')) >= 1 and v::text ~ '7770001112', '... the supplier_bank rows (the account number)');
  return next ok(tests.ali_has_emp(v, v_e1) and tests.ali_has_emp(v, v_e2) and v::text ~ 'IDALI0001' and v::text ~ 'IDALI0002',
                 '... and the employee_identity rows of both branches');

  -- the all-branch auditor without any of the three rights: one answer, all three filters
  v := tests.ali_items(r, 'ext');
  return next ok(exists (select 1 from jsonb_array_elements(tests.ali_of(v, 'customers')) e where e ->> 'record_id' = v_cu
                                                                                             and e -> 'new_data' ->> 'name' = 'عميل الدمج'),
                 'ali_01: an auditor without the rights still gets the customers rows');
  return next ok(not tests.ali_cust_nid(v, v_cu) and v::text !~ 'NID-ALI-501', '... without the national ID (M5), anywhere in the answer');
  return next is(jsonb_array_length(tests.ali_of(v, 'supplier_bank')), 0, '... no supplier_bank row (M6)');
  return next ok(v::text !~ '7770001112', '... and no account number anywhere');
  return next ok(exists (select 1 from jsonb_array_elements(tests.ali_of(v, 'suppliers')) e where e ->> 'record_id' = r ->> 'su'),
                 '... though the supplier''s own rows are listed');
  return next is(jsonb_array_length(tests.ali_of(v, 'employee_identity')), 0, '... no employee_identity row (M4)');
  return next ok(v::text !~ 'IDALI000', '... and no document number anywhere');

  -- the auditor of B1 only with every right (hr.employees.manage by override)
  v := tests.ali_items(r, 'accm');
  return next ok(tests.ali_cust_nid(v, v_cu) and v::text ~ 'NID-ALI-501', 'ali_01: an auditor of B1 with sales.customers.manage sees the national ID');
  return next ok(jsonb_array_length(tests.ali_of(v, 'supplier_bank')) >= 1 and v::text ~ '7770001112', '... the supplier_bank rows');
  return next ok(tests.ali_has_emp(v, v_e1) and v::text ~ 'IDALI0001', '... the identity rows of the employee of B1');
  return next ok(not tests.ali_has_emp(v, v_e2) and v::text !~ 'IDALI0002', '... never those of the employee of B2');
end $$;

-- ------------------------------------------------------------------ ali_02 the filters are independent
create or replace function tests.test_ali_02_independent()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ali_new('ali02@x.test'); c uuid := (r ->> 'company')::uuid; v jsonb; v_cu text := r ->> 'cu';
begin
  -- a bank right back alone (purchases.payment.post)
  delete from public.company_role_overrides where company_id = c and role_code = 'external_accountant' and permission = 'purchases.payment.post';
  v := tests.ali_items(r, 'ext');
  return next ok(jsonb_array_length(tests.ali_of(v, 'supplier_bank')) >= 1, 'ali_02: purchases.payment.post alone shows the supplier_bank rows');
  return next ok(not tests.ali_cust_nid(v, v_cu) and v::text !~ 'NID-ALI-501', '... still not the national ID');
  return next is(jsonb_array_length(tests.ali_of(v, 'employee_identity')), 0, '... still no employee_identity row');
  -- purchases.suppliers.manage alone
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'external_accountant', 'purchases.payment.post', false);
  delete from public.company_role_overrides where company_id = c and role_code = 'external_accountant' and permission = 'purchases.suppliers.manage';
  v := tests.ali_items(r, 'ext');
  return next ok(jsonb_array_length(tests.ali_of(v, 'supplier_bank')) >= 1, 'ali_02: purchases.suppliers.manage alone shows them too');
  -- sales.customers.manage back alone
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'external_accountant', 'purchases.suppliers.manage', false);
  delete from public.company_role_overrides where company_id = c and role_code = 'external_accountant' and permission = 'sales.customers.manage';
  v := tests.ali_items(r, 'ext');
  return next ok(tests.ali_cust_nid(v, v_cu) and v::text ~ 'NID-ALI-501', 'ali_02: sales.customers.manage alone shows the national ID');
  return next is(jsonb_array_length(tests.ali_of(v, 'supplier_bank')), 0, '... and no supplier_bank row');
  return next is(jsonb_array_length(tests.ali_of(v, 'employee_identity')), 0, '... and no employee_identity row');
end $$;
