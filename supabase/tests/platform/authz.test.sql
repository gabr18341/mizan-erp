-- Task 3: authorization functions (private.is_member / can_access_branch / has_permission /
-- company_write_allowed / authorize / check_approval / verify_approval).
-- private.* is called as postgres with JWT claims set via tests.set_claims (see _helpers.sql).

create or replace function tests.test_authz_01_not_authenticated()
returns setof text language plpgsql as $$
declare v_owner uuid := tests.create_user('az1@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_owner);
  perform tests.set_claims(null);
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use')$q$, v_c),
    'P0001', 'NOT_AUTHENTICATED', 'no session => NOT_AUTHENTICATED');
  return next is(private.is_member(v_c), false, 'is_member false without session');
end $$;

create or replace function tests.test_authz_02_not_a_member_other_company()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('az2a@x.test'); v_b uuid := tests.create_user('az2b@x.test');
  v_ca uuid; v_cb uuid;
begin
  v_ca := tests.create_company_fixture(v_a); v_cb := tests.create_company_fixture(v_b);
  perform tests.set_claims(v_b);
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use')$q$, v_ca),
    'P0001', 'NOT_A_MEMBER', 'member of B calling for A => NOT_A_MEMBER');
  return next is(private.is_member(v_ca), false, 'is_member(A) false for B owner');
  return next is(private.is_member(v_cb), true, 'is_member(B) true for B owner');
  return next is(private.has_permission(v_ca, 'pos.use'), false, 'has_permission false cross-company');
end $$;

create or replace function tests.test_authz_03_suspended_is_not_a_member()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az3o@x.test'); v_u uuid := tests.create_user('az3u@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.add_member(v_c, v_u, 'cashier', array['B1'], 'suspended');
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use')$q$, v_c),
    'P0001', 'NOT_A_MEMBER', 'suspended member => NOT_A_MEMBER');
  return next is(private.is_member(v_c), false, 'is_member false when suspended');
  return next is(private.can_access_branch(v_c, tests.branch_id(v_c, 'B1')), false,
    'can_access_branch false when suspended');
end $$;

create or replace function tests.test_authz_04_cashier_insufficient_permission()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az4o@x.test'); v_u uuid := tests.create_user('az4u@x.test');
  v_c uuid; v_detail text;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.add_member(v_c, v_u, 'cashier', array['B1']);
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select private.authorize(%L, 'settings.manage')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier lacks settings.manage');
  begin
    perform private.authorize(v_c, 'settings.manage');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
  end;
  return next is(v_detail::jsonb, '{"permission":"settings.manage"}'::jsonb,
    'detail carries the missing permission');
  return next is(private.has_permission(v_c, 'pos.use'), true, 'cashier has pos.use');
  return next is(private.has_permission(v_c, 'settings.manage'), false, 'cashier lacks settings.manage');
  return next is(private.has_permission(v_c, null), false, 'null permission => false');
end $$;

create or replace function tests.test_authz_05_branch_scope()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az5o@x.test'); v_u uuid := tests.create_user('az5u@x.test');
  v_c uuid; v_other uuid; v_m uuid; v_b1 uuid; v_b2 uuid; v_foreign uuid;
begin
  v_c := tests.create_company_fixture(v_o, 2);
  v_other := tests.create_company_fixture(tests.create_user('az5x@x.test'), 1);
  v_m := tests.add_member(v_c, v_u, 'cashier', array['B1']);
  v_b1 := tests.branch_id(v_c, 'B1'); v_b2 := tests.branch_id(v_c, 'B2');
  v_foreign := tests.branch_id(v_other, 'B1');
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use', %L)$q$, v_c, v_b2),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'cashier of B1 asking B2');
  return next is(private.authorize(v_c, 'pos.use', v_b1), v_m, 'cashier of B1 on B1 returns member id');
  return next is(private.authorize(v_c, 'pos.use'), v_m, 'null branch skips the branch check');
  return next is(private.can_access_branch(v_c, v_b2), false, 'can_access_branch false for B2');
  return next is(private.can_access_branch(v_c, v_b1), true, 'can_access_branch true for B1');
  return next is(private.can_access_branch(v_c, null), true, 'null branch = company-level row: any member');
  return next is(private.can_access_branch(v_c, v_foreign), false, 'foreign-company branch never accessible');
  perform tests.set_claims(v_o);
  return next is(private.can_access_branch(v_c, v_b2), true, 'all_branches owner reaches B2');
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use', %L)$q$, v_c, v_foreign),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'even all_branches owner: foreign branch is out of scope');
end $$;

