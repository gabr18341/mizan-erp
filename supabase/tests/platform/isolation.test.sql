-- Task 4: RLS policies and tenant isolation on every public platform table.
-- Queries run as the API roles (tests.as_user / as_anon); results are captured into variables
-- and the role is reset to postgres before pgTAP assertions, so pgTAP never runs as an API role.
-- Statements expected to fail are run in an inner block and only their SQLSTATE is kept.

-- Seeds one row of tenant data that is not created by the fixture, as postgres.
create or replace function tests.iso_seed(p_company uuid, p_user uuid)
returns void language plpgsql as $$
begin
  insert into public.pos_terminals (company_id, branch_id, code, name)
  select p_company, b.id, 'T-' || b.code, 'Terminal ' || b.code
    from public.branches b where b.company_id = p_company;
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (p_company, 'cashier', 'inventory.count', true);
  insert into public.subscription_events (company_id, event, payment_note)
  values (p_company, 'note', 'seed');
end $$;

create or replace function tests.test_isolation_01_user_a_sees_nothing_of_b()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('iso1a@x.test'); v_b uuid := tests.create_user('iso1b@x.test');
  v_ca uuid; v_cb uuid; v_t text; v_n bigint;
  v_own jsonb := '{}'; v_other jsonb := '{}';
begin
  v_ca := tests.create_company_fixture(v_a); v_cb := tests.create_company_fixture(v_b);
  perform tests.iso_seed(v_ca, v_a); perform tests.iso_seed(v_cb, v_b);
  perform tests.add_member(v_ca, tests.create_user('iso1c@x.test'), 'cashier', array['B1']);
  perform tests.add_member(v_cb, tests.create_user('iso1d@x.test'), 'cashier', array['B1']);
  perform tests.as_user(v_a);
  foreach v_t in array array['branches', 'warehouses', 'pos_terminals', 'company_members',
      'member_branches', 'company_role_overrides', 'subscription_events'] loop
    execute format('select count(*) from public.%I where company_id = %L', v_t, v_cb) into v_n;
    v_other := v_other || jsonb_build_object(v_t, v_n);
    execute format('select count(*) from public.%I where company_id = %L', v_t, v_ca) into v_n;
    v_own := v_own || jsonb_build_object(v_t, v_n);
  end loop;
  select count(*) into v_n from public.companies where id = v_cb;
  v_other := v_other || jsonb_build_object('companies', v_n);
  select count(*) into v_n from public.companies where id = v_ca;
  v_own := v_own || jsonb_build_object('companies', v_n);
  select count(*) into v_n from public.profiles where user_id = v_b;
  v_other := v_other || jsonb_build_object('profiles', v_n);
  select count(*) into v_n from public.profiles;
  v_own := v_own || jsonb_build_object('profiles', v_n);
  perform tests.as_postgres();

  for v_t in select jsonb_object_keys(v_other) loop
    return next is((v_other ->> v_t)::bigint, 0::bigint, 'A sees 0 rows of B in ' || v_t);
  end loop;
  -- positive controls: A does see its own tenant data
  return next is((v_own ->> 'companies')::bigint, 1::bigint, 'A sees own company');
  return next is((v_own ->> 'branches')::bigint, 2::bigint, 'A sees own 2 branches');
  return next is((v_own ->> 'warehouses')::bigint, 3::bigint, 'A sees own 2 warehouses + transit');
  return next is((v_own ->> 'pos_terminals')::bigint, 2::bigint, 'A sees own terminals');
  return next is((v_own ->> 'company_members')::bigint, 2::bigint, 'A sees own members');
  return next is((v_own ->> 'member_branches')::bigint, 1::bigint, 'A sees own member_branches');
  return next is((v_own ->> 'company_role_overrides')::bigint, 1::bigint, 'owner A sees own overrides');
  return next is((v_own ->> 'subscription_events')::bigint, 1::bigint, 'owner A sees own subscription events');
  return next is((v_own ->> 'profiles')::bigint, 1::bigint, 'A sees exactly own profile');
end $$;

create or replace function tests.test_isolation_02_anon_has_no_access()
returns setof text language plpgsql as $$
declare
  v_t text; v_state text; v_bad text := '';
