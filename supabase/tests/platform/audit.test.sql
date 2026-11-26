-- Task 5: audit log. Tests run as postgres with JWT claims set by tests.set_claims.
-- private.authorize(...) is called first where the row must carry member_id: it is what sets
-- the transaction-local mizan.member_id that the trigger reads (as the real RPCs do).

create or replace function tests.test_audit_01_branch_update_row()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au1@x.test'); v_c uuid; v_b uuid; v_m uuid; r audit.log;
begin
  v_c := tests.create_company_fixture(v_o); v_b := tests.branch_id(v_c, 'B1');
  perform tests.set_claims(v_o);
  v_m := private.authorize(v_c, 'audit.view', null, false);
  update public.branches set name_ar = 'اسم جديد' where id = v_b;
  select * into r from audit.log where record_id = v_b and action = 'update';
  return next is((select count(*)::int from audit.log where record_id = v_b and action = 'update'), 1, 'one update row');
  return next is(r.old_data ->> 'name_ar', 'فرع 1', 'old name_ar');
  return next is(r.new_data ->> 'name_ar', 'اسم جديد', 'new name_ar');
  return next is(r.user_id, v_o, 'user_id captured');
  return next is(r.member_id, v_m, 'member_id captured');
  return next is(r.company_id, v_c, 'company_id captured');
  return next is(r.table_name, 'branches', 'table_name');
end $$;

create or replace function tests.test_audit_02_sensitive_keys_stripped()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au2@x.test'); v_c uuid; v_m uuid; r audit.log;
begin
  v_c := tests.create_company_fixture(v_o);
  select id into v_m from public.company_members where company_id = v_c;
  update public.company_members set pin_hash = 'secret', pin_failed_count = 2, pin_locked_until = now()
   where id = v_m;
  update public.company_members set pin_hash = 'secret2', all_branches = false where id = v_m;
  select * into r from audit.log where record_id = v_m and action = 'update' order by id desc limit 1;
  return next ok(r.id is not null, 'update row exists');
  return next is((r.old_data ? 'pin_hash') or (r.new_data ? 'pin_hash')
                 or (r.old_data ? 'pin_failed_count') or (r.new_data ? 'pin_failed_count')
                 or (r.old_data ? 'pin_locked_until') or (r.new_data ? 'pin_locked_until'), false,
                 'no pin secrets in old/new data');
  return next is((r.old_data ->> 'all_branches')::boolean, true, 'other columns preserved');
  return next is(private.audit_strip('{"invite_token_hash":"x","a":1}'::jsonb), '{"a":1}'::jsonb,
                 'any *_hash key stripped');
end $$;

create or replace function tests.test_audit_03_noop_update_no_row()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au3@x.test'); v_c uuid; v_b uuid; v_m uuid;
begin
  v_c := tests.create_company_fixture(v_o); v_b := tests.branch_id(v_c, 'B1');
  update public.branches set name_ar = name_ar where id = v_b;
  return next is((select count(*)::int from audit.log where record_id = v_b and action = 'update'), 0,
                 'no-op update writes nothing');
  select id into v_m from public.company_members where company_id = v_c;
  update public.company_members set pin_failed_count = 5 where id = v_m;
  return next is((select count(*)::int from audit.log where record_id = v_m and action = 'update'), 0,
                 'update touching only stripped columns writes nothing');
end $$;

create or replace function tests.test_audit_04_delete_row()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au4@x.test'); v_c uuid; v_b uuid; r audit.log;
begin
  v_c := tests.create_company_fixture(v_o, 1);
  v_b := gen_random_uuid();
  insert into public.branches (id, company_id, code, name_ar) values (v_b, v_c, 'ZZ', 'مؤقت');
  delete from public.branches where id = v_b;
  select * into r from audit.log where record_id = v_b and action = 'delete';
  return next is(r.old_data ->> 'code', 'ZZ', 'delete keeps old_data');
  return next is(r.new_data, null, 'delete has null new_data');
  return next is((select count(*)::int from audit.log where record_id = v_b and action = 'insert'), 1,
                 'insert row also written');
