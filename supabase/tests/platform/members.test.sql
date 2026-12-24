-- Task 8: settings, branches, warehouses, members and role overrides.
-- Tests run as postgres; identity via tests.set_claims. Only tests.test_* functions are defined here.

-- ------------------------------------------------------------------ branches
create or replace function tests.test_members_01_branch_limit_duplicate_and_warehouse()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m01@x.test'); v_o2 uuid := tests.create_user('m01b@x.test');
  v_c uuid; v_c2 uuid; r jsonb; v_id uuid; v_detail text; v_state text := 'none';
begin
  v_c := tests.create_company_fixture(v_o);            -- B1,B2 ; max_branches = 5
  v_c2 := tests.create_company_fixture(v_o2);
  perform tests.give_chart(v_c);                        -- T002: branch_upsert gives every new branch a cash box
  perform tests.set_claims(v_o);

  r := public.branch_upsert(v_c, jsonb_build_object('code', 'B3', 'name_ar', 'فرع ثلاثة', 'name_en', 'Three',
         'address', 'x', 'phone', '123'));
  v_id := (r ->> 'id')::uuid;
  return next is((select count(*)::int from public.branches where id = v_id and company_id = v_c
                   and code = 'B3' and name_ar = 'فرع ثلاثة' and is_active), 1, 'branch inserted');
  return next is((select count(*)::int from public.warehouses where company_id = v_c and branch_id = v_id
                   and code = 'B3' and kind = 'normal' and is_default_sales and name_ar = 'فرع ثلاثة'), 1,
                 'branch creates its default sales warehouse (code = branch code)');

  perform public.branch_upsert(v_c, jsonb_build_object('code', 'B4', 'name_ar', 'رابع'));
  perform public.branch_upsert(v_c, jsonb_build_object('code', 'B5', 'name_ar', 'خامس'));
  begin
    perform public.branch_upsert(v_c, jsonb_build_object('code', 'B6', 'name_ar', 'سادس'));
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state::text, 'VALIDATION_FAILED|{"errors": [{"code": "limit", "field": "max_branches"}]}'::text,
                 'sixth active branch over max_branches=5 => VALIDATION_FAILED max_branches');
  return next is((select count(*)::int from public.branches where company_id = v_c and code = 'B6'), 0, 'over-limit branch not created');

  return next throws_ok(format($q$select public.branch_upsert(%L, '{"code":"B1","name_ar":"مكرر"}'::jsonb)$q$, v_c),
    'P0001', 'DUPLICATE', 'duplicate branch code => DUPLICATE');
  return next throws_ok(format($q$select public.branch_upsert(%L, '{"code":"TRANSIT","name_ar":"x"}'::jsonb)$q$, v_c),
    'P0001', 'DUPLICATE', 'branch code colliding with a warehouse code => DUPLICATE');
  return next throws_ok(format($q$select public.branch_upsert(%L, '{"code":"bad code","name_ar":"x"}'::jsonb)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'invalid code => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.branch_upsert(%L, '{"code":"Z1"}'::jsonb)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'missing name_ar => VALIDATION_FAILED');

  -- update
  perform public.branch_upsert(v_c, jsonb_build_object('id', v_id, 'name_ar', 'ثلاثة معدل', 'phone', null));
  return next is((select name_ar || coalesce(phone, '-') from public.branches where id = v_id), 'ثلاثة معدل-', 'update name, clear phone');
  return next is((select code from public.branches where id = v_id), 'B3', 'code unchanged when absent');
  return next throws_ok(format($q$select public.branch_upsert(%L, jsonb_build_object('id', %L, 'code', 'B1'))$q$, v_c, v_id),
    'P0001', 'DUPLICATE', 'code change to an existing code => DUPLICATE');
  perform public.branch_upsert(v_c, jsonb_build_object('id', v_id, 'code', 'B3X'));
  return next is((select code from public.branches where id = v_id), 'B3X', 'code change allowed when unique');
  return next throws_ok(format($q$select public.branch_upsert(%L, jsonb_build_object('id', %L, 'name_ar', 'x'))$q$,
      v_c, tests.branch_id(v_c2, 'B1')),
    'P0001', 'NOT_FOUND', 'updating another company''s branch => NOT_FOUND');

  -- deactivate then the limit counts only active branches
  perform public.branch_upsert(v_c, jsonb_build_object('id', v_id, 'is_active', false));
  perform public.branch_upsert(v_c, jsonb_build_object('code', 'B6', 'name_ar', 'سادس'));
  return next is((select count(*)::int from public.branches where company_id = v_c and is_active), 5, 'five active after swap');
  return next throws_ok(format($q$select public.branch_upsert(%L, jsonb_build_object('id', %L, 'is_active', true))$q$, v_c, v_id),
    'P0001', 'VALIDATION_FAILED', 'reactivating over the limit => VALIDATION_FAILED');
end $$;

create or replace function tests.test_members_02_warehouse_upsert()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m02@x.test'); v_bm uuid := tests.create_user('m02b@x.test');
  v_o2 uuid := tests.create_user('m02c@x.test');
  v_c uuid; v_c2 uuid; v_b1 uuid; v_b2 uuid; v_w uuid; v_t uuid; r jsonb;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o2);
  v_b1 := tests.branch_id(v_c, 'B1'); v_b2 := tests.branch_id(v_c, 'B2');
  perform tests.set_claims(v_o);

  r := public.warehouse_upsert(v_c, jsonb_build_object('branch_id', v_b1, 'code', 'W1B', 'name_ar', 'مخزن إضافي',
         'is_default_sales', true));
  v_w := (r ->> 'id')::uuid;
  return next is((select count(*)::int from public.warehouses where id = v_w and kind = 'normal' and is_default_sales and branch_id = v_b1), 1,
                 'warehouse inserted as default');
  return next is((select is_default_sales from public.warehouses where company_id = v_c and code = 'W1'), false,
                 'previous default of the branch cleared in the same transaction');
  return next is((select count(*)::int from public.warehouses where company_id = v_c and branch_id = v_b1 and is_default_sales), 1,
                 'exactly one default per branch');

  perform public.warehouse_upsert(v_c, jsonb_build_object('id', v_w, 'branch_id', v_b1, 'name_ar', 'معدل'));
  return next is((select name_ar from public.warehouses where id = v_w), 'معدل', 'update name');
  -- O30: the current default cannot be un-ticked (the default moves only by ticking another warehouse of the branch, as below)
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('id', %L, 'branch_id', %L, 'is_default_sales', false))$q$, v_c, v_w, v_b1),
    'P0001', 'VALIDATION_FAILED', 'un-ticking the default sales warehouse is refused (O30)');
  perform public.warehouse_upsert(v_c, jsonb_build_object('id', (select id from public.warehouses where company_id = v_c and code = 'W1'),
         'branch_id', v_b1, 'is_default_sales', true));
  return next is((select is_default_sales from public.warehouses where id = v_w), false, 'still not default');
  return next is((select is_default_sales from public.warehouses where company_id = v_c and code = 'W1'), true, 'W1 default again');

  v_t := (select id from public.warehouses where company_id = v_c and kind = 'transit');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('id', %L, 'branch_id', %L, 'name_ar', 'x'))$q$, v_c, v_t, v_b1),
    'P0001', 'VALIDATION_FAILED', 'transit warehouse cannot be edited');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('branch_id', %L, 'code', 'W2', 'name_ar', 'x'))$q$, v_c, v_b1),
    'P0001', 'DUPLICATE', 'duplicate warehouse code => DUPLICATE');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('branch_id', %L, 'code', 'ZZ', 'name_ar', 'x'))$q$, v_c, tests.branch_id(v_c2, 'B1')),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'branch of another company => BRANCH_OUT_OF_SCOPE');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('id', %L, 'branch_id', %L, 'name_ar', 'x'))$q$,
      v_c, (select id from public.warehouses where company_id = v_c2 and kind = 'normal' limit 1), v_b1),
    'P0001', 'NOT_FOUND', 'another company''s warehouse id => NOT_FOUND');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('id', %L, 'branch_id', %L, 'name_ar', 'x'))$q$, v_c, v_w, v_b2),
    'P0001', 'VALIDATION_FAILED', 'moving a warehouse to another branch is rejected');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('id', %L, 'branch_id', %L, 'is_active', false, 'is_default_sales', true))$q$, v_c, v_w, v_b1),
    'P0001', 'VALIDATION_FAILED', 'inactive default warehouse rejected');

  -- branch scope: a branch manager holding settings.manage via override, limited to B1
  perform tests.add_member(v_c, v_bm, 'branch_manager', array['B1']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c, 'branch_manager', 'settings.manage', true);
  perform tests.set_claims(v_bm);
  perform public.warehouse_upsert(v_c, jsonb_build_object('branch_id', v_b1, 'code', 'W1C', 'name_ar', 'ok'));
  return next is((select count(*)::int from public.warehouses where company_id = v_c and code = 'W1C'), 1, 'in-scope branch ok');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('branch_id', %L, 'code', 'W2C', 'name_ar', 'x'))$q$, v_c, v_b2),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'out-of-scope branch => BRANCH_OUT_OF_SCOPE');