begin
  perform tests.as_anon();
  foreach v_t in array array['plans', 'companies', 'branches', 'warehouses', 'roles', 'role_permissions',
      'company_members', 'member_branches', 'company_role_overrides', 'pos_terminals',
      'platform_admins', 'profiles', 'subscription_events'] loop
    v_state := null;
    begin
      execute format('select count(*) from public.%I', v_t);
    exception when others then v_state := sqlstate;
    end;
    if v_state is distinct from '42501' then v_bad := v_bad || v_t || '(' || coalesce(v_state, 'ok') || ') '; end if;
  end loop;
  perform tests.as_postgres();
  return next is(v_bad, '', 'anon select on every public table => 42501');
end $$;

create or replace function tests.test_isolation_03_direct_writes_denied()
returns setof text language plpgsql as $$
declare
  v_a uuid := tests.create_user('iso3a@x.test');
  v_c uuid; v_t text; v_col text; v_state text; v_bad text := ''; v_sql text;
  v_map jsonb := '{"plans":"name","companies":"name","branches":"name_ar","warehouses":"name_ar",
    "roles":"name_en","role_permissions":"permission","company_members":"status",
    "member_branches":"created_at","company_role_overrides":"granted","pos_terminals":"name",
    "platform_admins":"created_at","profiles":"full_name","subscription_events":"payment_note"}';
begin
  v_c := tests.create_company_fixture(v_a);
  perform tests.as_user(v_a);
  for v_t, v_col in select key, value from jsonb_each_text(v_map) loop
    foreach v_sql in array array[
      format('insert into public.%I default values', v_t),
      format('update public.%I set %I = %I', v_t, v_col, v_col),
      format('delete from public.%I', v_t),
      format('truncate public.%I', v_t)] loop
      v_state := null;
      begin
        execute v_sql;
      exception when others then v_state := sqlstate;
      end;
      if v_state is distinct from '42501' then
        v_bad := v_bad || split_part(v_sql, ' ', 1) || ' ' || v_t || '(' || coalesce(v_state, 'ok') || ') ';
      end if;
    end loop;
  end loop;
  perform tests.as_postgres();
  return next is(v_bad, '', 'authenticated insert/update/delete/truncate on every public table => 42501');
  return next is((select count(*) from public.branches where company_id = v_c), 2::bigint,
    'no rows were changed by the denied writes');
end $$;

create or replace function tests.test_isolation_04_cashier_scoped_to_b1()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('iso4o@x.test'); v_u uuid := tests.create_user('iso4u@x.test');
  v_c uuid; v_terms text[]; v_wh text[]; v_br text[];
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.iso_seed(v_c, v_o);
  perform tests.add_member(v_c, v_u, 'cashier', array['B1']);
  perform tests.as_user(v_u);
  select coalesce(array_agg(code order by code collate "C"), '{}') into v_terms from public.pos_terminals;
  select coalesce(array_agg(code order by code collate "C"), '{}') into v_wh from public.warehouses;
  select coalesce(array_agg(code order by code collate "C"), '{}') into v_br from public.branches;
  perform tests.as_postgres();
  return next is(v_terms, array['T-B1'], 'cashier of B1 sees B1 terminal only (not B2)');
  return next is(v_wh, array['TRANSIT', 'W1'], 'cashier of B1 sees W1 and the transit warehouse, not W2');
  return next is(v_br, array['B1'], 'cashier of B1 sees only branch B1');
end $$;

create or replace function tests.test_isolation_05_suspended_member_sees_nothing()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('iso5o@x.test'); v_u uuid := tests.create_user('iso5u@x.test');
  v_i uuid := tests.create_user('iso5i@x.test');
  v_c uuid; v_t text; v_n bigint; v_bad text := ''; v_who uuid; v_label text;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.iso_seed(v_c, v_o);
  perform tests.add_member(v_c, v_u, 'cashier', array['B1'], 'suspended');
  perform tests.add_member(v_c, v_i, 'cashier', array['B1'], 'invited');  -- invited, user_id already set
  foreach v_who in array array[v_u, v_i] loop
    v_label := case when v_who = v_u then 'suspended' else 'invited' end;
    perform tests.as_user(v_who);
    foreach v_t in array array['branches', 'warehouses', 'pos_terminals', 'company_members',
        'member_branches', 'company_role_overrides', 'subscription_events'] loop
      execute format('select count(*) from public.%I where company_id = %L', v_t, v_c) into v_n;
      if v_n <> 0 then v_bad := v_bad || v_label || ':' || v_t || '=' || v_n || ' '; end if;
    end loop;
    select count(*) into v_n from public.companies where id = v_c;
    if v_n <> 0 then v_bad := v_bad || v_label || ':companies=' || v_n || ' '; end if;
    perform tests.as_postgres();
  end loop;
  return next is(v_bad, '', 'suspended and invited members see nothing of the company');
