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
  v_o uuid := tests.create_user('az10o@x.test'); v_c uuid; v_ap uuid; i int; r jsonb;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'az10a@x.test', 'branch_manager', '4321');
  perform tests.as_user(v_o);   -- real API role: approval_request must be executable by authenticated
  for i in 1..4 loop
    r := public.approval_request(v_c, v_ap, '0000', 'pos.price.override');
    return next is(r, '{"ok": false, "code": "INVALID_APPROVER"}'::jsonb, 'wrong PIN #' || i || ' returns ok:false');
  end loop;
  perform tests.as_postgres();
  return next is((select pin_failed_count from public.company_members where id = v_ap), 4, '4 failures counted');
  perform tests.as_user(v_o);
  r := public.approval_request(v_c, v_ap, '0000', 'pos.price.override');
  return next is(r ->> 'ok', 'false', '5th wrong PIN returns ok:false');
  perform tests.as_postgres();
  return next ok((select pin_locked_until > now() + interval '4 minutes 50 seconds'
                    and pin_locked_until <= now() + interval '5 minutes'
                    from public.company_members where id = v_ap), '5th failure locks for 5 minutes');
  return next is((select pin_failed_count from public.company_members where id = v_ap), 0, 'count reset when lock starts');

  perform tests.as_user(v_o);
  r := public.approval_request(v_c, v_ap, '4321', 'pos.price.override');
  return next ok((r ->> 'ok') = 'false' and r ->> 'code' = 'INVALID_APPROVER' and (r ->> 'locked_until') is not null,
    'right PIN while locked => ok:false with locked_until');
  return next ok(not (r ? 'approval_token'), 'no token while locked');

  perform tests.as_postgres();
  update public.company_members set pin_locked_until = now() - interval '1 second' where id = v_ap;
  perform tests.as_user(v_o);
  r := public.approval_request(v_c, v_ap, '4321', 'pos.price.override');
  return next ok((r ->> 'ok') = 'true' and (r ->> 'approval_token') is not null and (r ->> 'expires_at') is not null,
    'after the lock the right PIN returns a token');
  perform tests.as_postgres();
  return next is((select pin_locked_until from public.company_members where id = v_ap), null::timestamptz, 'lock cleared on success');
  return next is((select count(*) from private.approval_tokens where token_hash = r ->> 'approval_token'), 0::bigint,
    'only the hash is stored, never the token');
end $$;

create or replace function tests.test_authz_11_approval_token_lifecycle()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az11o@x.test'); v_u2 uuid := tests.create_user('az11u@x.test');
  v_c uuid; v_other uuid; v_ap uuid; r jsonb; tok text; v_ap_id uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  v_other := tests.create_company_fixture(tests.create_user('az11x@x.test'));
  v_ap := tests.make_approver(v_c, 'az11m@x.test', 'owner', '1111');
  perform tests.add_member(v_c, v_u2, 'owner');
  perform tests.set_claims(v_o);

  r := public.approval_request(v_c, v_ap, '1111', 'pos.price.override');
  tok := r ->> 'approval_token';
  return next ok(tok is not null and tok ~ '^[A-Za-z0-9_-]{43}$', 'token is 32 bytes base64url');
  return next is((select expires_at - created_at from private.approval_tokens limit 1), interval '120 seconds', 'expires in 120 s');
  return next is(private.verify_approval(v_c, jsonb_build_object('token', tok), 'pos.price.override'), v_ap,
    'verify_approval returns the approver member id');
  return next is(current_setting('mizan.approver_id', true), v_ap::text, 'mizan.approver_id set');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('token', tok)::text), 'P0001', 'INVALID_APPROVER', 'token reuse refused');
  -- (a raise rolls back set_config together with the failing statement, so "cleared on failure"
  -- is asserted on the non-raising checker; after a raise the request is aborted anyway)
  perform set_config('mizan.approver_id', v_ap::text, true);
  return next is(private.check_approval(v_c, jsonb_build_object('approver_member_id', v_ap, 'pin', 'bad'), 'pos.price.override'),
    null::uuid, 'check_approval returns null on a wrong PIN');
  return next is(nullif(current_setting('mizan.approver_id', true), ''), null, 'mizan.approver_id cleared on a failed check');

  r := public.approval_request(v_c, v_ap, '1111', 'pos.price.override'); tok := r ->> 'approval_token';
  update private.approval_tokens set expires_at = now() - interval '1 second' where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('token', tok)::text), 'P0001', 'INVALID_APPROVER', 'expired token refused');

  r := public.approval_request(v_c, v_ap, '1111', 'pos.price.override'); tok := r ->> 'approval_token';
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'sales.discount.approve')$q$, v_c,
      jsonb_build_object('token', tok)::text), 'P0001', 'INVALID_APPROVER', 'token for another permission refused');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_other,
      jsonb_build_object('token', tok)::text), 'P0001', 'INVALID_APPROVER', 'token from another company refused');
  perform tests.set_claims(v_u2);
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('token', tok)::text), 'P0001', 'INVALID_APPROVER', 'token used by a different user refused');
  perform tests.set_claims(v_o);
  update public.company_members set status = 'suspended' where id = v_ap;
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('token', tok)::text), 'P0001', 'INVALID_APPROVER', 'approver suspended after issuing => refused');
  update public.company_members set status = 'active' where id = v_ap;
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c, '{"token":"nope"}'),
    'P0001', 'INVALID_APPROVER', 'unknown token refused');
  return next throws_ok(format($q$select private.verify_approval(%L, null, 'pos.price.override')$q$, v_c),
    'P0001', 'INVALID_APPROVER', 'null payload refused');
  return next throws_ok(format($q$select private.verify_approval(%L, %L::jsonb, 'pos.price.override')$q$, v_c,
      jsonb_build_object('approver_member_id', v_ap, 'pin', '1111')::text),
    'P0001', 'INVALID_APPROVER', 'a raw PIN payload is no longer accepted');
  return next is(private.verify_approval(v_c, jsonb_build_object('token', tok), 'pos.price.override'), v_ap,
    'the still-unused token works once the approver is active again');
