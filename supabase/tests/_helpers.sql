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

-- Sets only the JWT claims (identity for auth.uid()) and stays the current role (postgres).
-- Needed because private.* has no USAGE for `authenticated`; the functions under test are
-- security definer and read the identity from auth.uid(), not from current_user.
create or replace function tests.set_claims(p_user uuid)
returns void
language plpgsql
as $$
begin
  reset role;
  perform set_config('request.jwt.claims',
    case when p_user is null then jsonb_build_object('role', 'anon')::text
         else jsonb_build_object('sub', p_user::text, 'role', 'authenticated')::text end, true);
end $$;

-- T010: the account's one live session (every other is signed out), written into its claims. The claims stay those of the last tests.set_claims.
create or replace function tests.open_session(p_user uuid)
returns uuid
language plpgsql
as $$
declare v uuid := gen_random_uuid();
begin
  delete from auth.sessions where user_id = p_user;
  insert into auth.sessions (id, user_id, created_at, updated_at) values (v, p_user, now(), now());
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb || jsonb_build_object('session_id', v))::text, true);
  return v;
end $$;

-- T010: all that joining by an invitation asks for: the one session of the account, opened just now by a code from its mailbox (Supabase's amr «otp»), and a
-- password set in it.
create or replace function tests.set_claims_code(p_user uuid)
returns void
language plpgsql
as $$
begin
  perform tests.set_claims(p_user);
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb
    || jsonb_build_object('amr', jsonb_build_array(jsonb_build_object('method', 'otp', 'timestamp', floor(extract(epoch from now()))))))::text, true);
  perform tests.open_session(p_user);
  insert into private.account_password_set as s (user_id, set_at) values (p_user, clock_timestamp()) on conflict (user_id) do update set set_at = excluded.set_at;
end $$;

-- T005 Task 13b (two-step verification): a platform admin's RPCs need an aal2 session. These two put the claim `aal: aal2` next to
-- sub and role (as_user / set_claims carry no aal claim: a password-only session). Use them for every platform-admin call.
create or replace function tests.as_admin(p_user uuid)
returns void
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user::text, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

create or replace function tests.set_admin_claims(p_user uuid)
returns void
language plpgsql
as $$
begin
  reset role;
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user::text, 'role', 'authenticated', 'aal', 'aal2')::text, true);
end $$;

-- Adds an active member (as postgres). p_branch_codes: null = all branches, else the listed codes.
create or replace function tests.add_member(p_company uuid, p_user uuid, p_role text,
                                            p_branch_codes text[] default null,
                                            p_status text default 'active')
returns uuid
language plpgsql
as $$
declare
  v_member uuid;
begin
  insert into public.company_members (company_id, user_id, role, all_branches, status)
  values (p_company, p_user, p_role, p_branch_codes is null, p_status)
  returning id into v_member;
  if p_branch_codes is not null then
    insert into public.member_branches (company_id, member_id, branch_id)
    select p_company, v_member, b.id from public.branches b
     where b.company_id = p_company and b.code = any (p_branch_codes);
  end if;
  return v_member;
end $$;

create or replace function tests.branch_id(p_company uuid, p_code text)
returns uuid
language sql stable
as $$ select id from public.branches where company_id = p_company and code = p_code $$;

-- T002 (final review C1): branch_upsert refuses a company without a chart, so a fixture company that creates branches
-- gets the setup the backfill (20261215000008) gives a T001 company: the supermarket chart, the 25 company-level
-- mappings and the B1 box on 1111 (as postgres; no other branch gets a box here).
create or replace function tests.give_chart(p_company uuid)
returns void
language plpgsql
as $$
begin
  with t as (
    select tc.code, tc.parent_code, tc.name_ar, tc.name_en, tc.type, tc.is_group, tc.normal_balance, tc.system_key,
           gen_random_uuid() as id
      from private.coa_templates tc where tc.activity_type = 'supermarket')
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key)
  select t.id, p_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key
    from t left join t p on p.code = t.parent_code;
  insert into public.account_mappings (company_id, branch_id, key, account_id)
  select p_company, null, a.system_key, a.id from public.accounts a where a.company_id = p_company and a.system_key is not null;
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency)
  select p_company, tests.branch_id(p_company, 'B1'), a.id, 'cash', a.name_ar, 'SDG'
    from public.accounts a where a.company_id = p_company and a.system_key = 'cash';
