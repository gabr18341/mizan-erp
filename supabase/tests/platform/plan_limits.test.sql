-- Subscription plans and limits (migration 20261201000014). Tests run as postgres; identity via tests.set_claims.
-- NULL max_terminals / max_users = unlimited. Only tests.test_plan_limits_* functions are defined here.

create or replace function tests.test_plan_limits_01_seeded_plans()
returns setof text language plpgsql as $$
begin
  return next is((select count(*)::int from public.plans where code in ('dukkan', 'matjar', 'muassasa')), 3, 'three plans seeded');
  return next is((select name || '|' || max_branches || '|' || max_terminals || '|' || max_users || '|' || price_monthly::int || '|' || currency || '|' || is_active
                    from public.plans where code = 'dukkan'),
                 'دكان|1|1|3|12|USD|true', 'dukkan: 1 branch, 1 terminal, 3 users, 12 USD');
  return next is((select name || '|' || max_branches || '|' || max_terminals || '|' || max_users || '|' || price_monthly::int || '|' || currency || '|' || is_active
                    from public.plans where code = 'matjar'),
                 'متجر|3|5|10|29|USD|true', 'matjar: 3 branches, 5 terminals, 10 users, 29 USD');
  return next is((select name || '|' || max_branches || '|' || coalesce(max_terminals::text, 'null') || '|' || coalesce(max_users::text, 'null')
                         || '|' || price_monthly::int || '|' || currency || '|' || is_active
                    from public.plans where code = 'muassasa'),
                 'مؤسسة|10|null|null|59|USD|true', 'muassasa: 10 branches, unlimited terminals and users, 59 USD');
  return next throws_ok($q$insert into public.plans (code, name, max_branches, max_terminals) values ('pl-bad1', 'x', 1, 0)$q$,
    '23514', null, 'max_terminals must be > 0 or null');
  return next throws_ok($q$insert into public.plans (code, name, max_branches, max_users) values ('pl-bad2', 'x', 1, 0)$q$,
    '23514', null, 'max_users must be > 0 or null');
  return next throws_ok($q$insert into public.companies (name, max_users) values ('pl-bad3', 0)$q$,
    '23514', null, 'companies.max_users must be > 0 or null');
end $$;

create or replace function tests.test_plan_limits_02_trial_onboarding()
returns setof text language plpgsql as $$
declare
  v_u uuid := tests.create_user('pl2@x.test'); r jsonb; v_c uuid; v_log int;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة', 'branch_name', 'فرع'));
  v_c := (r ->> 'company_id')::uuid;
  return next is((select status || '|' || max_branches || '|' || max_terminals || '|' || max_users from public.companies where id = v_c),
                 'trial|3|5|10', 'trial company gets 3 branches, 5 terminals, 10 users');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'companies' and record_id = v_c
                    and action = 'insert' and (new_data ->> 'max_terminals')::int = 5 and (new_data ->> 'max_users')::int = 10), 1,
                 'company insert with limits is audited');
end $$;

create or replace function tests.test_plan_limits_03_activate_copies_limits()
returns setof text language plpgsql as $$
declare
  v_adm uuid := tests.create_user('pl3a@x.test'); v_o uuid := tests.create_user('pl3o@x.test');
  v_c uuid; r jsonb;