end $$;

-- ------------------------------------------------------------------ invite / accept
create or replace function tests.test_members_03_invite_and_accept()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m03@x.test'); v_u uuid := tests.create_user('Invitee@X.test');
  v_c uuid; r jsonb; v_tok text; v_mid uuid; v_b1 uuid; r2 jsonb;
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  update auth.users set email_confirmed_at = now() where id = v_u;
  perform tests.set_claims(v_o);
  r := public.member_invite(v_c, '  INVITEE@x.test ', 'cashier', array[v_b1]);
  v_tok := r ->> 'invite_token'; v_mid := (r ->> 'member_id')::uuid;
  return next ok(v_tok ~ '^[A-Za-z0-9_-]{43}$', 'token is 32 random bytes base64url (43 chars)');
  return next ok((r ->> 'expires_at')::timestamptz between now() + interval '6 days 23 hours' and now() + interval '7 days 1 hour', 'expires in 7 days');
  return next is((select status || '|' || invited_email || '|' || all_branches::text || '|' || role
                    from public.company_members where id = v_mid),
                 'invited|invitee@x.test|false|cashier', 'invited member, email normalised');
  return next is((select count(*)::int from public.member_branches where member_id = v_mid and branch_id = v_b1), 1, 'branch assigned');
  return next is((select invite_token_hash from public.company_members where id = v_mid),
                 encode(extensions.digest(v_tok, 'sha256'), 'hex'), 'sha256 of the token stored');
  return next ok(not exists (select 1 from public.company_members where invite_token_hash = v_tok), 'plaintext token not stored');

  -- an invited (not yet accepted) member is not a member: authorize rejects, nothing leaks
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select public.member_set_pin(%L, '4321')$q$, v_c),
    'P0001', 'NOT_A_MEMBER', 'invitee is not a member before accepting');

  perform tests.set_claims_code(v_u);
  r2 := public.member_accept_invite(v_tok);
  return next is(r2, jsonb_build_object('company_id', v_c, 'member_id', v_mid, 'branch_id', v_b1), 'accept returns company and member, and (T010) his one branch');
  perform tests.set_claims(null); perform tests.as_postgres();
  return next is((select status || '|' || user_id::text || '|' || (invite_token_hash is null)::text || '|' || (invite_expires_at is null)::text
                    from public.company_members where id = v_mid),
                 'active|' || v_u::text || '|true|true', 'active, bound to the user, token and expiry cleared');
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select public.member_accept_invite(%L)$q$, v_tok), 'P0001', 'NOT_FOUND', 'reusing an accepted token => NOT_FOUND');
  return next lives_ok(format($q$select public.member_set_pin(%L, '4321')$q$, v_c), 'accepted member now passes authorize');
