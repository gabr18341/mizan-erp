-- Task 7: document numbering and company onboarding. Tests run as postgres; identity via tests.set_claims.

create or replace function tests.test_onboarding_01_next_number_100_gapless()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('on1@x.test'); v_c uuid; v_b uuid; i int;
  v_bad int := 0; v_dist int;
begin
  v_c := tests.create_company_fixture(v_o); v_b := tests.branch_id(v_c, 'B1');
  create temp table _nn (seq int, num text) on commit drop;
  for i in 1..100 loop
    insert into _nn values (i, private.next_number(v_c, v_b, 'sales_invoice'));
  end loop;
  select count(*) into v_bad from _nn where num <> 'INV-B1-' || lpad(seq::text, 6, '0');
  select count(distinct num) into v_dist from _nn;
  return next is(v_bad, 0, 'numbers are INV-B1-000001..000100 in order, no gaps');
  return next is(v_dist, 100, 'no duplicates');
  return next is((select next_value from public.document_sequences
                   where company_id = v_c and branch_id = v_b and doc_type = 'sales_invoice'), 101::bigint, 'counter at 101');
  return next is((select prefix from public.document_sequences
                   where company_id = v_c and branch_id = v_b and doc_type = 'sales_invoice'), 'INV', 'known prefix');
  return next is(private.next_number(v_c, v_b, 'stock_take'), 'STOCK_TAKE-B1-000001', 'unknown type prefix = upper(doc_type)');
end $$;

create or replace function tests.test_onboarding_02_next_number_branches_independent()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('on2@x.test'); v_c uuid; v_b1 uuid; v_b2 uuid;
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1'); v_b2 := tests.branch_id(v_c, 'B2');
  perform private.next_number(v_c, v_b1, 'receipt');
  perform private.next_number(v_c, v_b1, 'receipt');
  return next is(private.next_number(v_c, v_b2, 'receipt'), 'RCV-B2-000001', 'second branch starts at 1');
  return next is(private.next_number(v_c, v_b1, 'receipt'), 'RCV-B1-000003', 'first branch continues');
end $$;

create or replace function tests.test_onboarding_03_next_number_unknown_branch()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('on3@x.test'); v_o2 uuid := tests.create_user('on3b@x.test');
  v_c uuid; v_c2 uuid; v_other_branch uuid;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o2);
  v_other_branch := tests.branch_id(v_c2, 'B1');
  return next throws_ok($q$select private.next_number(gen_random_uuid(), gen_random_uuid(), 'receipt')$q$,
    'P0001', 'NOT_FOUND', 'unknown branch => NOT_FOUND');
  return next throws_ok(format($q$select private.next_number(%L, %L, 'receipt')$q$, v_c, v_other_branch),
    'P0001', 'NOT_FOUND', 'branch of another company => NOT_FOUND');
end $$;

create or replace function tests.test_onboarding_04_creates_everything()
returns setof text language plpgsql as $$
declare
  v_u uuid := tests.create_user('on4@x.test'); v_req uuid := gen_random_uuid(); r jsonb; v_c uuid; v_b uuid;
  co public.companies;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', v_req, 'name', '  شركة النيل  ',
         'activity_type', 'supermarket', 'branch_name', 'الفرع الرئيسي', 'usd_rate', 2500.5, 'tax_enabled', true));
  v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
  select * into co from public.companies where id = v_c;
  return next is((select count(*)::int from public.companies where created_by = v_u), 1, '1 company');
  return next is(co.name, 'شركة النيل', 'name trimmed');
  return next is(co.status, 'trial', 'trial');
  return next is(co.max_branches, 3, 'max_branches 3');
  return next is(co.activity_type, 'supermarket', 'activity_type');
  return next ok(co.trial_ends_at between now() + interval '13 days 23 hours' and now() + interval '14 days 1 hour', 'trial 14 days');
  return next is(co.settings, jsonb_build_object('tax_enabled', true, 'onboarding_usd_rate', 2500.5, 'allow_negative_stock', false),
                 'settings (N5, O37: negative stock not allowed by default)');
  return next is((select count(*)::int from public.branches where company_id = v_c), 1, '1 branch');
  return next is((select code from public.branches where id = v_b), 'MAIN', 'branch code MAIN');
  return next is((select name_ar from public.branches where id = v_b), 'الفرع الرئيسي', 'branch name');
  return next is((select count(*)::int from public.warehouses where company_id = v_c), 2, '2 warehouses');
  return next is((select count(*)::int from public.warehouses where company_id = v_c and kind = 'transit' and branch_id is null and code = 'TRANSIT'), 1, 'one transit');
  return next is((select count(*)::int from public.warehouses where company_id = v_c and kind = 'normal' and branch_id = v_b and code = 'MAIN' and is_default_sales), 1, 'main default warehouse');
  return next is((select count(*)::int from public.company_members where company_id = v_c and user_id = v_u and role = 'owner' and all_branches and status = 'active'), 1, 'one active owner');
  return next is((select last_company_id from public.profiles where user_id = v_u), v_c, 'profile.last_company_id');
  -- defaults: no usd_rate, no tax flag
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'ب', 'branch_name', 'ف'));
  return next is((select settings from public.companies where id = (r ->> 'company_id')::uuid),
                 jsonb_build_object('tax_enabled', false, 'allow_negative_stock', false), 'defaults: tax false, no usd rate, negative stock not allowed (O37)');
  return next is((select activity_type from public.companies where id = (r ->> 'company_id')::uuid), 'other', 'default activity other');