begin
  insert into public.platform_admins (user_id) values (v_adm);
  v_c := tests.create_company_fixture(v_o);
  perform tests.set_admin_claims(v_adm);

  r := public.admin_subscription_activate(v_c, 'dukkan', 1, 'n');
  return next is((select plan_code || '|' || max_branches || '|' || max_terminals || '|' || max_users from public.companies where id = v_c),
                 'dukkan|1|1|3', 'dukkan limits copied to the company');
  return next is((r ->> 'max_branches') || '|' || (r ->> 'max_terminals') || '|' || (r ->> 'max_users'), '1|1|3', 'result carries dukkan limits');
  return next is(jsonb_typeof(r -> 'max_users'), 'number', 'limits are JSON numbers');

  r := public.admin_subscription_activate(v_c, 'matjar', 1, 'n');
  return next is((select plan_code || '|' || max_branches || '|' || max_terminals || '|' || max_users from public.companies where id = v_c),
                 'matjar|3|5|10', 'matjar limits copied to the company');
  return next is((r ->> 'max_branches') || '|' || (r ->> 'max_terminals') || '|' || (r ->> 'max_users'), '3|5|10', 'result carries matjar limits');

  r := public.admin_subscription_activate(v_c, 'muassasa', 12, 'n');
  return next is((select plan_code || '|' || max_branches || '|' || coalesce(max_terminals::text, 'null') || '|' || coalesce(max_users::text, 'null')
                    from public.companies where id = v_c),
                 'muassasa|10|null|null', 'muassasa: NULL (unlimited) copied, not 0');
  return next is(jsonb_typeof(r -> 'max_terminals') || '|' || jsonb_typeof(r -> 'max_users'), 'null|null', 'result carries JSON null for unlimited');
  return next is((r ->> 'max_branches'), '10', 'result carries muassasa max_branches');

  -- audit: every plan change is an audited companies update carrying the new limits
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'companies' and record_id = v_c
                    and action = 'update' and new_data ->> 'plan_code' = 'matjar'
                    and (new_data ->> 'max_terminals')::int = 5 and (new_data ->> 'max_users')::int = 10), 1,
                 'matjar activation audited with its limits');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'companies' and record_id = v_c
                    and action = 'update' and new_data ->> 'plan_code' = 'muassasa'
                    and jsonb_typeof(new_data -> 'max_terminals') = 'null' and jsonb_typeof(new_data -> 'max_users') = 'null'), 1,
                 'muassasa activation audited with NULL limits');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'companies' and record_id = v_c
                    and action = 'update' and new_data ->> 'plan_code' = 'dukkan' and (old_data ->> 'max_users') is null), 1,
                 'dukkan activation audited with the previous (unlimited) limits in old_data');
  return next is((select count(*)::int from public.subscription_events where company_id = v_c and event = 'activated'), 3, 'three activation events');

  -- admin_company_list exposes the limits
  return next is((select jsonb_typeof(i -> 'max_terminals') || '|' || jsonb_typeof(i -> 'max_users')
                    from jsonb_array_elements(public.admin_company_list(jsonb_build_object('q', (select name from public.companies where id = v_c))) -> 'items') i
                   where (i ->> 'id')::uuid = v_c),
                 'null|null', 'admin_company_list returns max_terminals and max_users (JSON null for unlimited)');
end $$;

create or replace function tests.test_plan_limits_04_invite_limit()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('pl4o@x.test'); v_sus uuid := tests.create_user('pl4s@x.test');
  v_c uuid; v_c2 uuid; v_detail text; v_state text := 'none'; v_id uuid; i int;