end $$;

create or replace function tests.test_members_04_accept_rejections()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m04@x.test'); v_u uuid := tests.create_user('m04u@x.test');
  v_w uuid := tests.create_user('m04w@x.test'); v_a uuid := tests.create_user('m04a@x.test');
  v_un uuid := tests.create_user('m04un@x.test'); r3 jsonb;
  v_c uuid; v_b1 uuid; r jsonb; v_tok text; v_mid uuid;
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  perform tests.set_claims(v_o);
  r := public.member_invite(v_c, 'm04u@x.test', 'cashier', array[v_b1]);
  v_tok := r ->> 'invite_token'; v_mid := (r ->> 'member_id')::uuid;
  update auth.users set email_confirmed_at = now() where id in (v_u, v_w);

  -- right email but not confirmed => NOT_FOUND (no oracle)
  r3 := public.member_invite(v_c, 'm04un@x.test', 'cashier', array[v_b1]);
  perform tests.set_claims(v_un);
  return next throws_ok(format($q$select public.member_accept_invite(%L)$q$, r3 ->> 'invite_token'),
    'P0001', 'NOT_FOUND', 'unconfirmed email => NOT_FOUND');
  perform tests.set_claims(v_o);
  update auth.users set email_confirmed_at = now() where id = v_un;
  perform tests.set_claims_code(v_un);
  return next lives_ok(format($q$select public.member_accept_invite(%L)$q$, r3 ->> 'invite_token'), 'same token works once confirmed');

  perform tests.set_claims(v_w);
  return next throws_ok(format($q$select public.member_accept_invite(%L)$q$, v_tok), 'P0001', 'NOT_FOUND', 'different email => NOT_FOUND');
  return next throws_ok($q$select public.member_accept_invite('nope')$q$, 'P0001', 'NOT_FOUND', 'unknown token => NOT_FOUND');
  return next throws_ok($q$select public.member_accept_invite(null)$q$, 'P0001', 'NOT_FOUND', 'null token => NOT_FOUND');
  return next is((select status from public.company_members where id = v_mid), 'invited', 'still invited after failed attempts');

  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.member_accept_invite(%L)$q$, v_tok), 'P0001', 'NOT_AUTHENTICATED', 'anonymous => NOT_AUTHENTICATED');

  -- expired
  update public.company_members set invite_expires_at = now() - interval '1 second' where id = v_mid;
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select public.member_accept_invite(%L)$q$, v_tok), 'P0001', 'NOT_FOUND', 'expired invite => NOT_FOUND');

  -- already a member of that company (added by another route) => DUPLICATE
  update public.company_members set invite_expires_at = now() + interval '1 day' where id = v_mid;
  perform tests.add_member(v_c, v_u, 'cashier', array['B1']);
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select public.member_accept_invite(%L)$q$, v_tok), 'P0001', 'DUPLICATE', 'already a member => DUPLICATE');
end $$;