create or replace function tests.test_authz_06_role_overrides()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az6o@x.test'); v_u uuid := tests.create_user('az6u@x.test');
  v_c uuid; v_c2 uuid; v_m uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  v_c2 := tests.create_company_fixture(tests.create_user('az6x@x.test'));
  v_m := tests.add_member(v_c, v_u, 'cashier', array['B1']);
  perform tests.set_claims(v_u);
  return next is(private.has_permission(v_c, 'pos.price.override'), false, 'cashier default: no price override');

  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c, 'cashier', 'pos.price.override', true);
  return next is(private.authorize(v_c, 'pos.price.override'), v_m, 'override granted=true adds the permission');

  update public.company_role_overrides set granted = false
   where company_id = v_c and role_code = 'cashier' and permission = 'pos.price.override';
  return next throws_ok(format($q$select private.authorize(%L, 'pos.price.override')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'override granted=false => INSUFFICIENT_PERMISSION');

  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c, 'cashier', 'pos.use', false);
  return next is(private.has_permission(v_c, 'pos.use'), false, 'override granted=false removes a role grant');

  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (v_c2, 'cashier', 'pos.use', true);
  return next is(private.has_permission(v_c, 'pos.use'), false, 'another company''s override does not leak');
end $$;

create or replace function tests.test_authz_07_subscription_read_only()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az7o@x.test'); v_c uuid; v_m uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  select id into v_m from public.company_members where company_id = v_c;
  update public.companies set trial_ends_at = now() - interval '4 days' where id = v_c;
  perform tests.set_claims(v_o);
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use')$q$, v_c),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'trial ended 4 days ago: write blocked');
  return next is(private.authorize(v_c, 'pos.use', null, false), v_m, 'p_write=false still returns member id');
  return next throws_ok(format($q$select private.authorize(%L, 'settings.manage')$q$, v_c),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'owner write blocked as well');
  -- order: permission error wins over subscription error
  update public.company_members set role = 'cashier' where id = v_m;
  return next throws_ok(format($q$select private.authorize(%L, 'settings.manage')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'permission is checked before subscription state');
end $$;

create or replace function tests.test_authz_08_company_write_allowed_matrix()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('az8o@x.test'); v_c uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_claims(v_o);
  return next is(private.company_write_allowed(v_c), true, 'trial within period');
  update public.companies set trial_ends_at = now() - interval '2 days' where id = v_c;
  return next is(private.company_write_allowed(v_c), true, 'trial: inside 3-day grace');
  update public.companies set trial_ends_at = now() - interval '4 days' where id = v_c;
  return next is(private.company_write_allowed(v_c), false, 'trial: grace over');
  update public.companies set status = 'active', subscription_ends_at = now() + interval '10 days' where id = v_c;
  return next is(private.company_write_allowed(v_c), true, 'active with future subscription');
  update public.companies set subscription_ends_at = now() - interval '2 days' where id = v_c;
  return next is(private.company_write_allowed(v_c), true, 'active: inside grace');
  update public.companies set subscription_ends_at = now() - interval '4 days' where id = v_c;
  return next is(private.company_write_allowed(v_c), false, 'active: grace over');
  update public.companies set status = 'past_due', subscription_ends_at = now() - interval '1 day' where id = v_c;
  return next is(private.company_write_allowed(v_c), true, 'past_due inside grace');
  update public.companies set status = 'active', subscription_ends_at = null,
         trial_ends_at = now() + interval '1 day' where id = v_c;
  return next is(private.company_write_allowed(v_c), true, 'active without subscription_ends_at falls back to trial_ends_at');
  update public.companies set status = 'read_only', subscription_ends_at = now() + interval '30 days' where id = v_c;
  return next is(private.company_write_allowed(v_c), false, 'read_only => false');
  update public.companies set status = 'suspended' where id = v_c;
  return next is(private.company_write_allowed(v_c), false, 'suspended => false');
  return next is(private.company_write_allowed(gen_random_uuid()), false, 'unknown company => false');
  return next is(private.company_write_allowed(null), false, 'null company => false');
end $$;

create or replace function tests.test_authz_09_authorize_sets_member_setting()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('az9o@x.test'); v_c uuid; v_m uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  select id into v_m from public.company_members where company_id = v_c;
  perform tests.set_claims(v_o);
  return next is(private.authorize(v_c, 'settings.manage', tests.branch_id(v_c, 'B2')), v_m,
    'owner authorized, returns member id');
  return next is(current_setting('mizan.member_id', true), v_m::text, 'mizan.member_id set for the audit trigger');
end $$;

-- pin helper: creates an approver (branch_manager with pin) in company p_c
create or replace function tests.make_approver(p_c uuid, p_email text, p_role text, p_pin text)
returns uuid language plpgsql as $$
declare v_m uuid;
begin
  v_m := tests.add_member(p_c, tests.create_user(p_email), p_role);
  update public.company_members set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')) where id = v_m;
  return v_m;
end $$;

create or replace function tests.test_authz_10_approval_lockout()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az10o@x.test'); v_c uuid; v_ap uuid; i int;
  v_bad jsonb;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'az10a@x.test', 'branch_manager', '4321');
  perform tests.set_claims(v_o);
  v_bad := jsonb_build_object('approver_member_id', v_ap, 'pin', '0000');

  return next is(private.check_approval(v_c, jsonb_build_object('approver_member_id', v_ap, 'pin', '4321'), 'pos.price.override'),
    v_ap, 'right PIN accepted');
  return next is(current_setting('mizan.approver_id', true), v_ap::text, 'mizan.approver_id set');

  for i in 1..4 loop
    return next is(private.check_approval(v_c, v_bad, 'pos.price.override'), null::uuid, 'wrong PIN #' || i || ' rejected');
  end loop;
  return next is((select pin_failed_count from public.company_members where id = v_ap), 4, '4 failures counted');
  return next is((select pin_locked_until from public.company_members where id = v_ap), null::timestamptz, 'not locked yet');
  -- a success resets the counter
  perform private.check_approval(v_c, jsonb_build_object('approver_member_id', v_ap, 'pin', '4321'), 'pos.price.override');
  return next is((select pin_failed_count from public.company_members where id = v_ap), 0, 'success resets the counter');

  for i in 1..5 loop
    perform private.check_approval(v_c, v_bad, 'pos.price.override');
  end loop;
  return next ok((select pin_locked_until > now() + interval '4 minutes 50 seconds'
                    and pin_locked_until <= now() + interval '5 minutes'
                    from public.company_members where id = v_ap), '5th failure locks for 5 minutes');
  return next is((select pin_failed_count from public.company_members where id = v_ap), 0, 'count reset when lock starts');

  return next is(private.check_approval(v_c, jsonb_build_object('approver_member_id', v_ap, 'pin', '4321'), 'pos.price.override'),
    null::uuid, 'right PIN refused while locked');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$,
      v_c, jsonb_build_object('approver_member_id', v_ap, 'pin', '4321')::text),
    'P0001', 'INVALID_APPROVER', '6th attempt (right PIN) while locked => INVALID_APPROVER');

  update public.company_members set pin_locked_until = now() - interval '1 second' where id = v_ap;
  return next is(private.verify_approval(v_c, jsonb_build_object('approver_member_id', v_ap, 'pin', '4321'), 'pos.price.override'),
    v_ap, 'after the lock expires the right PIN works again');
  return next is((select pin_locked_until from public.company_members where id = v_ap), null::timestamptz, 'lock cleared on success');
