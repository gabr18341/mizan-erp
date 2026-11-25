-- Task 2: core tenancy tables, seeds and fixture helpers.

create or replace function tests.test_platform_core_01_tables_exist()
returns setof text language plpgsql as $$
begin
  return next is(
    (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind = 'r'
        and c.relname in ('companies','branches','warehouses','pos_terminals','company_members',
                          'member_branches','roles','role_permissions','company_role_overrides',
                          'platform_admins','profiles','plans','subscription_events')),
    13::bigint, 'all 13 platform tables exist');
  return next is(
    (select count(*) from pg_namespace where nspname in ('private', 'audit')), 2::bigint,
    'schemas private and audit exist');
  return next is(
    (select count(*) from pg_extension where extname in ('pgcrypto', 'pg_trgm', 'pg_stat_statements')),
    3::bigint, 'extensions installed');
end $$;

create or replace function tests.test_platform_core_02_roles_seed()
returns setof text language plpgsql as $$
begin
  return next is(
    (select string_agg(code, ',' order by code) from public.roles),
    'accountant,branch_manager,cashier,external_accountant,hr,owner,storekeeper',
    'seven roles seeded');
  return next is(
    (select count(*) from public.role_permissions where role_code = 'owner'),
    (select count(distinct permission) from public.role_permissions),
    'owner holds every permission');
  return next is(
    (select string_agg(role_code, ',' order by role_code) from public.role_permissions
      where permission = 'terminals.manage'),
    'branch_manager,owner', 'terminals.manage: owner and branch_manager only');
  return next is(
    (select count(*) from public.role_permissions
      where role_code = 'cashier' and permission <> 'pos.use'),
    0::bigint, 'cashier is POS-only');
  return next is(
    (select count(*) from public.role_permissions
      where role_code in ('cashier', 'storekeeper', 'hr')
        and permission in ('inventory.cost.view', 'reports.profit.view')),
    0::bigint, 'cashier/storekeeper/hr never see cost or profit');
  return next is(
    (select count(*) from public.role_permissions where role_code <> 'owner' and permission in
       ('settings.manage', 'members.manage')),
    0::bigint, 'settings.manage and members.manage are owner-only');
  return next is(
    (select count(distinct permission) from public.role_permissions where permission in
      ('settings.manage','members.manage','pos.use','rates.manage','audit.view','sales.invoice.post',
       'inventory.cost.view','reports.profit.view','hr.payroll.view','pos.price.override',
       'sales.discount.approve','accounting.period.close')),
    12::bigint, 'permission catalogue contains the sampled TRD 03 keys');
end $$;

create or replace function tests.test_platform_core_03_constraints()
returns setof text language plpgsql as $$
declare
  v_user uuid := tests.create_user('c@example.com');
  v_company uuid := tests.create_company_fixture(v_user, 2);
begin
  return next throws_ok(
    $q$insert into public.companies (name, status) values ('x', 'bogus')$q$,
    '23514', null, 'companies.status check rejects unknown status');
  return next throws_ok(
    $q$insert into public.companies (name, base_currency) values ('x', 'USD')$q$,
    '23514', null, 'base currency is fixed to SDG');
  return next is(
    (select timezone || '/' || base_currency || '/' || status from public.companies where id = v_company),
    'Africa/Khartoum/SDG/trial', 'company defaults: timezone, base currency, status');
  return next throws_ok(
    format($q$insert into public.branches (company_id, code, name_ar) values (%L, 'B1', 'x')$q$, v_company),
    '23505', null, 'branch code unique per company');
  return next throws_ok(
    format($q$insert into public.warehouses (company_id, branch_id, code, name_ar, kind)
              values (%L, null, 'T2', 'x', 'transit')$q$, v_company),
    '23505', null, 'only one transit warehouse per company');
  return next throws_ok(
    format($q$insert into public.warehouses (company_id, branch_id, code, name_ar, kind)
              values (%L, null, 'N1', 'x', 'normal')$q$, v_company),
    '23514', null, 'normal warehouse needs a branch');
  return next throws_ok(
    format($q$insert into public.company_members (company_id, role, status) values (%L, 'cashier', 'invited')$q$,
           v_company),
    '23514', null, 'member needs a user or an invited email');
  return next lives_ok(
    format($q$insert into public.company_members (company_id, role, status, invited_email)
              values (%L, 'cashier', 'invited', 'new@example.com')$q$, v_company),
    'invited member may have no user yet');
  return next throws_ok(
    format($q$insert into public.pos_terminals (company_id, branch_id, code, name, status)
              values (%L, (select id from public.branches where company_id = %L and code = 'B1'),
                      'KH1', 'x', 'bogus')$q$, v_company, v_company),
    '23514', null, 'terminal status check');
end $$;

create or replace function tests.test_platform_core_04_fixture()
returns setof text language plpgsql as $$
declare
  v_user uuid := tests.create_user('f@example.com');
  v_company uuid := tests.create_company_fixture(v_user);
begin
  return next is((select count(*) from public.branches where company_id = v_company), 2::bigint, 'two branches');
  return next is(
    (select string_agg(code, ',' order by code) from public.branches where company_id = v_company),
    'B1,B2', 'branch codes B1,B2');
  return next is(
    (select count(*) from public.warehouses where company_id = v_company and kind = 'normal'),
    2::bigint, 'one normal warehouse per branch');
  return next is(
    (select count(*) from public.warehouses where company_id = v_company and kind = 'transit'),
    1::bigint, 'one transit warehouse');
  return next is(
    (select role || '/' || status || '/' || all_branches::text from public.company_members
      where company_id = v_company and user_id = v_user),
    'owner/active/true', 'active owner with all branches');
  return next is(
    (select count(*) from public.profiles where user_id = v_user), 1::bigint, 'create_user adds a profile');
  perform tests.as_user(v_user);
  return next is(auth.uid(), v_user, 'as_user sets auth.uid()');
  return next is(current_user::text, 'authenticated', 'as_user switches role');
  perform tests.as_anon();
  return next is(current_user::text, 'anon', 'as_anon switches role');
  perform tests.as_postgres();
  return next isnt(current_user::text, 'authenticated', 'as_postgres resets role');
end $$;

create or replace function tests.test_platform_core_05_grants()
returns setof text language plpgsql as $$
begin
  return next is(
    (select count(*) from information_schema.role_table_grants
      where table_schema = 'public' and grantee in ('anon', 'authenticated')
        and privilege_type in ('INSERT', 'UPDATE', 'DELETE')),
    0::bigint, 'no direct write grants on public tables for anon/authenticated');
  return next is(
    (select count(*) from information_schema.role_table_grants
      where table_schema = 'public' and grantee = 'anon'),
    0::bigint, 'anon has no table privileges in public');
  return next ok(
    not has_schema_privilege('authenticated', 'private', 'usage')
    and not has_schema_privilege('anon', 'audit', 'usage')
    and not has_schema_privilege('authenticated', 'audit', 'usage'),
    'private and audit are closed to API roles');
end $$;