end $$;

create or replace function tests.test_audit_05_member_branches_no_record_id()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au5o@x.test'); v_u uuid := tests.create_user('au5u@x.test'); v_c uuid; r audit.log;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.add_member(v_c, v_u, 'cashier', array['B1']);
  select * into r from audit.log where table_name = 'member_branches' and company_id = v_c;
  return next ok(r.id is not null, 'member_branches insert audited');
  return next is(r.record_id, null, 'record_id null (no id column)');
  return next is(r.company_id, v_c, 'company_id set');
  return next is(r.action, 'insert', 'action insert');
end $$;

create or replace function tests.test_audit_06_company_row_uses_own_id()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('au6@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o, 1);
  return next is((select company_id from audit.log where table_name = 'companies' and record_id = v_c
                   and action = 'insert'), v_c, 'companies rows carry company_id = id');
end $$;

create or replace function tests.test_audit_07_audit_event()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au7@x.test'); v_c uuid; v_m uuid; v_rec uuid := gen_random_uuid(); r audit.log;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_claims(v_o);
  v_m := private.authorize(v_c, 'audit.view', null, false);
  perform set_config('mizan.approver_id', v_m::text, true);
  perform private.audit_event(v_c, 'post', 'sales_invoices', v_rec, 'INV-1', '{"total":10}'::jsonb);
  select * into r from audit.log where record_id = v_rec;
  return next is(r.action, 'post', 'action');
  return next is(r.document_number, 'INV-1', 'document_number');
  return next is(r.new_data, '{"total":10}'::jsonb, 'data stored');
  return next is(r.user_id, v_o, 'user_id');
  return next is(r.member_id, v_m, 'member_id');
  return next is(r.approved_by, v_m, 'approved_by from mizan.approver_id');
end $$;

create or replace function tests.test_audit_08_append_only_for_api_roles()
returns setof text language plpgsql as $$
begin
  perform tests.as_user(tests.create_user('au8@x.test'));
  return next throws_ok($q$update audit.log set action = 'x'$q$, '42501', null, 'authenticated cannot update');
  return next throws_ok($q$delete from audit.log$q$, '42501', null, 'authenticated cannot delete');
  return next throws_ok($q$insert into audit.log (action) values ('x')$q$, '42501', null, 'authenticated cannot insert');
  return next throws_ok($q$select * from audit.log$q$, '42501', null, 'authenticated cannot select');
  perform tests.as_anon();
  return next throws_ok($q$update audit.log set action = 'x'$q$, '42501', null, 'anon cannot update');
  return next throws_ok($q$delete from audit.log$q$, '42501', null, 'anon cannot delete');
  return next throws_ok($q$insert into audit.log (action) values ('x')$q$, '42501', null, 'anon cannot insert');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_audit_09_list_permissions_and_isolation()
returns setof text language plpgsql as $$
declare
  v_oa uuid := tests.create_user('au9a@x.test'); v_ob uuid := tests.create_user('au9b@x.test');
  v_cash uuid := tests.create_user('au9c@x.test'); v_ca uuid; v_cb uuid; v_res jsonb;
begin
  v_ca := tests.create_company_fixture(v_oa); v_cb := tests.create_company_fixture(v_ob);
  perform tests.add_member(v_ca, v_cash, 'cashier', array['B1']);
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.audit_log_list(%L, '{}')$q$, v_ca),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier cannot list');
  perform tests.set_claims(v_oa);
  return next throws_ok(format($q$select public.audit_log_list(%L, '{}')$q$, v_cb),
    'P0001', 'NOT_A_MEMBER', 'owner of A cannot read B');
  v_res := public.audit_log_list(v_ca, '{"limit":200}');
  return next ok(jsonb_array_length(v_res -> 'items') > 0, 'owner lists own rows');
  return next is((select count(*)::int from jsonb_array_elements(v_res -> 'items') i
                   where (i ->> 'company_id')::uuid <> v_ca), 0, 'only company A rows');
  v_res := public.audit_log_list(v_ca, '{"table_name":"branches","action":"insert"}');
  return next is(jsonb_array_length(v_res -> 'items'), 2, 'filters table_name + action');
  return next ok(has_function_privilege('authenticated', 'public.audit_log_list(uuid,jsonb)', 'execute'), 'authenticated can execute');
  return next ok(not has_function_privilege('anon', 'public.audit_log_list(uuid,jsonb)', 'execute'), 'anon cannot execute');
