-- Task 9: POS terminal RPCs and platform-admin RPCs.
-- Tests run as postgres; identity via tests.set_claims. Only tests.test_* functions are defined here.

create or replace function tests.test_terminals_01_register_approve_revoke()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('t01o@x.test'); v_cash uuid := tests.create_user('t01c@x.test');
  v_bm1 uuid := tests.create_user('t01m1@x.test'); v_bm2 uuid := tests.create_user('t01m2@x.test');
  v_c uuid; v_b1 uuid; v_b2 uuid; r jsonb; r2 jsonb; v_t1 uuid; v_t2 uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  v_b1 := tests.branch_id(v_c, 'B1'); v_b2 := tests.branch_id(v_c, 'B2');
  perform tests.add_member(v_c, v_cash, 'cashier', array['B1']);
  perform tests.add_member(v_c, v_bm1, 'branch_manager', array['B1']);
  perform tests.add_member(v_c, v_bm2, 'branch_manager', array['B2']);

  perform tests.set_claims(v_cash);
  r := public.terminal_register(v_c, v_b1, 'fp-one', 'Till 1');
  v_t1 := (r ->> 'id')::uuid;
  return next is(r ->> 'status', 'pending', 'cashier registers a pending terminal');
  return next is(r ->> 'code', 'B11', 'code = branch code + 1');
  r2 := public.terminal_register(v_c, v_b1, 'fp-two', null);
  v_t2 := (r2 ->> 'id')::uuid;
  return next is(r2 ->> 'code', 'B12', 'second terminal of the branch => B12');
  return next is((select name from public.pos_terminals where id = v_t2), 'B12', 'missing name defaults to the code');
  return next is((select status || coalesce(approved_by::text, '-') from public.pos_terminals where id = v_t1), 'pending-', 'stored pending, not approved');

  perform tests.set_claims(v_bm1);
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'fp-b2', 'x')$q$, v_c, v_b2),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'register in a branch outside the member scope');
end $$;

create or replace function tests.test_terminals_02_register_validation_and_rights()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('t02o@x.test'); v_o2 uuid := tests.create_user('t02o2@x.test');
  v_sk uuid := tests.create_user('t02s@x.test');
  v_c uuid; v_c2 uuid; v_b1 uuid; v_detail text; v_state text := 'none';
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o2);
  v_b1 := tests.branch_id(v_c, 'B1');
  perform tests.add_member(v_c, v_sk, 'storekeeper', null);

  perform tests.set_claims(v_o);
  perform public.terminal_register(v_c, v_b1, 'dup-fp', 'a');
  begin
    perform public.terminal_register(v_c, v_b1, 'dup-fp', 'b');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'DUPLICATE|{"field": "fingerprint"}', 'same fingerprint in the company => DUPLICATE fingerprint');
  -- same fingerprint is fine in another company
  perform tests.set_claims(v_o2);
  return next lives_ok(format($q$select public.terminal_register(%L, %L, 'dup-fp', 'a')$q$, v_c2, tests.branch_id(v_c2, 'B1')),
    'same fingerprint allowed in another company');

  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.terminal_register(%L, %L, '   ', 'n')$q$, v_c, v_b1),
    'P0001', 'VALIDATION_FAILED', 'blank fingerprint');
  return next throws_ok(format($q$select public.terminal_register(%L, %L, %L, 'n')$q$, v_c, v_b1, repeat('x', 201)),
    'P0001', 'VALIDATION_FAILED', 'fingerprint over 200 chars');
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'fp-long', %L)$q$, v_c, v_b1, repeat('n', 81)),
    'P0001', 'VALIDATION_FAILED', 'name over 80 chars');
  return next is((select count(*)::int from public.pos_terminals where company_id = v_c), 1, 'rejected registrations create nothing');

  return next lives_ok(format($q$select public.terminal_register(%L, %L, %L, 'n')$q$, v_c, v_b1, repeat('x', 200)),
    '200-char fingerprint accepted');
  perform tests.as_postgres();
  update public.branches set is_active = false where id = tests.branch_id(v_c, 'B2');
  perform tests.set_claims(v_o);
  v_state := 'none';
  begin
    perform public.terminal_register(v_c, tests.branch_id(v_c, 'B2'), 'fp-inact', 'n');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'VALIDATION_FAILED|{"errors": [{"code": "inactive", "field": "branch_id"}]}', 'inactive branch rejected');

  -- another company's id => NOT_A_MEMBER (all three RPCs)
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'zz', 'n')$q$, v_c2, v_b1),
    'P0001', 'NOT_A_MEMBER', 'terminal_register with another company id');
  return next throws_ok(format($q$select public.terminal_approve(%L, gen_random_uuid())$q$, v_c2),
    'P0001', 'NOT_A_MEMBER', 'terminal_approve with another company id');
  return next throws_ok(format($q$select public.terminal_revoke(%L, gen_random_uuid())$q$, v_c2),
    'P0001', 'NOT_A_MEMBER', 'terminal_revoke with another company id');
  -- a branch of another company
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'zz2', 'n')$q$, v_c, tests.branch_id(v_c2, 'B1')),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'branch of another company');

  perform tests.set_claims(v_sk);
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'zz3', 'n')$q$, v_c, v_b1),
    'P0001', 'INSUFFICIENT_PERMISSION', 'storekeeper lacks pos.use');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'zz4', 'n')$q$, v_c, v_b1),
    'P0001', 'NOT_AUTHENTICATED', 'no session');