begin
  v_c := tests.create_company_fixture(v_o);          -- owner = 1 seat
  update public.companies set max_users = 3 where id = v_c;
  perform tests.add_member(v_c, v_sus, 'cashier', array['B1'], 'suspended');   -- suspended does not count
  perform tests.set_claims(v_o);

  return next lives_ok(format($q$select public.member_invite(%L, 'pl4a@x.test', 'accountant', null)$q$, v_c), 'seat 2 of 3');
  return next lives_ok(format($q$select public.member_invite(%L, 'pl4b@x.test', 'accountant', null)$q$, v_c), 'seat 3 of 3');

  begin
    perform public.member_invite(v_c, 'pl4c@x.test', 'accountant', null);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'VALIDATION_FAILED|{"errors": [{"code": "limit", "field": "max_users"}]}',
                 'invite beyond max_users => VALIDATION_FAILED max_users');
  return next is((select count(*)::int from public.company_members where company_id = v_c and lower(invited_email) = 'pl4c@x.test'), 0,
                 'over-limit invite created nothing');
  return next throws_ok(format($q$select public.member_invite(%L, 'PL4A@x.test', 'accountant', null)$q$, v_c),
    'P0001', 'DUPLICATE', 'an open invite is still DUPLICATE (not a limit error) when the company is full');

  -- an expired invite frees its seat
  perform tests.as_postgres();
  update public.company_members set invite_expires_at = now() - interval '1 hour' where company_id = v_c and lower(invited_email) = 'pl4a@x.test';
  perform tests.set_claims(v_o);
  return next lives_ok(format($q$select public.member_invite(%L, 'pl4c@x.test', 'accountant', null)$q$, v_c), 'expired invite frees a seat');

  -- an unlimited company never hits the limit (more than the trial's 10)
  v_c2 := tests.create_company_fixture(v_o);          -- fixture: max_users NULL
  for i in 1..12 loop
    perform public.member_invite(v_c2, 'pl4u' || i || '@x.test', 'accountant', null);
  end loop;
  return next is((select count(*)::int from public.company_members where company_id = v_c2 and status = 'invited'), 12,
                 'unlimited company: 12 invites on top of the owner');
end $$;

create or replace function tests.test_plan_limits_05_expired_invite_reuse_not_double_counted()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('pl5o@x.test'); v_c uuid; v_first jsonb; v_again jsonb; v_old uuid;
  v_detail text; v_state text := 'none'; v_inv uuid;
begin
  v_c := tests.create_company_fixture(v_o);          -- owner = 1 seat
  update public.companies set max_users = 2 where id = v_c;
  perform tests.set_claims(v_o);

  v_first := public.member_invite(v_c, 'pl5x@x.test', 'accountant', null);    -- company now full (2 of 2)
  v_old := (v_first ->> 'member_id')::uuid;
  perform tests.as_postgres();
  update public.company_members set invite_expires_at = now() - interval '1 hour' where id = v_old;
  perform tests.set_claims(v_o);

  -- the expired row is not a seat; re-issuing it reuses the row and takes exactly one seat
  v_again := public.member_invite(v_c, 'pl5x@x.test', 'accountant', null);
  return next is((v_again ->> 'member_id')::uuid, v_old, 'expired invite re-issued on the same row at the limit');
  return next is((select count(*)::int from public.company_members where company_id = v_c and lower(invited_email) = 'pl5x@x.test'), 1, 'still one row');
  return next is((select count(*)::int from public.company_members where company_id = v_c and status in ('active', 'invited')
                    and (user_id is not null or invite_expires_at > now())), 2, 'exactly 2 seats used (owner + re-issued invite)');

  begin
    perform public.member_invite(v_c, 'pl5y@x.test', 'accountant', null);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'VALIDATION_FAILED|{"errors": [{"code": "limit", "field": "max_users"}]}',
                 'company is full after the re-issue: a different email is rejected');

  -- the reserved slot is honoured on accept (no extra check)
  perform tests.as_postgres();
  v_inv := tests.create_user('pl5x@x.test');
  update auth.users set email_confirmed_at = now() where id = v_inv;
  perform tests.set_claims_code(v_inv);
  perform public.member_accept_invite(v_again ->> 'invite_token');
  return next is((select status from public.company_members where id = v_old), 'active', 'accept works at the limit (slot reserved at invite time)');
end $$;

create or replace function tests.test_plan_limits_06_terminal_approve_limit()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('pl6o@x.test'); v_c uuid; v_c2 uuid; v_b1 uuid;
  v_t1 uuid; v_t2 uuid; v_t3 uuid; v_detail text; v_state text := 'none'; r jsonb; i int; v_t uuid;