end $$;

create or replace function tests.test_authz_12_approval_request_eligibility()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az12o@x.test'); v_c uuid; v_other uuid;
  v_cash uuid; v_nopin uuid; v_susp uuid; v_foreign uuid; v_out uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  v_other := tests.create_company_fixture(tests.create_user('az12x@x.test'));
  v_cash := tests.make_approver(v_c, 'az12c@x.test', 'cashier', '2222');
  v_nopin := tests.add_member(v_c, tests.create_user('az12n@x.test'), 'owner');
  v_susp := tests.make_approver(v_c, 'az12s@x.test', 'owner', '3333');
  update public.company_members set status = 'suspended' where id = v_susp;
  v_foreign := tests.make_approver(v_other, 'az12f@x.test', 'owner', '4444');
  v_out := tests.create_user('az12out@x.test');
  perform tests.set_claims(v_o);
  return next is((public.approval_request(v_c, v_cash, '2222', 'pos.price.override')) ->> 'ok', 'false', 'approver lacking the permission => ok:false');
  return next is((public.approval_request(v_c, v_nopin, '1', 'pos.price.override')) ->> 'ok', 'false', 'member without pin_hash => ok:false');
  return next is((public.approval_request(v_c, v_susp, '3333', 'pos.price.override')) ->> 'ok', 'false', 'suspended approver => ok:false');
  return next is((public.approval_request(v_c, v_foreign, '4444', 'pos.price.override')) ->> 'ok', 'false', 'approver of another company => ok:false');
  return next is((public.approval_request(v_c, gen_random_uuid(), '1', 'pos.price.override')) ->> 'ok', 'false', 'unknown approver => ok:false');
  return next is((public.approval_request(v_c, v_cash, null, 'pos.price.override')) ->> 'ok', 'false', 'null pin => ok:false');
  perform tests.set_claims(v_out);
  return next throws_ok(format($q$select public.approval_request(%L, %L, '2222', 'pos.use')$q$, v_c, v_cash),
    'P0001', 'NOT_A_MEMBER', 'approval_request from a non-member => NOT_A_MEMBER');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.approval_request(%L, %L, '2222', 'pos.use')$q$, v_c, v_cash),
    'P0001', 'NOT_AUTHENTICATED', 'approval_request without session => NOT_AUTHENTICATED');
  perform tests.as_anon();
  return next throws_ok(format($q$select public.approval_request(%L, %L, '2222', 'pos.use')$q$, v_c, v_cash),
    '42501', null, 'anon cannot execute approval_request');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_authz_13_check_order_and_null_perm()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('az13o@x.test'); v_u uuid := tests.create_user('az13u@x.test');
  v_inv uuid := tests.create_user('az13i@x.test');
  v_c uuid; v_m uuid; v_b2 uuid;
begin
  v_c := tests.create_company_fixture(v_o, 2);
  v_b2 := tests.branch_id(v_c, 'B2');
  v_m := tests.add_member(v_c, v_u, 'cashier', array['B1']);
  perform tests.set_claims(v_u);
  return next throws_ok(format($q$select private.authorize(%L, 'settings.manage', %L)$q$, v_c, v_b2),
    'P0001', 'INSUFFICIENT_PERMISSION', 'permission is checked before branch scope');
  update public.companies set status = 'read_only' where id = v_c;
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use', %L)$q$, v_c, v_b2),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'branch scope is checked before subscription state');
  return next is(private.authorize(v_c, null, null, false), v_m, 'null permission skips the permission check');
  return next throws_ok(format($q$select private.authorize(%L, null, %L, false)$q$, v_c, v_b2),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'null permission still enforces branch scope');
  return next throws_ok(format($q$select private.authorize(%L, null)$q$, v_c),
    'P0001', 'SUBSCRIPTION_READ_ONLY', 'null permission still enforces subscription on writes');
  -- invited member (no user yet) can never be a member
  insert into public.company_members (company_id, role, status, invited_email) values (v_c, 'cashier', 'invited', 'az13i@x.test');
  perform tests.set_claims(v_inv);
  return next throws_ok(format($q$select private.authorize(%L, 'pos.use')$q$, v_c),
    'P0001', 'NOT_A_MEMBER', 'invited member => NOT_A_MEMBER');
end $$;