create or replace function tests.test_members_05_invite_validation()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m05@x.test'); v_o2 uuid := tests.create_user('m05b@x.test');
  v_ex uuid := tests.create_user('m05ex@x.test'); v_sus uuid := tests.create_user('m05sus@x.test');
  v_c uuid; v_c2 uuid; v_b1 uuid; r jsonb; v_old uuid; v_new jsonb; v_i int;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o2);
  v_b1 := tests.branch_id(v_c, 'B1');
  perform tests.add_member(v_c, v_ex, 'cashier', array['B1']);
  perform tests.add_member(v_c, v_sus, 'cashier', array['B1'], 'suspended');
  perform tests.set_claims(v_o);

  return next throws_ok(format($q$select public.member_invite(%L, 'a@x.test', 'owner', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'inviting role owner => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_invite(%L, 'a@x.test', 'nosuchrole', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'unknown role => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_invite(%L, 'not-an-email', 'accountant', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'bad email => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_invite(%L, 'a@x.test', 'cashier', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'cashier without branches => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_invite(%L, 'a@x.test', 'cashier', '{}'::uuid[])$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'cashier with empty branches => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_invite(%L, 'a@x.test', 'cashier', array[%L]::uuid[])$q$, v_c, tests.branch_id(v_c2, 'B1')),
    'P0001', 'VALIDATION_FAILED', 'branch of another company => VALIDATION_FAILED');

  r := public.member_invite(v_c, 'acc@x.test', 'accountant', null);
  return next is((select all_branches from public.company_members where id = (r ->> 'member_id')::uuid), true,
                 'accountant with no branches => all_branches');
  return next is((select count(*)::int from public.member_branches where member_id = (r ->> 'member_id')::uuid), 0, 'no member_branches rows');

  return next throws_ok(format($q$select public.member_invite(%L, 'ACC@x.test', 'cashier', array[%L]::uuid[])$q$, v_c, v_b1),
    'P0001', 'DUPLICATE', 'open invite for the same email => DUPLICATE');
  return next throws_ok(format($q$select public.member_invite(%L, 'M05EX@x.test', 'accountant', null)$q$, v_c),
    'P0001', 'DUPLICATE', 'active member with that email => DUPLICATE');
  return next throws_ok(format($q$select public.member_invite(%L, 'm05sus@x.test', 'accountant', null)$q$, v_c),
    'P0001', 'DUPLICATE', 'suspended member with that email => DUPLICATE');

  -- an expired invite is re-issued in place with a fresh token
  v_old := (r ->> 'member_id')::uuid;
  update public.company_members set invite_expires_at = now() - interval '1 hour' where id = v_old;
  v_new := public.member_invite(v_c, 'acc@x.test', 'cashier', array[v_b1]);
  return next is((v_new ->> 'member_id')::uuid, v_old, 'expired invite re-issued on the same row');
  return next ok((v_new ->> 'invite_token') <> (r ->> 'invite_token'), 'fresh token');
  return next is((select role || '|' || all_branches::text from public.company_members where id = v_old), 'cashier|false', 'role and scope replaced');
  return next is((select count(*)::int from public.member_branches where member_id = v_old), 1, 'branches replaced');

  -- rate limit: 30 per hour per company (private.hit)
  for v_i in 1..28 loop
    perform public.member_invite(v_c, 'bulk' || v_i || '@x.test', 'accountant', null);
  end loop;
  return next throws_ok(format($q$select public.member_invite(%L, 'bulk99@x.test', 'accountant', null)$q$, v_c),
    'PT429', 'RATE_LIMITED', '31st invite within the hour => RATE_LIMITED');
end $$;

-- ------------------------------------------------------------------ member update
create or replace function tests.test_members_06_update()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m06@x.test'); v_o2 uuid := tests.create_user('m06o2@x.test');
  v_cs uuid := tests.create_user('m06cs@x.test'); v_adm uuid := tests.create_user('m06adm@x.test');
  v_x uuid := tests.create_user('m06x@x.test');
  v_c uuid; v_c2 uuid; v_b2 uuid; v_mo uuid; v_mo2 uuid; v_mcs uuid; v_mx uuid;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_x);
  v_b2 := tests.branch_id(v_c, 'B2');
  v_mo := (select id from public.company_members where company_id = v_c and user_id = v_o);
  v_mcs := tests.add_member(v_c, v_cs, 'cashier', array['B1']);
  v_mx := (select id from public.company_members where company_id = v_c2 and user_id = v_x);
  perform tests.set_claims(v_o);

  perform public.member_update(v_c, v_mcs, jsonb_build_object('role', 'storekeeper', 'branch_ids', jsonb_build_array(v_b2)));
  return next is((select role from public.company_members where id = v_mcs), 'storekeeper', 'role updated');
  return next is((select string_agg(branch_id::text, ',') from public.member_branches where member_id = v_mcs), v_b2::text, 'member_branches replaced');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'company_members'
                    and record_id = v_mcs and action = 'update' and new_data ->> 'role' = 'storekeeper'), 1, 'member_update audited');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"all_branches":true}'::jsonb)$q$, v_c, v_mcs),
    'P0001', 'VALIDATION_FAILED', 'scoped role (storekeeper) cannot take all_branches');
  perform public.member_update(v_c, v_mcs, jsonb_build_object('role', 'accountant', 'all_branches', true));
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_c, v_mcs),
    'P0001', 'VALIDATION_FAILED', 'switching to a scoped role without branches => VALIDATION_FAILED');
  return next is((select all_branches::text || (select count(*)::text from public.member_branches where member_id = v_mcs)
                    from public.company_members where id = v_mcs), 'true0', 'all_branches true clears member_branches');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"all_branches":false}'::jsonb)$q$, v_c, v_mcs),
    'P0001', 'VALIDATION_FAILED', 'no branches and not all_branches => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"status":"active"}'::jsonb)$q$, v_c, v_mcs),
    'P0001', 'VALIDATION_FAILED', 'unknown key => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"ghost"}'::jsonb)$q$, v_c, v_mcs),
    'P0001', 'VALIDATION_FAILED', 'unknown role');
  return next throws_ok(format($q$select public.member_update(%L, %L, jsonb_build_object('branch_ids', jsonb_build_array(%L)))$q$, v_c, v_mcs, tests.branch_id(v_c2, 'B1')),
    'P0001', 'VALIDATION_FAILED', 'branch of another company rejected');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_c, v_mx),
    'P0001', 'NOT_FOUND', 'member of another company => NOT_FOUND');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_c, v_mo),
    'P0001', 'VALIDATION_FAILED', 'demoting the last active owner => VALIDATION_FAILED');

  -- a second owner; a non-owner admin (members.manage via override) cannot touch owners
  v_mo2 := tests.add_member(v_c, v_o2, 'owner');
  perform tests.add_member(v_c, v_adm, 'branch_manager', array['B1']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c, 'branch_manager', 'members.manage', true);
  perform tests.set_claims(v_adm);
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_c, v_mo2),
    'P0001', 'INSUFFICIENT_PERMISSION', 'non-owner cannot change an owner''s role');
  perform tests.set_claims(v_o);
  perform public.member_update(v_c, v_mo2, '{"role":"accountant"}'::jsonb);
  return next is((select role from public.company_members where id = v_mo2), 'accountant', 'owner may demote another owner while one remains');
  perform tests.set_claims(v_adm);
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_c, v_mo),
    'P0001', 'VALIDATION_FAILED', 'demoting the last active owner (by non-owner) => VALIDATION_FAILED');
end $$;