end $$;

create or replace function tests.test_isolation_06_pin_columns_hidden()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('iso6o@x.test'); v_c uuid; v_col text; v_state text; v_bad text := '';
  v_role text;
begin
  v_c := tests.create_company_fixture(v_o);
  update public.company_members set pin_hash = 'secret' where company_id = v_c;
  perform tests.as_user(v_o);
  foreach v_col in array array['pin_hash', 'pin_failed_count', 'pin_locked_until', 'pos_pin_hash', 'pos_pin_failed_count', 'pos_pin_locked_until', '*'] loop   -- pos_pin_hash: fix wave 2 (E2-C3)
    v_state := null;
    begin
      execute format('select %s from public.company_members', v_col);
    exception when others then v_state := sqlstate;
    end;
    if v_state is distinct from '42501' then v_bad := v_bad || v_col || '(' || coalesce(v_state, 'ok') || ') '; end if;
  end loop;
  select role into v_role from public.company_members where company_id = v_c and user_id = v_o;
  perform tests.as_postgres();
  return next is(v_bad, '', 'pin_hash, pin_failed_count, pin_locked_until, pos_pin_hash and select * => 42501');
  return next is(v_role, 'owner', 'select id, role ... on company_members works');
  return next is(
    (select string_agg(column_name, ',' order by column_name collate "C") from information_schema.column_privileges
      where table_schema = 'public' and table_name = 'company_members'
        and grantee = 'authenticated' and privilege_type = 'SELECT'),
    'all_branches,company_id,created_at,created_by,id,invited_email,role,status,updated_at,updated_by,user_id',
    'authenticated has column select on every column except the PIN secrets');
end $$;

create or replace function tests.test_isolation_07_reference_profiles_admins_and_sensitive()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('iso7o@x.test'); v_u uuid := tests.create_user('iso7u@x.test');
  v_x uuid := tests.create_user('iso7x@x.test');
  v_c uuid; v_plans bigint; v_roles bigint; v_rp bigint; v_admins bigint; v_profiles bigint;
  v_ov bigint; v_se bigint; v_mb bigint; v_mem bigint; v_state text;
begin
  v_c := tests.create_company_fixture(v_o);
  perform tests.iso_seed(v_c, v_o);
  insert into public.plans (code, name, max_branches) values ('iso_plan', 'Iso', 3);
  insert into public.platform_admins (user_id) values (v_x);
  perform tests.add_member(v_c, v_u, 'cashier', array['B1']);
  -- platform admin sees no platform_admins row either (no policy at all)
  perform tests.as_user(v_x);
  begin
    select count(*) into v_admins from public.platform_admins;
  exception when others then v_state := sqlstate;
  end;
  perform tests.as_postgres();
  return next is(v_state, '42501', 'platform_admins: select denied (42501) even for a platform admin');

  perform tests.as_user(v_u);  -- cashier
  select count(*) into v_plans from public.plans where code = 'iso_plan';
  select count(*) into v_roles from public.roles;
  select count(*) into v_rp from public.role_permissions;
  select count(*) into v_profiles from public.profiles;
  select count(*) into v_ov from public.company_role_overrides;
  select count(*) into v_se from public.subscription_events;
  select count(*) into v_mb from public.member_branches;
  select count(*) into v_mem from public.company_members;
  perform tests.as_postgres();
  return next is(v_plans, 1::bigint, 'authenticated sees plans');
  return next is(v_roles, 7::bigint, 'authenticated sees all roles');
  return next ok(v_rp > 0, 'authenticated sees role_permissions');
  return next is(v_profiles, 1::bigint, 'profiles: own row only');
  return next is(v_ov, 0::bigint, 'cashier lacks settings.manage => no company_role_overrides');
  return next is(v_se, 0::bigint, 'cashier lacks settings.manage => no subscription_events');
  return next is(v_mb, 1::bigint, 'any member sees member_branches of the company');
  return next is(v_mem, 2::bigint, 'any member sees the company members list');