end $$;

create or replace function tests.test_onboarding_05_idempotent_request()
returns setof text language plpgsql as $$
declare
  v_u uuid := tests.create_user('on5@x.test'); v_req uuid := gen_random_uuid(); r1 jsonb; r2 jsonb; r3 jsonb;
  p jsonb;
begin
  perform tests.set_claims(v_u);
  p := jsonb_build_object('request_id', v_req, 'name', 'شركة', 'branch_name', 'فرع');
  r1 := public.onboarding_create_company(p);
  r2 := public.onboarding_create_company(p);
  return next is(r2, r1 || '{"replayed": true}', 'same request_id => same company_id and branch_id');
  return next is((select count(*)::int from public.company_members where user_id = v_u), 1, 'still one company');
  r3 := public.onboarding_create_company(p || jsonb_build_object('request_id', gen_random_uuid()));
  return next isnt(r3 ->> 'company_id', r1 ->> 'company_id', 'different request_id => second company');
  return next is((select count(*)::int from public.company_members where user_id = v_u), 2, 'two companies now');
  return next is((select last_company_id from public.profiles where user_id = v_u), (r3 ->> 'company_id')::uuid, 'last_company_id follows latest');
end $$;

create or replace function tests.test_onboarding_06_no_session()
returns setof text language plpgsql as $$
begin
  perform tests.set_claims(null);
  return next throws_ok($q$select public.onboarding_create_company('{"request_id":"00000000-0000-0000-0000-000000000001","name":"x","branch_name":"y"}'::jsonb)$q$,
    'P0001', 'NOT_AUTHENTICATED', 'no session => NOT_AUTHENTICATED');
end $$;

create or replace function tests.test_onboarding_07_validation()
returns setof text language plpgsql as $$
declare
  v_u uuid := tests.create_user('on7@x.test');
  v_ok jsonb := jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة', 'branch_name', 'فرع');
  v_detail text;
begin
  perform tests.set_claims(v_u);
  begin
    perform public.onboarding_create_company(v_ok || '{"name":"   "}');
    return next fail('expected VALIDATION_FAILED');
    v_detail := '{}';
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'blank name => VALIDATION_FAILED');
  end;
  return next ok((v_detail::jsonb -> 'errors') @> '[{"field":"name"}]'::jsonb, 'detail names field name');

  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"usd_rate":0}'),
    'P0001', 'VALIDATION_FAILED', 'usd_rate 0');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"usd_rate":-3}'),
    'P0001', 'VALIDATION_FAILED', 'usd_rate negative');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"usd_rate":"abc"}'),
    'P0001', 'VALIDATION_FAILED', 'usd_rate not a number');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"branch_name":""}'),
    'P0001', 'VALIDATION_FAILED', 'blank branch_name');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || jsonb_build_object('name', repeat('ا', 121))),
    'P0001', 'VALIDATION_FAILED', 'name too long');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"activity_type":"bank"}'),
    'P0001', 'VALIDATION_FAILED', 'bad activity_type');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"tax_enabled":"yes"}'),
    'P0001', 'VALIDATION_FAILED', 'tax_enabled not boolean');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok - 'request_id'),
    'P0001', 'VALIDATION_FAILED', 'request_id required');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"request_id":null}'),
    'P0001', 'VALIDATION_FAILED', 'request_id null');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"request_id":"nope"}'),
    'P0001', 'VALIDATION_FAILED', 'request_id must be uuid');
  return next throws_ok($q$select public.onboarding_create_company('[1]'::jsonb)$q$, 'P0001', 'VALIDATION_FAILED', 'array payload');
  return next throws_ok($q$select public.onboarding_create_company('null'::jsonb)$q$, 'P0001', 'VALIDATION_FAILED', 'JSON null payload');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"name":123}'),
    'P0001', 'VALIDATION_FAILED', 'name as number');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"usd_rate":"2500"}'),
    'P0001', 'VALIDATION_FAILED', 'usd_rate as string');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"usd_rate":1.123456789}'),
    'P0001', 'VALIDATION_FAILED', 'usd_rate more than 8 decimals');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || '{"usd_rate":1000000000000}'),
    'P0001', 'VALIDATION_FAILED', 'usd_rate >= 1e12');
  return next throws_ok(format($q$select public.onboarding_create_company(%L::jsonb)$q$, v_ok || jsonb_build_object('name', E'\t \u00a0\n')),
    'P0001', 'VALIDATION_FAILED', 'tab/NBSP/newline-only name is blank');
  return next is((select count(*)::int from public.company_members where user_id = v_u), 0, 'nothing created on failure');