-- ------------------------------------------------------------------ member suspend
create or replace function tests.test_members_07_suspend()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m07@x.test'); v_o2 uuid := tests.create_user('m07o2@x.test');
  v_cs uuid := tests.create_user('m07cs@x.test'); v_adm uuid := tests.create_user('m07adm@x.test');
  v_x uuid := tests.create_user('m07x@x.test'); v_inv uuid := tests.create_user('m07inv@x.test');
  v_c uuid; v_c2 uuid; v_mo uuid; v_mo2 uuid; v_mcs uuid; v_mx uuid; v_minv uuid;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_x);
  v_mo := (select id from public.company_members where company_id = v_c and user_id = v_o);
  v_mcs := tests.add_member(v_c, v_cs, 'cashier', array['B1']);
  v_mx := (select id from public.company_members where company_id = v_c2 and user_id = v_x);
  perform tests.set_claims(v_o);

  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_c, v_mo), 'P0001', 'VALIDATION_FAILED', 'suspending yourself => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_c, v_mx), 'P0001', 'NOT_FOUND', 'suspend member of another company => NOT_FOUND');
  perform public.member_suspend(v_c, v_mcs);
  return next is((select status from public.company_members where id = v_mcs), 'suspended', 'member suspended');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'company_members'
                    and record_id = v_mcs and action = 'update' and new_data ->> 'status' = 'suspended'), 1, 'member_suspend audited');
  return next is(public.member_suspend(v_c, v_mcs), jsonb_build_object('id', v_mcs), 'suspending twice is idempotent');
  perform tests.set_claims(v_cs);
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_c, v_mo), 'P0001', 'NOT_A_MEMBER', 'suspended member loses access immediately');

  -- invited (not yet accepted) members cannot be suspended
  insert into public.company_members (company_id, invited_email, role, all_branches, status)
  values (v_c, 'm07inv@x.test', 'accountant', true, 'invited') returning id into v_minv;
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_c, v_minv), 'P0001', 'VALIDATION_FAILED', 'suspending an invited member => VALIDATION_FAILED');

  -- a second owner and a non-owner admin (members.manage via override)
  v_mo2 := tests.add_member(v_c, v_o2, 'owner');
  perform tests.add_member(v_c, v_adm, 'branch_manager', array['B1']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c, 'branch_manager', 'members.manage', true);
  perform tests.set_claims(v_adm);
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_c, v_mo2),
    'P0001', 'INSUFFICIENT_PERMISSION', 'non-owner cannot suspend an owner');
  perform tests.set_claims(v_o);
  perform public.member_suspend(v_c, v_mo2);
  return next is((select status from public.company_members where id = v_mo2), 'suspended', 'owner may suspend another owner while one remains');
  perform tests.set_claims(v_adm);
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_c, v_mo),
    'P0001', 'VALIDATION_FAILED', 'suspending the last active owner => VALIDATION_FAILED');
end $$;

-- ------------------------------------------------------------------ PIN
create or replace function tests.test_members_08_set_pin()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m07@x.test'); v_o2 uuid := tests.create_user('m07b@x.test');
  v_c uuid; v_c2 uuid; v_h text; v_n int := 0;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o2);
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.member_set_pin(%L, '12a4')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'PIN 12a4 => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_set_pin(%L, %L)$q$, v_c, '١٢٣٤'), 'P0001', 'VALIDATION_FAILED', 'Arabic-Indic digits => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.member_set_pin(%L, '123')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'PIN 123 too short');
  return next throws_ok(format($q$select public.member_set_pin(%L, '1234567')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'PIN of 7 digits too long');
  return next throws_ok(format($q$select public.member_set_pin(%L, null)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'null PIN');
  return next throws_ok(format($q$select public.member_set_pin(%L, E'1234\n')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'trailing newline rejected');
  return next throws_ok(format($q$select public.member_set_pin(%L, '1234')$q$, v_c2), 'P0001', 'NOT_A_MEMBER', 'another company => NOT_A_MEMBER');

  perform tests.as_postgres();
  update public.company_members set pin_failed_count = 3, pin_locked_until = now() + interval '1 minute'
   where company_id = v_c and user_id = v_o;
  perform tests.set_claims(v_o);
  return next is(public.member_set_pin(v_c, '1234'), jsonb_build_object('ok', true), '1234 accepted, returns only {ok:true}');
  perform tests.as_postgres();
  select pin_hash into v_h from public.company_members where company_id = v_c and user_id = v_o;
  return next ok(v_h like '$2%', 'stored as bcrypt');
  return next ok(extensions.crypt('1234', v_h) = v_h and v_h not like '%1234%', 'hash verifies and does not contain the pin');
  return next is((select pin_failed_count::text || (pin_locked_until is null)::text from public.company_members
                   where company_id = v_c and user_id = v_o), '0true', 'failure counter and lock reset');
  perform tests.set_claims(v_o);
  -- N5 (20270113000007): an existing approval PIN is replaced only with the current one (member_change_pin); member_set_pin is the first set
  return next throws_ok(format($q$select public.member_set_pin(%L, '654321')$q$, v_c), 'P0001', 'VALIDATION_FAILED',
                        'member_set_pin refuses to replace an existing PIN (pin/already_set)');
  return next is(public.member_change_pin(v_c, '1234', '654321'), '{"ok": true, "has_pin": true}'::jsonb, 'member_change_pin with the current PIN');
  return next ok(extensions.crypt('654321', (select pin_hash from public.company_members where company_id = v_c and user_id = v_o))
                 = (select pin_hash from public.company_members where company_id = v_c and user_id = v_o), '6 digits ok and replaces the pin');
  return next is((select string_agg(p.proname || ':' || p.provolatile::text, ',' order by p.proname collate "C") from pg_proc p
                   where p.pronamespace = 'public'::regnamespace and p.proname in ('member_set_pin', 'member_invite')),
                 'member_invite:v,member_set_pin:v', 'rate-limited RPCs are volatile');
end $$;

-- ------------------------------------------------------------------ role overrides
create or replace function tests.test_members_09_role_override()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m08@x.test'); v_adm uuid := tests.create_user('m08a@x.test');
  v_o2 uuid := tests.create_user('m08b@x.test');
  v_c uuid; v_c2 uuid; r jsonb;
begin
  v_c := tests.create_company_fixture(v_o); v_c2 := tests.create_company_fixture(v_o2);
  perform tests.set_claims(v_o);
  r := public.role_override_set(v_c, 'cashier', 'pos.price.override', true);
  return next is((select granted from public.company_role_overrides
                   where company_id = v_c and role_code = 'cashier' and permission = 'pos.price.override'), true, 'override inserted');
  perform public.role_override_set(v_c, 'cashier', 'pos.price.override', false);
  return next is((select granted from public.company_role_overrides
                   where company_id = v_c and role_code = 'cashier' and permission = 'pos.price.override'), false, 'override upserted');
  return next is((select count(*)::int from public.company_role_overrides where company_id = v_c), 1, 'one row');
  perform public.role_override_set(v_c, 'accountant', 'inventory.cost.view', true);
  perform public.role_override_set(v_c, 'cashier', 'sales.discount.approve', true);

  return next throws_ok(format($q$select public.role_override_set(%L, 'cashier', 'settings.manage', true)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'settings.manage cannot be overridden');
  return next throws_ok(format($q$select public.role_override_set(%L, 'cashier', 'members.manage', true)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'members.manage cannot be overridden');
  return next throws_ok(format($q$select public.role_override_set(%L, 'owner', 'pos.price.override', true)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'role owner rejected');
  return next throws_ok(format($q$select public.role_override_set(%L, 'ghost', 'pos.price.override', true)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'unknown role rejected');
  return next throws_ok(format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'null granted rejected');

  -- a non-owner holding settings.manage still cannot
  perform tests.add_member(v_c, v_adm, 'branch_manager', array['B1']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c, 'branch_manager', 'settings.manage', true);
  perform tests.set_claims(v_adm);
  return next throws_ok(format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', true)$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'non-owner => INSUFFICIENT_PERMISSION');
end $$;

-- ------------------------------------------------------------------ settings
create or replace function tests.test_members_10_company_settings()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m09@x.test'); v_c uuid; r jsonb; v_logo text;
begin
  v_c := tests.create_company_fixture(v_o);
  -- T004 follow-ups Task 6 (20270113000020): logo_path is the object an upload makes, <company>/logo/<uuid>.(png|jpg|webp) (was any <company>/ path)
  v_logo := v_c::text || '/logo/' || gen_random_uuid()::text || '.png';
  update public.companies set settings = '{"tax_enabled": true}'::jsonb where id = v_c;
  perform tests.set_claims(v_o);

  r := public.company_update_settings(v_c, jsonb_build_object(
         'hidden_modules', jsonb_build_array('hr', 'pos'), 'price_rounding_step', 0.5,
         'invoice_footer', 'شكراً', 'print_lang', 'en', 'logo_path', v_logo));
  return next is(r -> 'settings' -> 'tax_enabled', 'true'::jsonb, 'existing keys preserved (merge)');
  return next is(r -> 'settings' -> 'hidden_modules', '["hr","pos"]'::jsonb, 'hidden_modules set');
  return next is((select settings ->> 'print_lang' from public.companies where id = v_c), 'en', 'print_lang persisted');
  return next is((select logo_path from public.companies where id = v_c), v_logo, 'logo_path also updates companies.logo_path');
  return next is((select settings ? 'logo_path' from public.companies where id = v_c), false, 'logo_path is not copied into settings (Task 6)');
  return next is((public.company_update_settings(v_c, '{"price_rounding_step": 0}'::jsonb)) -> 'settings' -> 'price_rounding_step', '0'::jsonb, 'step 0 allowed');

  return next throws_ok(format($q$select public.company_update_settings(%L, '{"theme":"dark"}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'unknown key => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"hidden_modules":["nope"]}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'unknown module');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"hidden_modules":"hr"}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'hidden_modules must be an array');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"price_rounding_step": -1}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'negative step');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"price_rounding_step": 1000001}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'step too large');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"price_rounding_step": "abc"}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'step not a number');
  return next throws_ok(format($q$select public.company_update_settings(%L, jsonb_build_object('invoice_footer', repeat('x', 1001)))$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'footer > 1000 (T009: was 500)');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"print_lang":"fr"}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'print_lang');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"logo_path":"other/logo.png"}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'logo_path outside company folder');
  return next throws_ok(format($q$select public.company_update_settings(%L, jsonb_build_object('logo_path', %L))$q$, v_c, v_c::text || '/../x.png'), 'P0001', 'VALIDATION_FAILED', 'logo_path traversal');
  return next throws_ok(format($q$select public.company_update_settings(%L, jsonb_build_object('logo_path', %L))$q$, v_c, v_c::text || '/logo.png'), 'P0001', 'VALIDATION_FAILED', 'logo_path not under logo/<uuid> (Task 6: was accepted)');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{}'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'empty settings');
  return next is((select settings ->> 'print_lang' from public.companies where id = v_c), 'en', 'failed calls change nothing');