end $$;

create or replace function tests.test_isolation_08_policy_and_grant_shape()
returns setof text language plpgsql as $$
begin
  -- generic shape checks (select-only policies, select policy + grant per table, no write grants)
  -- live in 000_invariants 09-11.
  return next is(
    (select coalesce(string_agg(c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and c.relname <> 'platform_admins'
        and (select count(*) from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and p.permissive = 'PERMISSIVE') <> 1),
    '', 'exactly one permissive policy per public table (platform_admins excepted; the restrictive mfa_aal2 of 20270121000008 is not counted)');
  return next is(
    (select count(*) from pg_policies where schemaname = 'public' and tablename = 'platform_admins' and permissive = 'PERMISSIVE'),
    0::bigint, 'platform_admins has no permissive policy (nothing can grant a read of it)');
  -- Task 6: private.check_request is deliberately executable by API roles; everything else is not (T003 CC: the journal policies call entry_cost_restricted).
  return next is(
    (select coalesce(string_agg(p.proname, ', ' order by p.proname collate "C"), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'private' and p.proname <> 'check_request'
        and has_function_privilege('authenticated', p.oid, 'execute')),
    'can_access_branch, entry_cost_restricted, has_permission, hr_cash_hidden_ids, is_member, is_platform_admin, mfa_satisfied, opening_cost_restricted, session_live',
    'authenticated may execute exactly the nine RLS helpers in private (besides check_request; T003 Task CC added entry_cost_restricted and opening_cost_restricted; T005 8b hr_cash_hidden_ids; T005 10b is_platform_admin; 20270121000008 mfa_satisfied; 20270124000008 session_live)');
  return next is(
    (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'private' and p.proname <> 'check_request'
        and has_function_privilege('anon', p.oid, 'execute')),
    0::bigint, 'anon may execute nothing in private except check_request');
  return next is(
    (select count(*) from information_schema.role_table_grants
      where table_schema = 'private' and grantee in ('anon', 'authenticated', 'public')),
    0::bigint, 'no table grants in private for API roles (approval_tokens)');
end $$;

create or replace function tests.test_isolation_09_policy_columns_indexed()
returns setof text language plpgsql as $$
declare
  v_missing text := '';
  v_pair record;
begin
  -- (table, column, whether it must lead an index) for every column a policy filters on
  for v_pair in select * from (values
      ('companies', 'id'), ('branches', 'company_id'), ('branches', 'id'),
      ('warehouses', 'company_id'), ('pos_terminals', 'company_id'),
      ('company_members', 'company_id'), ('company_members', 'user_id'),
      ('member_branches', 'company_id'), ('member_branches', 'member_id'),
      ('company_role_overrides', 'company_id'), ('subscription_events', 'company_id'),
      ('profiles', 'user_id')) as t(tbl, col) loop
    if not exists (
        select 1 from pg_index i join pg_class c on c.oid = i.indrelid
          join pg_namespace n on n.oid = c.relnamespace
          join pg_attribute a on a.attrelid = c.oid and a.attnum = i.indkey[0]
         where n.nspname = 'public' and c.relname = v_pair.tbl and a.attname = v_pair.col
           and i.indpred is null) then
      v_missing := v_missing || v_pair.tbl || '.' || v_pair.col || ' ';
    end if;
  end loop;
  return next is(v_missing, '', 'every column used in a policy leads an index');
  return next ok(exists (select 1 from pg_indexes where schemaname = 'public'
                          and indexname = 'warehouses_company_branch_idx'), 'warehouses (company_id, branch_id) indexed');
  return next ok(exists (select 1 from pg_indexes where schemaname = 'public'
                          and indexname = 'pos_terminals_company_branch_idx'), 'pos_terminals (company_id, branch_id) indexed');
end $$;