end $$;

create or replace function tests.test_terminals_03_approve_scope_and_states()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('t03o@x.test'); v_cash uuid := tests.create_user('t03c@x.test');
  v_bm1 uuid := tests.create_user('t03m1@x.test'); v_bm2 uuid := tests.create_user('t03m2@x.test');
  v_c uuid; v_c2 uuid; v_t uuid; v_t2 uuid; r jsonb;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(tests.create_user('t03x@x.test'));
  perform tests.add_member(v_c, v_cash, 'cashier', array['B1']);
  perform tests.add_member(v_c, v_bm1, 'branch_manager', array['B1']);
  perform tests.add_member(v_c, v_bm2, 'branch_manager', array['B2']);

  perform tests.set_claims(v_cash);
  v_t := (public.terminal_register(v_c, tests.branch_id(v_c, 'B1'), 'fp-a', 'A') ->> 'id')::uuid;
  v_t2 := (public.terminal_register(v_c, tests.branch_id(v_c, 'B1'), 'fp-b', 'B') ->> 'id')::uuid;

  return next throws_ok(format($q$select public.terminal_approve(%L, %L)$q$, v_c, v_t),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier cannot approve');

  perform tests.set_claims(v_bm2);
  return next throws_ok(format($q$select public.terminal_approve(%L, %L)$q$, v_c, v_t),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'branch manager of another branch => BRANCH_OUT_OF_SCOPE');
  return next throws_ok(format($q$select public.terminal_revoke(%L, %L)$q$, v_c, v_t),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'revoke by another branch manager => BRANCH_OUT_OF_SCOPE');
  return next is((select status from public.pos_terminals where id = v_t), 'pending', 'still pending');

  perform tests.set_claims(v_bm1);
  r := public.terminal_approve(v_c, v_t);
  return next is(r ->> 'status', 'active', 'own-branch manager approves');
  return next is((select status || (approved_by = v_bm1)::text from public.pos_terminals where id = v_t), 'activetrue', 'approved_by recorded');

  perform tests.set_claims(v_o);
  r := public.terminal_approve(v_c, v_t2);
  return next is((r ->> 'id') || (r ->> 'status'), v_t2::text || 'active', 'owner approves anywhere');
  r := public.terminal_revoke(v_c, v_t2);
  return next is(r ->> 'status', 'revoked', 'owner revokes');
  return next is((select status from public.pos_terminals where id = v_t2), 'revoked', 'stored revoked');
  return next throws_ok(format($q$select public.terminal_approve(%L, %L)$q$, v_c, v_t2),
    'P0001', 'VALIDATION_FAILED', 'a revoked terminal cannot be re-approved');

  -- not in company
  return next throws_ok(format($q$select public.terminal_approve(%L, gen_random_uuid())$q$, v_c),
    'P0001', 'NOT_FOUND', 'unknown terminal => NOT_FOUND');
  perform tests.set_claims((select user_id from public.company_members where company_id = v_c2 and role = 'owner'));
  return next throws_ok(format($q$select public.terminal_approve(%L, %L)$q$, v_c2, v_t),
    'P0001', 'NOT_FOUND', 'terminal of another company => NOT_FOUND');
  return next throws_ok(format($q$select public.terminal_revoke(%L, %L)$q$, v_c2, v_t),
    'P0001', 'NOT_FOUND', 'revoke terminal of another company => NOT_FOUND');
  return next is((select status from public.pos_terminals where id = v_t), 'active', 'other company could not touch it');
end $$;

create or replace function tests.test_terminals_04_audit_readonly_and_code_collision()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('t04o@x.test'); v_c uuid; v_t uuid; v_b11 uuid; r jsonb; v_code text;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_claims(v_o);
  v_t := (public.terminal_register(v_c, tests.branch_id(v_c, 'B1'), 'fp-au', 'Audit') ->> 'id')::uuid;
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'pos_terminals'
                    and record_id = v_t and action = 'insert' and new_data ->> 'status' = 'pending'), 1,
                 'terminal_register audited');
  perform public.terminal_approve(v_c, v_t);
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'pos_terminals'
                    and record_id = v_t and action = 'update' and new_data ->> 'status' = 'active'), 1,
                 'terminal_approve audited');

  -- code collision: branch B1 terminal #11 = B111 ; branch B11 terminal #1 = B111 -> must skip to B112
  perform tests.as_postgres();
  update public.pos_terminals set code = 'B111' where id = v_t;
  v_b11 := gen_random_uuid();
  insert into public.branches (id, company_id, code, name_ar) values (v_b11, v_c, 'B11', 'فرع 11');
  perform tests.set_claims(v_o);
  r := public.terminal_register(v_c, v_b11, 'fp-col', 'Collide');
  return next is(r ->> 'code', 'B112', 'cross-branch code collision skips to the next free code');
  r := public.terminal_register(v_c, tests.branch_id(v_c, 'B1'), 'fp-next', 'Next');
  return next is(r ->> 'code', 'B113', 'B1 sequence continues after B111 and skips the taken B112');

  -- read-only company: writes rejected
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = v_c;
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'fp-ro', 'x')$q$, v_c, tests.branch_id(v_c, 'B1')),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'read-only company cannot register terminals');
  -- revoke still works on a read-only company; approve does not
  return next throws_ok(format($q$select public.terminal_approve(%L, %L)$q$, v_c, v_t),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'approve blocked on a read-only company');
  r := public.terminal_revoke(v_c, v_t);
  return next is(r ->> 'status', 'revoked', 'revoke allowed on a read-only company');
  perform tests.as_postgres();
  update public.companies set status = 'suspended' where id = v_c;
  update public.pos_terminals set status = 'active' where id = v_t;
  perform tests.set_claims(v_o);
  return next is(public.terminal_revoke(v_c, v_t) ->> 'status', 'revoked', 'revoke allowed on a suspended company');
  return next is((select count(*)::int from pg_proc p where p.proname in ('terminal_register', 'terminal_approve', 'terminal_revoke',
    'admin_company_list', 'admin_subscription_activate', 'admin_subscription_extend', 'admin_company_suspend')
    and p.pronamespace = 'public'::regnamespace and p.provolatile = 'v' and p.prosecdef), 7, 'all seven RPCs are volatile security definer');