end $$;

-- ------------------------------------------------------------------ Review Focus 1: every RPC, another company's id
create or replace function tests.test_members_11_other_company_settings_override_pin()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('m11a@x.test'); v_b uuid := tests.create_user('m11b@x.test'); v_ca uuid; v_cb uuid;
begin
  v_ca := tests.create_company_fixture(v_a); v_cb := tests.create_company_fixture(v_b);
  perform tests.set_claims(v_a);   -- member of company A only; every call targets company B
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"print_lang":"en"}'::jsonb)$q$, v_cb), 'P0001', 'NOT_A_MEMBER', 'company_update_settings');
  return next throws_ok(format($q$select public.member_set_pin(%L, '1234')$q$, v_cb), 'P0001', 'NOT_A_MEMBER', 'member_set_pin');
  return next throws_ok(format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', true)$q$, v_cb), 'P0001', 'NOT_A_MEMBER', 'role_override_set');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', true)$q$, v_ca), 'P0001', 'NOT_AUTHENTICATED', 'no session => NOT_AUTHENTICATED');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.company_role_overrides where company_id = v_cb), 0, 'company B untouched');
end $$;

create or replace function tests.test_members_12_other_company_branches_warehouses()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('m12a@x.test'); v_b uuid := tests.create_user('m12b@x.test');
  v_cb uuid; v_bb uuid; v_wb uuid;
begin
  perform tests.create_company_fixture(v_a); v_cb := tests.create_company_fixture(v_b);
  v_bb := tests.branch_id(v_cb, 'B1'); v_wb := (select id from public.warehouses where company_id = v_cb and kind = 'normal' limit 1);
  perform tests.set_claims(v_a);
  return next throws_ok(format($q$select public.branch_upsert(%L, '{"code":"X","name_ar":"x"}'::jsonb)$q$, v_cb), 'P0001', 'NOT_A_MEMBER', 'branch_upsert insert');
  return next throws_ok(format($q$select public.branch_upsert(%L, jsonb_build_object('id', %L, 'name_ar', 'hijack'))$q$, v_cb, v_bb), 'P0001', 'NOT_A_MEMBER', 'branch_upsert update');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('branch_id', %L, 'code', 'X', 'name_ar', 'x'))$q$, v_cb, v_bb), 'P0001', 'NOT_A_MEMBER', 'warehouse_upsert insert');
  return next throws_ok(format($q$select public.warehouse_upsert(%L, jsonb_build_object('id', %L, 'branch_id', %L, 'name_ar', 'hijack'))$q$, v_cb, v_wb, v_bb), 'P0001', 'NOT_A_MEMBER', 'warehouse_upsert update');
  perform tests.as_postgres();
  return next is((select name_ar from public.branches where id = v_bb), 'فرع 1', 'company B branch untouched');