end $$;

create or replace function tests.test_onboarding_08_audit_and_rls()
returns setof text language plpgsql as $$
declare
  v_u uuid := tests.create_user('on8@x.test'); v_other uuid := tests.create_user('on8b@x.test');
  v_oc uuid; r jsonb; v_c uuid; v_b uuid; v_m uuid; v_audit audit.log;
begin
  v_oc := tests.create_company_fixture(v_other);
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة', 'branch_name', 'فرع'));
  v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
  select id into v_m from public.company_members where company_id = v_c;
  select * into v_audit from audit.log where table_name = 'companies' and record_id = v_c and action = 'insert';
  return next is(v_audit.member_id, v_m, 'company insert audit row carries member_id');
  return next is(v_audit.user_id, v_u, 'and user_id');
  return next is((select count(*)::int from audit.log where company_id = v_c and member_id is null), 0, 'every audit row of the company has member_id');

  -- document_sequences RLS
  perform private.next_number(v_c, v_b, 'sales_invoice');
  perform private.next_number(v_oc, tests.branch_id(v_oc, 'B1'), 'sales_invoice');
  perform tests.as_user(v_u);
  return next is((select count(*)::int from public.document_sequences where company_id = v_c), 1, 'member sees own sequence');
  return next is((select count(*)::int from public.document_sequences where company_id = v_oc), 0, 'other company sequence invisible');
  perform tests.as_postgres();
  return next throws_ok($q$select private.next_number(gen_random_uuid(), gen_random_uuid(), 'x')$q$ , 'P0001', 'NOT_FOUND', 'postgres: unknown branch => NOT_FOUND');
  perform tests.as_user(v_u);
  return next throws_ok($q$update public.document_sequences set next_value = 1$q$, '42501', null, 'no write grant');
  return next throws_ok(format($q$select private.next_number(%L, %L, 'x')$q$, v_c, v_b), '42501', null, 'authenticated cannot call next_number');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_onboarding_09_overflow_trim_scope_rate()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('on9@x.test'); v_a uuid := tests.create_user('on9a@x.test'); v_b uuid := tests.create_user('on9b@x.test');
  v_c uuid; v_br uuid; v_req uuid := gen_random_uuid(); ra jsonb; rb jsonb; r jsonb;
begin
  v_c := tests.create_company_fixture(v_o); v_br := tests.branch_id(v_c, 'B1');
  perform private.next_number(v_c, v_br, 'receipt');
  update public.document_sequences set next_value = 999999
   where company_id = v_c and branch_id = v_br and doc_type = 'receipt';
  return next is(private.next_number(v_c, v_br, 'receipt'), 'RCV-B1-999999', '999999');
  return next is(private.next_number(v_c, v_br, 'receipt'), 'RCV-B1-1000000', '1000000 not truncated');

  perform tests.set_claims(v_a);
  ra := public.onboarding_create_company(jsonb_build_object('request_id', v_req, 'name', 'أ', 'branch_name', 'ف'));
  perform tests.set_claims(v_b);
  rb := public.onboarding_create_company(jsonb_build_object('request_id', v_req, 'name', 'ب', 'branch_name', 'ف'));
  return next isnt(ra ->> 'company_id', rb ->> 'company_id', 'same request_id, different users => different companies');
  return next is((select count(*)::int from private.onboarding_requests where request_id = v_req), 2, 'two ledger rows');

  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(),
         'name', E'\t شركة \u00a0\n', 'branch_name', E'\u00a0فرع\t'));
  return next is((select name from public.companies where id = (r ->> 'company_id')::uuid), 'شركة', 'name trimmed of tab/NBSP/newline');
  return next is((select name_ar from public.branches where id = (r ->> 'branch_id')::uuid), 'فرع', 'branch name trimmed of NBSP/tab');
  return next ok(jsonb_typeof(public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(),
         'name', 'x', 'branch_name', 'y', 'usd_rate', 2500.12345678)) -> 'company_id') = 'string', 'usd_rate with 8 decimals accepted');

  return next is((select count(*)::int from private.rate_limit_rules
                   where scope = 'rpc:onboarding_create_company' and key_type = 'user' and max_hits = 5 and window_seconds = 3600),
                 1, 'onboarding rate rule exists');
end $$;
