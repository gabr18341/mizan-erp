-- T005 Task 13 (carry: members' two-step verification in the database). MEASUREMENT ONLY: everything below runs in one transaction that is
-- rolled back. LOCAL ONLY, on the seeded database of seed_large.sql, as a superuser (local `supabase_admin`: it may create the GoTrue-shaped
-- auth.mfa_factors when the database has none, as the dbharness shim has none):
--   psql "postgresql://supabase_admin@127.0.0.1:54329/mizan_perf" -X -q -v ON_ERROR_STOP=1 -f supabase/perf/mfa_cost.sql
-- What it measures, per call, for the design written up in .superpowers/sdd/plan-T005/task-13-report.md:
--   A. private.authorize as it is (the path of every RPC);
--   B. private.authorize with the candidate check (marked below): an aal1 session whose user has a verified factor => MFA_REQUIRED;
--      the factor lookup is one probe of auth.mfa_factors (user_id) and runs only when the session is not aal2;
--   C. the same lookup done per ROW in an RLS helper (what putting it into private.can_access_branch would cost on a list), to show why
--      the RLS side cannot take it: sales_invoices of the year, as the owner.
-- auth.mfa_factors is filled with 20,000 factors of other users (half verified) so the probe is not on an empty table.
begin;
set local client_min_messages = warning;

-- refuse anything but the seeded perf database: every company must be a fixture of seed_large.sql (fix round 1, I4)
do $$
begin
  if to_regclass('perf.k') is null
     or exists (select 1 from public.companies c where c.id not in (select v from perf.k where k like 'company%')) then
    raise exception 'mfa_cost: not the local perf database of supabase/perf/seed_large.sql';
  end if;
end $$;

do $$
begin
  if to_regclass('auth.mfa_factors') is null then   -- GoTrue's table (supabase/auth migrations), the columns the check reads
    create type auth.factor_type as enum ('totp', 'webauthn', 'phone');
    create type auth.factor_status as enum ('unverified', 'verified');
    create table auth.mfa_factors (
      id uuid primary key, user_id uuid not null references auth.users (id) on delete cascade, friendly_name text,
      factor_type auth.factor_type not null, status auth.factor_status not null, created_at timestamptz not null, updated_at timestamptz not null,
      secret text);
    create index mfa_factors_user_id_idx on auth.mfa_factors (user_id);
    create index factor_id_created_at_idx on auth.mfa_factors (user_id, created_at);
  end if;
end $$;

insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
select gen_random_uuid(), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mfa' || g || '@perf.invalid', now(), now()
  from generate_series(1, 20000) g;
insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
select gen_random_uuid(), u.id, 'totp', 'totp', case when random() < 0.5 then 'verified' else 'unverified' end::auth.factor_status, now(), now()
  from auth.users u where u.email like 'mfa%@perf.invalid';
analyze auth.mfa_factors;

create temp table mfa_cost (step text, calls int, ms numeric);

-- A. authorize as it is
do $$
declare t0 timestamptz; n int := 20000;
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', perf.k('owner'), 'role', 'authenticated')::text, true);
  for i in 1 .. 500 loop perform private.authorize(perf.k('company'), 'sales.invoice.create', perf.k('main'), false); end loop;   -- warm
  t0 := clock_timestamp();
  for i in 1 .. n loop perform private.authorize(perf.k('company'), 'sales.invoice.create', perf.k('main'), false); end loop;
  insert into mfa_cost values ('A authorize today', n, extract(epoch from clock_timestamp() - t0) * 1000);
end $$;

-- B. the candidate check, from the latest body (20261125112522_platform_authz.sql); the only change is the marked block
create or replace function private.authorize(p_company uuid, p_perm text, p_branch uuid default null, p_write boolean default true)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_role text;
  v_all boolean;
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  select m.id, m.role, m.all_branches into v_member, v_role, v_all
    from public.company_members m
   where m.company_id = p_company and m.user_id = v_uid and m.status = 'active';
  if v_member is null then
    raise exception using errcode = 'P0001', message = 'NOT_A_MEMBER';
  end if;
  -- CANDIDATE (not shipped): a member whose account has a verified factor acts only from a two-step session
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2'
     and exists (select 1 from auth.mfa_factors f where f.user_id = v_uid and f.status = 'verified') then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if p_perm is not null and not private.role_grants(p_company, v_role, p_perm) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', p_perm)::text;
  end if;
  if p_branch is not null then
    if not (exists (select 1 from public.branches b where b.company_id = p_company and b.id = p_branch)
            and (v_all or exists (select 1 from public.member_branches mb
                                   where mb.company_id = p_company and mb.member_id = v_member and mb.branch_id = p_branch))) then
      raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
    end if;
  end if;
  if p_write and not private.company_write_allowed(p_company) then
    raise exception using errcode = 'P0001', message = 'SUBSCRIPTION_READ_ONLY';
  end if;
  perform set_config('mizan.member_id', v_member::text, true);
  return v_member;
end $$;

do $$
declare t0 timestamptz; n int := 20000; v text;
begin
  -- B1 a member without a factor, aal1 (the common case: the probe finds nothing)
  perform set_config('request.jwt.claims', jsonb_build_object('sub', perf.k('owner'), 'role', 'authenticated')::text, true);
  for i in 1 .. 500 loop perform private.authorize(perf.k('company'), 'sales.invoice.create', perf.k('main'), false); end loop;
  t0 := clock_timestamp();
  for i in 1 .. n loop perform private.authorize(perf.k('company'), 'sales.invoice.create', perf.k('main'), false); end loop;
  insert into mfa_cost values ('B1 candidate, no factor, aal1', n, extract(epoch from clock_timestamp() - t0) * 1000);
  -- B2 the same member with a verified factor and an aal2 session (no probe)
  insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
  values (gen_random_uuid(), perf.k('owner'), 'phone', 'totp', 'verified', now(), now());
  perform set_config('request.jwt.claims', jsonb_build_object('sub', perf.k('owner'), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  t0 := clock_timestamp();
  for i in 1 .. n loop perform private.authorize(perf.k('company'), 'sales.invoice.create', perf.k('main'), false); end loop;
  insert into mfa_cost values ('B2 candidate, factor, aal2', n, extract(epoch from clock_timestamp() - t0) * 1000);
  -- B3 with the factor at aal1: refused
  perform set_config('request.jwt.claims', jsonb_build_object('sub', perf.k('owner'), 'role', 'authenticated')::text, true);
  begin
    perform private.authorize(perf.k('company'), 'sales.invoice.create', perf.k('main'), false);
    v := 'allowed';
  exception when others then v := sqlerrm;
  end;
  insert into mfa_cost values ('B3 candidate, factor, aal1 => ' || v, 1, null);
  delete from auth.mfa_factors where user_id = perf.k('owner');
end $$;

-- C. the probe per row (an RLS helper evaluated for each row of a list): the year's sales invoices as the owner, without and with it
do $$
declare t0 timestamptz; n bigint;
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', perf.k('owner'), 'role', 'authenticated')::text, true);
  t0 := clock_timestamp();
  select count(*) into n from public.sales_invoices i
   where i.company_id = perf.k('company') and (select private.can_access_branch(i.company_id, i.branch_id));
  insert into mfa_cost values ('C0 list helper per row (' || n || ' rows)', n, extract(epoch from clock_timestamp() - t0) * 1000);
  t0 := clock_timestamp();
  select count(*) into n from public.sales_invoices i
   where i.company_id = perf.k('company') and (select private.can_access_branch(i.company_id, i.branch_id))
     and not exists (select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified');
  insert into mfa_cost values ('C1 + the probe in the same predicate (planner: once, an InitPlan)', n, extract(epoch from clock_timestamp() - t0) * 1000);
  t0 := clock_timestamp();
  select count(*) into n from public.sales_invoices i
   where i.company_id = perf.k('company')
     and (select private.can_access_branch(i.company_id, i.branch_id) and not exists (
            select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified' and i.branch_id is not null));
  insert into mfa_cost values ('C2 + the probe inside the per-row helper (correlated)', n, extract(epoch from clock_timestamp() - t0) * 1000);
end $$;

select step, calls, round(ms, 1) as total_ms, round(ms * 1000 / nullif(calls, 0), 2) as us_per_call from mfa_cost;
rollback;