begin
  v_c := tests.create_company_fixture(v_o);
  v_b1 := tests.branch_id(v_c, 'B1');
  update public.companies set max_terminals = 2 where id = v_c;
  perform tests.set_claims(v_o);

  -- pending terminals do not count: registering beyond the limit is allowed
  v_t1 := (public.terminal_register(v_c, v_b1, 'pl6-a', 'A') ->> 'id')::uuid;
  v_t2 := (public.terminal_register(v_c, v_b1, 'pl6-b', 'B') ->> 'id')::uuid;
  v_t3 := (public.terminal_register(v_c, v_b1, 'pl6-c', 'C') ->> 'id')::uuid;
  return next is((select count(*)::int from public.pos_terminals where company_id = v_c and status = 'pending'), 3, 'three pending registrations at max_terminals = 2');

  return next is(public.terminal_approve(v_c, v_t1) ->> 'status', 'active', 'first approval');
  return next is(public.terminal_approve(v_c, v_t2) ->> 'status', 'active', 'second approval (at the limit)');

  begin
    perform public.terminal_approve(v_c, v_t3);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'VALIDATION_FAILED|{"errors": [{"code": "limit", "field": "max_terminals"}]}',
                 'approve beyond max_terminals => VALIDATION_FAILED max_terminals');
  return next is((select status from public.pos_terminals where id = v_t3), 'pending', 'over-limit terminal stays pending');

  -- already active: approving again is a no-op even at the limit
  r := public.terminal_approve(v_c, v_t1);
  return next is(r ->> 'status', 'active', 'approving an already-active terminal at the limit stays a no-op');

  -- revoking frees a slot
  perform public.terminal_revoke(v_c, v_t2);
  return next is(public.terminal_approve(v_c, v_t3) ->> 'status', 'active', 'revoke frees a slot for the pending terminal');

  -- NULL = unlimited (muassasa)
  v_c2 := tests.create_company_fixture(v_o);          -- fixture: max_terminals NULL
  for i in 1..7 loop
    v_t := (public.terminal_register(v_c2, tests.branch_id(v_c2, 'B1'), 'pl6-u' || i, 'U' || i) ->> 'id')::uuid;
    perform public.terminal_approve(v_c2, v_t);
  end loop;
  return next is((select count(*)::int from public.pos_terminals where company_id = v_c2 and status = 'active'), 7,
                 'unlimited company: 7 active terminals (more than any capped plan below muassasa)');
end $$;

create or replace function tests.test_plan_limits_07_unlimited_after_muassasa_activation()
returns setof text language plpgsql as $$
declare
  v_adm uuid := tests.create_user('pl7a@x.test'); v_o uuid := tests.create_user('pl7o@x.test');
  v_c uuid; v_b1 uuid; v_t uuid; i int; v_detail text; v_state text := 'none';
begin
  insert into public.platform_admins (user_id) values (v_adm);
  v_c := tests.create_company_fixture(v_o);
  v_b1 := tests.branch_id(v_c, 'B1');

  -- dukkan: 1 terminal, 3 users enforced end to end through the activated limits
  perform tests.set_admin_claims(v_adm);
  perform public.admin_subscription_activate(v_c, 'dukkan', 1, 'n');
  perform tests.set_claims(v_o);
  v_t := (public.terminal_register(v_c, v_b1, 'pl7-a', 'A') ->> 'id')::uuid;
  perform public.terminal_approve(v_c, v_t);
  v_t := (public.terminal_register(v_c, v_b1, 'pl7-b', 'B') ->> 'id')::uuid;
  begin
    perform public.terminal_approve(v_c, v_t);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'VALIDATION_FAILED|{"errors": [{"code": "limit", "field": "max_terminals"}]}', 'dukkan allows one active terminal');

  -- dukkan: 3 users (owner + 2 invites), the next invite is refused
  perform public.member_invite(v_c, 'pl7d1@x.test', 'accountant', null);
  perform public.member_invite(v_c, 'pl7d2@x.test', 'accountant', null);
  v_state := 'none';
  begin
    perform public.member_invite(v_c, 'pl7d3@x.test', 'accountant', null);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    v_state := sqlerrm || '|' || v_detail;
  end;
  return next is(v_state, 'VALIDATION_FAILED|{"errors": [{"code": "limit", "field": "max_users"}]}', 'dukkan allows 3 users');

  -- upgrade to muassasa lifts both limits
  perform tests.set_admin_claims(v_adm);
  perform public.admin_subscription_activate(v_c, 'muassasa', 12, 'n');
  perform tests.set_claims(v_o);
  return next is(public.terminal_approve(v_c, v_t) ->> 'status', 'active', 'muassasa: second terminal approved after the upgrade');
  for i in 1..5 loop
    perform public.member_invite(v_c, 'pl7u' || i || '@x.test', 'accountant', null);
  end loop;
  return next is((select count(*)::int from public.company_members where company_id = v_c and status = 'invited'), 7,
                 'muassasa: invites beyond the dukkan limit of 3 users (2 from dukkan + 5 more)');
end $$;
