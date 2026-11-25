-- Test helpers (schema `tests`). Loaded by scripts/db-test-bundle.mjs only; never a migration.
-- Helpers are NOT test_-prefixed so runtests() ignores them.

grant usage on schema tests to anon, authenticated;

create or replace function tests.create_user(p_email text)
returns uuid
language plpgsql
as $$
declare
  v_id uuid := gen_random_uuid();
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
          p_email, now(), now());
  insert into public.profiles (user_id, full_name)
  values (v_id, split_part(p_email, '@', 1))
  on conflict (user_id) do nothing;
  return v_id;
end $$;

create or replace function tests.as_user(p_user uuid)
returns void
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user::text, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

create or replace function tests.as_anon()
returns void
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'anon')::text, true);
  perform set_config('role', 'anon', true);
end $$;

create or replace function tests.as_postgres()
returns void
language plpgsql
as $$
begin
  reset role;
  perform set_config('request.jwt.claims', '', true);
end $$;

-- Creates (as postgres, bypassing RPCs) a trial company with p_branches branches
-- (codes B1, B2, ...), one normal warehouse per branch (W1, W2, ...; default for sales),
-- one company-level transit warehouse (TRANSIT) and an active owner member (all_branches).
create or replace function tests.create_company_fixture(p_owner uuid, p_branches int default 2)
returns uuid
language plpgsql
as $$
declare
  v_company uuid := gen_random_uuid();
  v_branch uuid;
  i int;
begin
  insert into public.companies (id, name, status, trial_ends_at, max_branches)
  values (v_company, 'Fixture ' || left(v_company::text, 8), 'trial',
          now() + interval '14 days', greatest(p_branches, 5));

  for i in 1..p_branches loop
    v_branch := gen_random_uuid();
    insert into public.branches (id, company_id, code, name_ar)
    values (v_branch, v_company, 'B' || i, 'فرع ' || i);
    insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales)
    values (v_company, v_branch, 'W' || i, 'مخزن ' || i, 'normal', true);
  end loop;

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind)
  values (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit');

  insert into public.company_members (company_id, user_id, role, all_branches, status)
  values (v_company, p_owner, 'owner', true, 'active');

  return v_company;
end $$;