end $$;

-- T005 Task 3: a journal line's / voucher's party must exist (private.journal_line_counterparty, voucher_save_draft). Fixtures that need a
-- party without the customer / supplier screens get one here: creates (bypassing the RPCs, as its owner postgres, whatever the caller's role)
-- a customer or supplier with that id in the company, unless it exists; returns the id. p_currency: the party's currency (default SDG).
-- T005 Task 7: also 'employee' (public.employees).
create or replace function tests.party(p_company uuid, p_type text, p_id uuid default null, p_currency text default 'SDG')
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid := coalesce(p_id, gen_random_uuid());
  v_code text := 'T' || substr(md5(v_id::text), 1, 12);
begin
  if p_type = 'customer' then
    insert into public.customers (id, company_id, code, name, currency) values (v_id, p_company, v_code, 'عميل اختبار ' || v_code, p_currency)
    on conflict (id) do nothing;
  elsif p_type = 'supplier' then
    insert into public.suppliers (id, company_id, code, name, currency) values (v_id, p_company, v_code, 'مورد اختبار ' || v_code, p_currency)
    on conflict (id) do nothing;
  elsif p_type = 'employee' then
    -- T005 Task 7: an employee of the company's first branch (by code), hired long ago (p_currency is not used)
    insert into public.employees (id, company_id, branch_id, code, full_name, hired_on)
    select v_id, p_company, b.id, v_code, 'موظف اختبار ' || v_code, date '2000-01-01'
      from public.branches b where b.company_id = p_company order by b.code collate "C" limit 1
    on conflict (id) do nothing;
  else
    raise exception 'tests.party: unknown party type %', p_type;
  end if;
  return v_id;
end $$;

-- 20270121000008 (members' two-step in the database): the RLS helper private.mfa_satisfied reads GoTrue's auth.mfa_factors. A real Supabase
-- database has it; a local harness without GoTrue's tables gets the same shape here (the columns the helper and the tests use), so every
-- policy can run. Nothing is created where the table exists.
do $$
begin
  if to_regclass('auth.mfa_factors') is null then
    if to_regtype('auth.factor_type') is null then create type auth.factor_type as enum ('totp', 'webauthn', 'phone'); end if;
    if to_regtype('auth.factor_status') is null then create type auth.factor_status as enum ('unverified', 'verified'); end if;
    create table auth.mfa_factors (
      id uuid primary key, user_id uuid not null references auth.users (id) on delete cascade, friendly_name text,
      factor_type auth.factor_type not null, status auth.factor_status not null, created_at timestamptz not null,
      updated_at timestamptz not null, secret text);
    create index mfa_factors_user_id_idx on auth.mfa_factors (user_id);
  end if;
end $$;

-- A TOTP factor of p_user (verified or not), as GoTrue stores one after enroll (unverified) and the first correct code (verified).
create or replace function tests.add_mfa_factor(p_user uuid, p_verified boolean default true)
returns uuid
language plpgsql
as $$
declare
  v_id uuid := gen_random_uuid();
begin
  insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values (v_id, p_user, 'Mizan test ' || v_id::text, 'totp', case when p_verified then 'verified' else 'unverified' end::auth.factor_status,
          now(), now());
  return v_id;
end $$;

-- A test is one transaction, so every call of it writes the audit log at one moment, and audit_log_list reads one moment of one user as ONE operation (T014-5):
-- without a right, nothing of an operation that holds a hidden document is listed. A test of what stays listed beside hidden rows gives each row a moment
-- of its own first, as calls of their own would have.
create or replace function tests.audit_apart(p_company uuid)
returns void language sql as $$
  update audit.log l set occurred_at = l.occurred_at - x.n * interval '1 millisecond'
    from (select id, row_number() over (order by id desc) as n from audit.log where company_id = p_company) x where x.id = l.id $$;

-- A text that is searched for a figure nobody should read in it, without what is random: ids, moments (their microseconds), hashes and made-up codes hold any four digits once in a while.
-- Amounts, quantities, numbers of documents and dates stay.
create or replace function tests.leak_text(p text)
returns text language sql immutable as $$
  select regexp_replace(regexp_replace(regexp_replace(p, '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '#', 'g'),
    '\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?( ?([+-]\d{2}(:?\d{2})?|Z))?', '@', 'g'), '\m[A-Z]?[0-9a-f]{12,}\M', '%', 'g') $$;