end $$;

create or replace function tests.test_audit_10_keyset_paging()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('au10@x.test'); v_c uuid; v_p1 jsonb; v_p2 jsonb; v_p3 jsonb; i int;
  v_all bigint[];
begin
  v_c := tests.create_company_fixture(v_o);
  for i in 1..7 loop
    insert into audit.log (company_id, occurred_at, action, table_name)
    values (v_c, now() + (i % 3) * interval '1 minute', 'post', 'paging');
  end loop;
  perform tests.set_claims(v_o);
  v_p1 := public.audit_log_list(v_c, '{"table_name":"paging","limit":3}');
  v_p2 := public.audit_log_list(v_c, jsonb_build_object('table_name', 'paging', 'limit', 3, 'cursor', v_p1 -> 'next_cursor'));
  v_p3 := public.audit_log_list(v_c, jsonb_build_object('table_name', 'paging', 'limit', 3, 'cursor', v_p2 -> 'next_cursor'));
  return next is(jsonb_array_length(v_p1 -> 'items'), 3, 'page 1 has 3');
  return next is(jsonb_array_length(v_p2 -> 'items'), 3, 'page 2 has 3');
  return next is(jsonb_array_length(v_p3 -> 'items'), 1, 'page 3 has 1');
  return next is(v_p3 ->> 'next_cursor', null, 'no cursor after last page');
  select array_agg((x ->> 'id')::bigint order by ord) into v_all
    from (select x, row_number() over () ord from (
      select jsonb_array_elements(v_p1 -> 'items') x union all
      select jsonb_array_elements(v_p2 -> 'items') union all
      select jsonb_array_elements(v_p3 -> 'items')) u) z;
  return next is(cardinality(v_all), 7, 'seven items overall');
  return next is((select count(distinct e) from unnest(v_all) e)::int, 7, 'pages are disjoint');
  return next is((select string_agg(x ->> 'id', ',' order by (x ->> 'occurred_at')::timestamptz desc, (x ->> 'id')::bigint desc)
                    from (select jsonb_array_elements(v_p1 -> 'items') x union all
                          select jsonb_array_elements(v_p2 -> 'items') union all
                          select jsonb_array_elements(v_p3 -> 'items')) u),
                 (select string_agg(e::text, ',') from unnest(v_all) e), 'concatenated pages are in (occurred_at, id) desc order');
end $$;

create or replace function tests.test_audit_11_limit_validation()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('au11@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.audit_log_list(%L, '{"limit":500}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'limit 500 rejected');
  return next throws_ok(format($q$select public.audit_log_list(%L, '{"limit":0}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'limit 0 rejected');
  return next throws_ok(format($q$select public.audit_log_list(%L, '{"limit":"abc"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'non-numeric limit rejected');
  return next throws_ok(format($q$select public.audit_log_list(%L, '{"record_id":"nope"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'bad uuid rejected');
  return next throws_ok(format($q$select public.audit_log_list(%L, '{"cursor":{"id":1}}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'incomplete cursor rejected');
  return next lives_ok(format($q$select public.audit_log_list(%L, null)$q$, v_c), 'null filters ok');
end $$;