end $$;

-- ------------------------------------------------------------------ platform admin
create or replace function tests.test_admin_01_guard()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('a01o@x.test'); v_adm uuid := tests.create_user('a01a@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  insert into public.platform_admins (user_id) values (v_adm);

  perform tests.set_claims(null);
  return next throws_ok($q$select public.admin_company_list('{}'::jsonb)$q$, 'P0001', 'NOT_AUTHENTICATED', 'list: no session');
  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 'p', 1, 'n')$q$, v_c), 'P0001', 'NOT_AUTHENTICATED', 'activate: no session');
  return next throws_ok(format($q$select public.admin_subscription_extend(%L, 1, 'n')$q$, v_c), 'P0001', 'NOT_AUTHENTICATED', 'extend: no session');
  return next throws_ok(format($q$select public.admin_company_suspend(%L, 'r')$q$, v_c), 'P0001', 'NOT_AUTHENTICATED', 'suspend: no session');
  perform tests.set_claims(v_o);   -- company owner, not a platform admin
  return next throws_ok($q$select public.admin_company_list('{}'::jsonb)$q$, 'P0001', 'INSUFFICIENT_PERMISSION', 'list: ordinary user');
  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 'p', 1, 'n')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'activate: ordinary user (even the owner)');
  return next throws_ok(format($q$select public.admin_subscription_extend(%L, 1, 'n')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'extend: ordinary user');
  return next throws_ok(format($q$select public.admin_company_suspend(%L, 'r')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'suspend: ordinary user');
  return next is((select status from public.companies where id = v_c), 'trial', 'company untouched');
  perform tests.set_admin_claims(v_adm);
  return next lives_ok($q$select public.admin_company_list('{}'::jsonb)$q$, 'platform admin may list');
end $$;

create or replace function tests.test_admin_02_list_filters_and_paging()
returns setof text language plpgsql as $$
declare
  v_adm uuid := tests.create_user('a02a@x.test'); v_o uuid := tests.create_user('a02o@x.test');
  v_c1 uuid; v_c2 uuid; v_c3 uuid; r jsonb; r2 jsonb; v_keys text;
begin
  insert into public.platform_admins (user_id) values (v_adm);
  v_c1 := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o); v_c3 := tests.create_company_fixture(v_o);
  update public.companies set name = 'Zq-Alpha_1' where id = v_c1;
  update public.companies set name = 'Zq-Beta%2', status = 'suspended' where id = v_c2;
  update public.companies set name = 'Zq-Gamma3' where id = v_c3;
  perform tests.set_admin_claims(v_adm);

  r := public.admin_company_list('{"q":"zq-"}'::jsonb);
  return next is(jsonb_array_length(r -> 'items'), 3, 'name search is case-insensitive');
  return next is(r -> 'items' -> 0 ->> 'name', 'Zq-Alpha_1', 'ordered by name');
  select string_agg(k, ',' order by k collate "C") into v_keys from jsonb_object_keys(r -> 'items' -> 0) k;
  return next is(v_keys, 'id,max_branches,max_terminals,max_users,name,plan_code,status,subscription_ends_at,trial_ends_at',
                 'only subscription fields are returned (no financial figures)');
  r := public.admin_company_list('{"q":"zq-","status":"suspended"}'::jsonb);
  return next is(jsonb_array_length(r -> 'items') || (r -> 'items' -> 0 ->> 'name'), '1Zq-Beta%2', 'status filter');
  return next is(jsonb_array_length(public.admin_company_list('{"q":"%2"}'::jsonb) -> 'items'), 1, 'LIKE wildcards are escaped (%)');
  return next is(jsonb_array_length(public.admin_company_list('{"q":"_1"}'::jsonb) -> 'items'), 1, 'LIKE wildcards are escaped (_)');
  return next is(jsonb_array_length(public.admin_company_list('{"q":"zq-%"}'::jsonb) -> 'items'), 0, 'literal percent matches nothing here');

  r := public.admin_company_list('{"q":"zq-","limit":2}'::jsonb);
  return next is(jsonb_array_length(r -> 'items'), 2, 'limit honoured');
  return next ok(r -> 'next' <> 'null'::jsonb, 'next cursor present');
  r2 := public.admin_company_list(jsonb_build_object('q', 'zq-', 'limit', 2,
          'after_name', r -> 'next' ->> 'after_name', 'after_id', r -> 'next' ->> 'after_id'));
  return next is(jsonb_array_length(r2 -> 'items') || (r2 -> 'items' -> 0 ->> 'name'), '1Zq-Gamma3', 'second page continues');
  return next is(r2 -> 'next', 'null'::jsonb, 'no cursor on the last page');

  return next is(jsonb_array_length(public.admin_company_list('{"limit":null,"q":"zq-"}'::jsonb) -> 'items'), 3, 'null limit => default');
  return next throws_ok($q$select public.admin_company_list('{"limit":101}'::jsonb)$q$, 'P0001', 'VALIDATION_FAILED', 'limit > 100');
  return next throws_ok($q$select public.admin_company_list('{"limit":0}'::jsonb)$q$, 'P0001', 'VALIDATION_FAILED', 'limit 0');
  return next throws_ok($q$select public.admin_company_list('{"status":"bogus"}'::jsonb)$q$, 'P0001', 'VALIDATION_FAILED', 'bad status');
  return next throws_ok($q$select public.admin_company_list('{"after_name":"x"}'::jsonb)$q$, 'P0001', 'VALIDATION_FAILED', 'half a cursor');
end $$;

create or replace function tests.test_admin_03_activate_extend_suspend()
returns setof text language plpgsql as $$
declare
  v_adm uuid := tests.create_user('a03a@x.test'); v_o uuid := tests.create_user('a03o@x.test');
  v_c uuid; r jsonb; v_end timestamptz; v_end2 timestamptz; v_ev uuid;
begin
  insert into public.platform_admins (user_id) values (v_adm);
  insert into public.plans (code, name, max_branches) values ('t9-pro', 'Pro', 7), ('t9-off', 'Off', 3);
  update public.plans set is_active = false where code = 't9-off';
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_admin_claims(v_adm);

  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 'nope', 3, 'n')$q$, v_c),
    'P0001', 'NOT_FOUND', 'unknown plan => NOT_FOUND');
  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 't9-off', 3, 'n')$q$, v_c),
    'P0001', 'NOT_FOUND', 'inactive plan => NOT_FOUND');
  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 't9-pro', 0, 'n')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'months 0');
  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 't9-pro', 37, 'n')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'months 37');
  return next throws_ok(format($q$select public.admin_subscription_activate(%L, 't9-pro', 3, %L)$q$, v_c, repeat('x', 501)),
    'P0001', 'VALIDATION_FAILED', 'payment note too long');
  return next throws_ok($q$select public.admin_subscription_activate(gen_random_uuid(), 't9-pro', 3, 'n')$q$,
    'P0001', 'NOT_FOUND', 'unknown company => NOT_FOUND');
  return next is((select count(*)::int from public.subscription_events where company_id = v_c), 0, 'failures wrote no events');

  return next lives_ok(format($q$select public.admin_subscription_activate(%L, 't9-pro', 36, 'edge')$q$, v_c), 'months 36 accepted');
  return next lives_ok(format($q$select public.admin_subscription_activate(%L, 't9-pro', 1, 'edge')$q$, v_c), 'months 1 accepted');
  r := public.admin_subscription_activate(v_c, 't9-pro', 3, 'تحويل بنكي 85,000');
  return next is((select updated_by from public.companies where id = v_c), v_adm, 'companies.updated_by = admin');
  return next is((r ->> 'status') || (r ->> 'plan_code'), 'activet9-pro', 'activated');
  select subscription_ends_at into v_end from public.companies where id = v_c;
  return next ok(v_end between now() + interval '3 months' - interval '1 minute' and now() + interval '3 months' + interval '1 minute',
                 'subscription_ends_at = now + 3 months');
  return next is((select status || plan_code || max_branches from public.companies where id = v_c), 'activet9-pro7', 'status, plan and max_branches from the plan');
  select id into v_ev from public.subscription_events where company_id = v_c and event = 'activated'
     and plan_code = 't9-pro' and payment_note = 'تحويل بنكي 85,000' and created_by = v_adm;
  return next ok(v_ev is not null, 'subscription_events row with note, plan and admin id');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'companies'
                    and record_id = v_c and action = 'update' and new_data ->> 'status' = 'active'), 3, 'activations audited (companies, 3 calls)');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'subscription_events'
                    and record_id = v_ev and action = 'insert'), 1, 'activation audited (subscription_events)');

  -- extend from the later of subscription_ends_at and now
  r := public.admin_subscription_extend(v_c, 2, 'تمديد');
  select subscription_ends_at into v_end2 from public.companies where id = v_c;
  return next ok(v_end2 between v_end + interval '2 months' - interval '1 second' and v_end + interval '2 months' + interval '1 second',
                 'extend adds months to the current end date');
  return next is((select count(*)::int from public.subscription_events where company_id = v_c and event = 'extended'
                    and payment_note = 'تمديد' and created_by = v_adm), 1, 'extend event');

  perform tests.as_postgres();
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '10 days' where id = v_c;
  perform tests.set_admin_claims(v_adm);
  perform public.admin_subscription_extend(v_c, 1, null);
  select subscription_ends_at into v_end2 from public.companies where id = v_c;
  return next ok(v_end2 between now() + interval '1 month' - interval '1 minute' and now() + interval '1 month' + interval '1 minute',
                 'expired subscription extends from now');
  return next is((select status from public.companies where id = v_c), 'active', 'extend reactivates a read_only company');

  return next throws_ok(format($q$select public.admin_subscription_extend(%L, 0, null)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'extend months 0');
  return next throws_ok($q$select public.admin_subscription_extend(gen_random_uuid(), 1, null)$q$, 'P0001', 'NOT_FOUND', 'extend unknown company');
end $$;

create or replace function tests.test_admin_04_suspend_and_trial_extend_guard()
returns setof text language plpgsql as $$
declare
  v_adm uuid := tests.create_user('a04a@x.test'); v_o uuid := tests.create_user('a04o@x.test');
  v_c uuid; v_c2 uuid; r jsonb;
begin
  insert into public.platform_admins (user_id) values (v_adm);
  insert into public.plans (code, name, max_branches) values ('t9-s', 'S', 2);
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o);
  perform tests.set_admin_claims(v_adm);

  return next throws_ok(format($q$select public.admin_subscription_extend(%L, 1, null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'extend needs a plan (trial company never activated)');
  return next throws_ok(format($q$select public.admin_company_suspend(%L, '  ')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'suspend needs a reason');
  r := public.admin_company_suspend(v_c, 'عدم السداد');
  return next is(r ->> 'status', 'suspended', 'suspended');
  return next is((select status from public.companies where id = v_c), 'suspended', 'stored suspended');
  return next is((select count(*)::int from public.subscription_events where company_id = v_c and event = 'suspended'
                    and payment_note = 'عدم السداد' and created_by = v_adm), 1, 'suspend event');
  return next is((select status from public.companies where id = v_c2), 'trial', 'other companies untouched');
  return next throws_ok($q$select public.admin_company_suspend(gen_random_uuid(), 'r')$q$, 'P0001', 'NOT_FOUND', 'suspend unknown company');

  -- suspended company stays suspended on extend; activate reinstates
  perform public.admin_subscription_activate(v_c, 't9-s', 1, null);
  perform public.admin_company_suspend(v_c, 'again');
  r := public.admin_subscription_extend(v_c, 1, null);
  return next is(r ->> 'status', 'suspended', 'extend does not reinstate a suspended company');
  r := public.admin_subscription_activate(v_c, 't9-s', 1, null);
  return next is(r ->> 'status', 'active', 'activate reinstates it');

  -- the suspended company's members are blocked (read-only rule) after suspension
  perform public.admin_company_suspend(v_c, 'final');
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.terminal_register(%L, %L, 'fp-s', 'x')$q$, v_c, tests.branch_id(v_c, 'B1')),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'suspended company cannot write');
end $$;