end $$;

create or replace function tests.test_members_13_other_company_members()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('m13a@x.test'); v_b uuid := tests.create_user('m13b@x.test');
  v_ca uuid; v_cb uuid; v_mb uuid;
begin
  v_ca := tests.create_company_fixture(v_a); v_cb := tests.create_company_fixture(v_b);
  v_mb := (select id from public.company_members where company_id = v_cb and user_id = v_b);
  perform tests.set_claims(v_a);
  return next throws_ok(format($q$select public.member_invite(%L, 'x@x.test', 'accountant', null)$q$, v_cb), 'P0001', 'NOT_A_MEMBER', 'member_invite');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_cb, v_mb), 'P0001', 'NOT_A_MEMBER', 'member_update');
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_cb, v_mb), 'P0001', 'NOT_A_MEMBER', 'member_suspend');
  -- own company, other company's member id
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_ca, v_mb), 'P0001', 'NOT_FOUND', 'member_update with foreign member id');
  return next throws_ok(format($q$select public.member_suspend(%L, %L)$q$, v_ca, v_mb), 'P0001', 'NOT_FOUND', 'member_suspend with foreign member id');
  perform tests.as_postgres();
  return next is((select role from public.company_members where id = v_mb), 'owner', 'company B member untouched');
end $$;

-- ------------------------------------------------------------------ audit + secrecy
create or replace function tests.test_members_14_audit_branch_and_invite()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m14@x.test'); v_c uuid; v_mo uuid; v_b uuid; v_mid uuid; r jsonb; v_tok text;
  v_log audit.log%rowtype;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.give_chart(v_c);                        -- T002: branch_upsert gives every new branch a cash box
  v_mo := (select id from public.company_members where company_id = v_c and user_id = v_o);
  perform tests.set_claims(v_o);

  r := public.branch_upsert(v_c, '{"code":"AUD","name_ar":"تدقيق"}'::jsonb);
  v_b := (r ->> 'id')::uuid;
  select * into v_log from audit.log where company_id = v_c and table_name = 'branches' and record_id = v_b and action = 'insert';
  return next is(v_log.member_id, v_mo, 'branch_upsert: audit row carries the acting member');
  return next is(v_log.user_id, v_o, 'branch_upsert: audit row carries the user');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'warehouses' and action = 'insert'
                    and new_data ->> 'code' = 'AUD'), 1, 'default warehouse insert audited');
  perform public.branch_upsert(v_c, jsonb_build_object('id', v_b, 'name_ar', 'تدقيق 2'));
  return next is((select count(*)::int from audit.log where company_id = v_c and record_id = v_b and action = 'update'
                    and old_data ->> 'name_ar' = 'تدقيق' and new_data ->> 'name_ar' = 'تدقيق 2'), 1, 'branch update audited with old/new');

  r := public.member_invite(v_c, 'aud@x.test', 'accountant', null);
  v_tok := r ->> 'invite_token'; v_mid := (r ->> 'member_id')::uuid;
  select * into v_log from audit.log where company_id = v_c and table_name = 'company_members' and record_id = v_mid and action = 'insert';
  return next is(v_log.member_id, v_mo, 'member_invite: audit row carries the inviter');
  return next ok(v_log.new_data is not null and not (v_log.new_data ? 'invite_token_hash'), 'audit row has no invite_token_hash');
  return next ok(position(v_tok in v_log.new_data::text) = 0 and position(encode(extensions.digest(v_tok, 'sha256'), 'hex') in v_log.new_data::text) = 0,
                 'audit row contains neither the token nor its hash');
  return next is(v_log.new_data ->> 'invited_email', 'aud@x.test', 'audit keeps the invited email');
end $$;

create or replace function tests.test_members_14b_audit_settings_override()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m14b@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_claims(v_o);
  perform public.company_update_settings(v_c, '{"print_lang":"en"}'::jsonb);
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'companies' and action = 'update'), 1, 'settings update audited');
  perform public.role_override_set(v_c, 'cashier', 'pos.price.override', true);
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'company_role_overrides'), 1, 'role override audited');
end $$;

create or replace function tests.test_members_15_invite_token_not_readable()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m12@x.test'); v_c uuid; r jsonb;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_claims(v_o);
  r := public.member_invite(v_c, 'sec@x.test', 'accountant', null);
  perform tests.as_user(v_o);
  return next throws_ok($q$select invite_token_hash from public.company_members$q$, '42501', null, 'invite_token_hash not selectable by authenticated');
  return next throws_ok($q$select invite_expires_at from public.company_members$q$, '42501', null, 'invite_expires_at not selectable by authenticated');
  return next throws_ok($q$select pin_hash from public.company_members$q$, '42501', null, 'pin_hash still hidden');
  return next lives_ok($q$select id, invited_email, status from public.company_members$q$, 'granted columns still readable');
  perform tests.as_postgres();
  return next is((select count(*)::int from information_schema.column_privileges
                   where table_schema = 'public' and table_name = 'company_members' and grantee = 'authenticated'
                     and column_name in ('invite_token_hash', 'invite_expires_at') and privilege_type = 'SELECT'), 0,
                 'no column grant on the invite columns');
  return next is((select count(*)::int from pg_indexes where schemaname = 'public' and indexname = 'company_members_invite_token_uq'), 1, 'unique index on token hash');
