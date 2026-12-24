-- Final review I1: every write RPC of Tasks 7-9 (a) writes at least one audit.log row for the company and
-- leaks no secret, (b) is rejected with SUBSCRIPTION_READ_ONLY on a read_only company, except the
-- deliberate exemptions named in test_write_coverage_05. Tests run as postgres; identity via tests.set_claims.

-- ------------------------------------------------------------------ audit, company-scoped RPCs (table-driven)
create or replace function tests.test_write_coverage_01_audit_company_rpcs()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('wc01o@x.test'); v_m2u uuid := tests.create_user('wc01m@x.test');
  v_c uuid; v_b1 uuid; v_m2 uuid; v_t uuid; v_case text[]; v_before bigint; v_n int;
  v_cases text[][];
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  perform tests.give_chart(v_c);                        -- T002: branch_upsert gives every new branch a cash box
  v_m2 := tests.add_member(v_c, v_m2u, 'storekeeper', null);
  perform tests.set_claims(v_o);
  v_t := (public.terminal_register(v_c, v_b1, 'wc01-setup', 'Setup') ->> 'id')::uuid;

  v_cases := array[
    ['company_update_settings', format($q$select public.company_update_settings(%L, '{"print_lang":"en"}'::jsonb)$q$, v_c)],
    ['branch_upsert', format($q$select public.branch_upsert(%L, '{"code":"WC9","name_ar":"x"}'::jsonb)$q$, v_c)],
    ['warehouse_upsert', format($q$select public.warehouse_upsert(%L, jsonb_build_object('branch_id', %L, 'code', 'WCW', 'name_ar', 'x'))$q$, v_c, v_b1)],
    ['member_invite', format($q$select public.member_invite(%L, 'wc01inv@x.test', 'cashier', array[%L]::uuid[])$q$, v_c, v_b1)],
    ['member_update', format($q$select public.member_update(%L, %L, '{"role":"accountant"}'::jsonb)$q$, v_c, v_m2)],
    ['member_suspend', format($q$select public.member_suspend(%L, %L)$q$, v_c, v_m2)],
    ['role_override_set', format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', true)$q$, v_c)],
    ['terminal_register', format($q$select public.terminal_register(%L, %L, 'wc01-fp', 'WC')$q$, v_c, v_b1)],
    ['terminal_approve', format($q$select public.terminal_approve(%L, %L)$q$, v_c, v_t)],
    ['terminal_revoke', format($q$select public.terminal_revoke(%L, %L)$q$, v_c, v_t)]
  ];

  foreach v_case slice 1 in array v_cases loop
    select coalesce(max(id), 0) into v_before from audit.log;
    execute v_case[2];
    select count(*)::int into v_n from audit.log where id > v_before and company_id = v_c;
    return next cmp_ok(v_n, '>=', 1, v_case[1] || ' writes at least one audit.log row for the company');
  end loop;

  return next is((select count(*)::int from audit.log where company_id = v_c
                   and (coalesce(old_data::text, '') || coalesce(new_data::text, '')) ~ '(pin_hash|invite_token_hash|\$2[abxy]?\$)'),
                 0, 'no company-scoped write RPC leaks pin_hash, invite_token_hash or a bcrypt string into audit.log');
end $$;

-- ------------------------------------------------------------------ audit, accept invite and set pin
create or replace function tests.test_write_coverage_02_audit_accept_invite_and_set_pin()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('wc02o@x.test'); v_u uuid := tests.create_user('wc02u@x.test');
  v_c uuid; v_b1 uuid; r jsonb; v_tok text; v_before bigint; v_row audit.log%rowtype; v_all text;
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  update auth.users set email_confirmed_at = now() where id = v_u;
  perform tests.set_claims(v_o);
  r := public.member_invite(v_c, 'wc02u@x.test', 'accountant', null);
  v_tok := r ->> 'invite_token';

  perform tests.set_claims_code(v_u);
  select coalesce(max(id), 0) into v_before from audit.log;
  perform public.member_accept_invite(v_tok);
  return next cmp_ok((select count(*)::int from audit.log where id > v_before and company_id = v_c), '>=', 1,
    'member_accept_invite writes at least one audit.log row for the company');

  -- member_set_pin: the explicit pin_set event, carrying no data
  select coalesce(max(id), 0) into v_before from audit.log;
  perform public.member_set_pin(v_c, '2468');
  select * into v_row from audit.log where id > v_before and company_id = v_c and action = 'pin_set' order by id desc limit 1;
  return next ok(v_row.id is not null, 'member_set_pin writes an explicit pin_set audit event');
  return next is(v_row.table_name, 'company_members', 'pin_set event targets company_members');
  return next is(v_row.record_id, (select id from public.company_members where company_id = v_c and user_id = v_u),
    'pin_set event record_id = the caller member id');
  return next is(v_row.user_id, v_u, 'pin_set event is attributed to the caller');
  return next ok(v_row.old_data is null and coalesce(v_row.new_data, '{}'::jsonb) = '{}'::jsonb, 'pin_set event carries no data');

  select string_agg(coalesce(l.old_data::text, '') || coalesce(l.new_data::text, ''), ' ') into v_all
    from audit.log l where l.company_id = v_c;
  return next ok(v_all !~ '(pin_hash|invite_token_hash|\$2[abxy]?\$)' and position(v_tok in v_all) = 0
                 and position(encode(extensions.digest(v_tok, 'sha256'), 'hex') in v_all) = 0,
    'accept and set_pin rows leak no pin_hash, invite_token_hash, bcrypt string, token or token hash');
end $$;

-- ------------------------------------------------------------------ audit, platform-admin RPCs
create or replace function tests.test_write_coverage_03_audit_admin_rpcs()
returns setof text language plpgsql as $$
declare
  v_adm uuid := tests.create_user('wc03a@x.test'); v_o uuid := tests.create_user('wc03o@x.test');
  v_c uuid; v_case text[]; v_before bigint; v_n int; v_cases text[][];
begin
  insert into public.platform_admins (user_id) values (v_adm);
  insert into public.plans (code, name, max_branches) values ('wc3-pro', 'Pro', 7);
  v_c := tests.create_company_fixture(v_o);
  v_cases := array[
    ['admin_subscription_activate', format($q$select public.admin_subscription_activate(%L, 'wc3-pro', 3, 'wc note')$q$, v_c)],
    ['admin_subscription_extend', format($q$select public.admin_subscription_extend(%L, 2, 'wc ext')$q$, v_c)],
    ['admin_company_suspend', format($q$select public.admin_company_suspend(%L, 'wc reason')$q$, v_c)]
  ];
  perform tests.set_admin_claims(v_adm);
  foreach v_case slice 1 in array v_cases loop
    select coalesce(max(id), 0) into v_before from audit.log;
    execute v_case[2];
    select count(*)::int into v_n from audit.log where id > v_before and company_id = v_c;
    return next cmp_ok(v_n, '>=', 1, v_case[1] || ' writes at least one audit.log row for the company');
  end loop;
  return next is((select count(*)::int from audit.log where company_id = v_c
                   and (coalesce(old_data::text, '') || coalesce(new_data::text, '')) ~ '(pin_hash|invite_token_hash|\$2[abxy]?\$)'),
                 0, 'admin RPCs leak no secrets into audit.log');
end $$;

-- ------------------------------------------------------------------ read-only rejects every company-member write
create or replace function tests.test_write_coverage_04_read_only_rejects_writes()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('wc04o@x.test'); v_m2u uuid := tests.create_user('wc04m@x.test');
  v_c uuid; v_b1 uuid; v_m2 uuid; v_t uuid; v_case text[]; v_cases text[][];
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  v_m2 := tests.add_member(v_c, v_m2u, 'storekeeper', null);
  perform tests.set_claims(v_o);
  v_t := (public.terminal_register(v_c, v_b1, 'wc04-setup', 'Setup') ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = v_c;
  perform tests.set_claims(v_o);

  v_cases := array[
    ['company_update_settings', format($q$select public.company_update_settings(%L, '{"print_lang":"en"}'::jsonb)$q$, v_c)],
    ['branch_upsert', format($q$select public.branch_upsert(%L, '{"code":"WC9","name_ar":"x"}'::jsonb)$q$, v_c)],
    ['warehouse_upsert', format($q$select public.warehouse_upsert(%L, jsonb_build_object('branch_id', %L, 'code', 'WCW', 'name_ar', 'x'))$q$, v_c, v_b1)],
    ['member_invite', format($q$select public.member_invite(%L, 'wc04inv@x.test', 'cashier', array[%L]::uuid[])$q$, v_c, v_b1)],
    ['member_set_pin (authorize with p_write default true; not exempt)', format($q$select public.member_set_pin(%L, '2468')$q$, v_c)],
    ['member_update', format($q$select public.member_update(%L, %L, '{"role":"accountant"}'::jsonb)$q$, v_c, v_m2)],
    ['member_suspend', format($q$select public.member_suspend(%L, %L)$q$, v_c, v_m2)],
    ['role_override_set', format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', true)$q$, v_c)],
    ['terminal_register', format($q$select public.terminal_register(%L, %L, 'wc04-fp', 'WC')$q$, v_c, v_b1)],
    ['terminal_approve', format($q$select public.terminal_approve(%L, %L)$q$, v_c, v_t)]
  ];
  foreach v_case slice 1 in array v_cases loop
    return next throws_ok(v_case[2], 'P0001', 'SUBSCRIPTION_READ_ONLY', v_case[1] || ' on a read_only company => SUBSCRIPTION_READ_ONLY');
  end loop;
end $$;

-- ------------------------------------------------------------------ read-only exemptions (deliberate)
create or replace function tests.test_write_coverage_05_read_only_exemptions()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('wc05o@x.test'); v_u uuid := tests.create_user('wc05u@x.test');
  v_adm uuid := tests.create_user('wc05a@x.test');
  v_c uuid; v_b1 uuid; v_t uuid; v_tok text;
begin
  v_c := tests.create_company_fixture(v_o); v_b1 := tests.branch_id(v_c, 'B1');
  update auth.users set email_confirmed_at = now() where id = v_u;
  insert into public.platform_admins (user_id) values (v_adm);
  perform tests.set_claims(v_o);
  v_t := (public.terminal_register(v_c, v_b1, 'wc05-setup', 'Setup') ->> 'id')::uuid;
  v_tok := public.member_invite(v_c, 'wc05u@x.test', 'accountant', null) ->> 'invite_token';
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = v_c;

  perform tests.set_claims(v_o);
  return next is(public.terminal_revoke(v_c, v_t) ->> 'status', 'revoked',
    'EXEMPT terminal_revoke: owner ruling, a lost device can be revoked on a read_only company');
  return next lives_ok(format($q$select public.approval_request(%L, %L, '0000', 'pos.price.override')$q$, v_c,
      (select id from public.company_members where company_id = v_c and user_id = v_o)),
    'EXEMPT approval_request: authorize(p_write false), it only issues tokens and never raises on a bad PIN');
  return next lives_ok(format($q$select public.approval_request_v2(%L, %L, '0000', 'pos.price.override', jsonb_build_object('type', 'stock_transfer', 'id', gen_random_uuid()))$q$, v_c,
      (select id from public.company_members where company_id = v_c and user_id = v_o)),
    'EXEMPT approval_request_v2: the same (authorize(p_write false)), a token is not a write of the company');

  perform tests.set_claims_code(v_u);
  return next lives_ok(format($q$select public.member_accept_invite(%L)$q$, v_tok),
    'EXEMPT member_accept_invite: the caller is not yet a member, it does not call authorize and ignores company status');

  perform tests.set_admin_claims(v_adm);
  return next lives_ok(format($q$select public.admin_company_suspend(%L, 'wc')$q$, v_c),
    'EXEMPT admin_company_suspend: platform-admin write, not a company-member write');
  perform tests.as_postgres();
  insert into public.plans (code, name, max_branches) values ('wc5-pro', 'Pro', 3);
  perform tests.set_admin_claims(v_adm);
  return next lives_ok(format($q$select public.admin_subscription_activate(%L, 'wc5-pro', 1, null)$q$, v_c),
    'EXEMPT admin_subscription_activate: platform-admin write, works on a non-active company');
  -- extend needs a plan on the company, so it runs after activate
  return next lives_ok(format($q$select public.admin_subscription_extend(%L, 1, null)$q$, v_c),
    'EXEMPT admin_subscription_extend: platform-admin write, works on a non-active company');
end $$;