end $$;

create or replace function tests.test_authz_11_approval_eligibility_and_rollback()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az11o@x.test'); v_c uuid; v_other uuid;
  v_mgr uuid; v_cash uuid; v_nopin uuid; v_susp uuid; v_foreign uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  v_other := tests.create_company_fixture(tests.create_user('az11x@x.test'));
  v_mgr := tests.make_approver(v_c, 'az11m@x.test', 'branch_manager', '1111');
  v_cash := tests.make_approver(v_c, 'az11c@x.test', 'cashier', '2222');
  v_nopin := tests.add_member(v_c, tests.create_user('az11n@x.test'), 'owner');
  v_susp := tests.make_approver(v_c, 'az11s@x.test', 'owner', '3333');
  update public.company_members set status = 'suspended' where id = v_susp;
  v_foreign := tests.make_approver(v_other, 'az11f@x.test', 'owner', '4444');
  perform tests.set_claims(v_o);

  return next is(private.verify_approval(v_c, jsonb_build_object('approver_member_id', v_mgr, 'pin', '1111'), 'pos.price.override'),
    v_mgr, 'branch_manager with pin approves');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('approver_member_id', v_cash, 'pin', '2222')::text),
    'P0001', 'INVALID_APPROVER', 'approver lacking the permission');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('approver_member_id', v_nopin, 'pin', '1')::text),
    'P0001', 'INVALID_APPROVER', 'approver without pin_hash');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('approver_member_id', v_susp, 'pin', '3333')::text),
    'P0001', 'INVALID_APPROVER', 'suspended approver');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('approver_member_id', v_foreign, 'pin', '4444')::text),
    'P0001', 'INVALID_APPROVER', 'approver of another company');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      '{"approver_member_id":"not-a-uuid","pin":"1"}'),
    'P0001', 'INVALID_APPROVER', 'malformed approver id');
  return next throws_ok(format($q$select private.verify_approval(%L, null, 'pos.price.override')$q$, v_c),
    'P0001', 'INVALID_APPROVER', 'null approval payload');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('approver_member_id', v_mgr)::text),
    'P0001', 'INVALID_APPROVER', 'missing pin');

  -- Real Postgres behavior: verify_approval raises, so the failure counter it incremented is
  -- rolled back with the failing statement (throws_ok runs it in a subtransaction).
  perform private.verify_approval(v_c, jsonb_build_object('approver_member_id', v_mgr, 'pin', '1111'), 'pos.price.override');
  begin
    perform private.verify_approval(v_c, jsonb_build_object('approver_member_id', v_mgr, 'pin', '9999'), 'pos.price.override');
  exception when others then null;
  end;
  return next is((select pin_failed_count from public.company_members where id = v_mgr), 0,
    'verify_approval raising rolls back its own counter increment (use check_approval to persist)');
end $$;