end $$;

create or replace function tests.test_members_16_rpc_grants()
returns setof text language plpgsql as $$
declare
  v_sigs text[] := array['company_update_settings(uuid,jsonb)', 'branch_upsert(uuid,jsonb)', 'warehouse_upsert(uuid,jsonb)',
    'member_invite(uuid,text,text,uuid[])', 'member_accept_invite(text)', 'member_set_pin(uuid,text)',
    'member_update(uuid,uuid,jsonb)', 'member_suspend(uuid,uuid)', 'role_override_set(uuid,text,text,boolean)'];
  s text;
begin
  foreach s in array v_sigs loop
    return next ok(has_function_privilege('authenticated', ('public.' || s)::regprocedure, 'execute'), s || ': authenticated can execute');
    return next ok(not has_function_privilege('anon', ('public.' || s)::regprocedure, 'execute'), s || ': anon cannot execute');
  end loop;
end $$;

create or replace function tests.test_members_17_owner_promotion()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('m17a@x.test'); v_b uuid := tests.create_user('m17b@x.test');
  v_adm uuid := tests.create_user('m17adm@x.test'); v_t uuid := tests.create_user('m17t@x.test');
  v_c uuid; v_ma uuid; v_mb uuid; v_mt uuid;
begin
  v_c := tests.create_company_fixture(v_a);
  v_ma := (select id from public.company_members where company_id = v_c and user_id = v_a);
  v_mb := tests.add_member(v_c, v_b, 'accountant');
  v_mt := tests.add_member(v_c, v_t, 'accountant');
  perform tests.add_member(v_c, v_adm, 'branch_manager', array['B1']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (v_c, 'branch_manager', 'members.manage', true);

  perform tests.set_claims(v_a);
  perform public.member_update(v_c, v_mb, '{"role":"owner"}'::jsonb);
  return next is((select role from public.company_members where id = v_mb), 'owner', 'owner promotes another member to owner');
  perform tests.set_claims(v_b);
  perform public.member_update(v_c, v_ma, '{"role":"accountant"}'::jsonb);
  return next is((select role from public.company_members where id = v_ma), 'accountant', 'new owner demotes the original while one owner remains');
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"cashier"}'::jsonb)$q$, v_c, v_mb),
    'P0001', 'VALIDATION_FAILED', 'demoting the last owner still fails');
  perform tests.set_claims(v_adm);
  return next throws_ok(format($q$select public.member_update(%L, %L, '{"role":"owner"}'::jsonb)$q$, v_c, v_mt),
    'P0001', 'INSUFFICIENT_PERMISSION', 'non-owner with members.manage cannot promote to owner');
  return next is((select role from public.company_members where id = v_mt), 'accountant', 'target unchanged');
  return next throws_ok(format($q$select public.member_invite(%L, 'x17@x.test', 'owner', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'invite with role owner is still rejected');
end $$;

create or replace function tests.test_members_18_audit_warehouse_accept_pin()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m18@x.test'); v_u uuid := tests.create_user('m18u@x.test');
  v_c uuid; v_b1 uuid; r jsonb; v_tok text; v_mid uuid; v_w uuid; v_hash text; v_log audit.log%rowtype; v_all text;
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  update auth.users set email_confirmed_at = now() where id = v_u;
  perform tests.set_claims(v_o);
  v_w := (public.warehouse_upsert(v_c, jsonb_build_object('branch_id', v_b1, 'code', 'WAUD', 'name_ar', 'تدقيق')) ->> 'id')::uuid;
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'warehouses' and record_id = v_w and action = 'insert'), 1, 'warehouse_upsert insert audited');
  perform public.warehouse_upsert(v_c, jsonb_build_object('id', v_w, 'name_ar', 'تدقيق 2'));
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'warehouses' and record_id = v_w and action = 'update'), 1, 'warehouse_upsert update audited (branch_id optional on update)');

  r := public.member_invite(v_c, 'm18u@x.test', 'accountant', null);
  v_tok := r ->> 'invite_token'; v_mid := (r ->> 'member_id')::uuid;
  v_hash := encode(extensions.digest(v_tok, 'sha256'), 'hex');
  perform tests.set_claims_code(v_u);
  perform public.member_accept_invite(v_tok);
  select * into v_log from audit.log where company_id = v_c and table_name = 'company_members' and record_id = v_mid and action = 'update'
   order by id desc limit 1;
  return next ok(v_log.id is not null, 'member_accept_invite audited');
  return next ok(not (coalesce(v_log.old_data, '{}') ? 'invite_token_hash') and not (coalesce(v_log.new_data, '{}') ? 'invite_token_hash'), 'accept row has no invite_token_hash key');
  v_all := coalesce(v_log.old_data::text, '') || coalesce(v_log.new_data::text, '');
  return next ok(position(v_hash in v_all) = 0 and position(v_tok in v_all) = 0, 'accept row contains neither token nor hash');

  perform public.member_set_pin(v_c, '2468');
  select * into v_log from audit.log where company_id = v_c and table_name = 'company_members' and record_id = v_mid
   order by id desc limit 1;
  return next ok(not exists (select 1 from audit.log l where l.company_id = v_c and l.table_name = 'company_members'
                  and (coalesce(l.old_data::text, '') || coalesce(l.new_data::text, '')) ~ '(pin_hash|\$2[abxy]?\$)'), 'no audit row of the company contains pin_hash or a bcrypt string');
end $$;

create or replace function tests.test_members_19_read_only_subscription()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('m19@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  update public.companies set trial_ends_at = now() - interval '4 days' where id = v_c;
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select public.branch_upsert(%L, '{"code":"RO","name_ar":"x"}'::jsonb)$q$, v_c),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'branch_upsert on a read-only company => SUBSCRIPTION_READ_ONLY');
  return next throws_ok(format($q$select public.company_update_settings(%L, '{"print_lang":"en"}'::jsonb)$q$, v_c),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'settings write blocked too');
end $$;
