-- CI job db-upgrade, step 1 (final review C1): a company as T001 leaves it, on a database that has ONLY the T001
-- migrations (everything before 20261215...). Created through T001's own onboarding_create_company and branch_upsert as
-- the owner, one statement per transaction (so created_at orders the branches): main branch + one active and one
-- inactive extra branch, an owner member, and onboarding_usd_rate in companies.settings.
-- Fixed ids so scripts/db-upgrade/assert.sql can find them.
\set ON_ERROR_STOP 1

insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
values ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        'owner@upgrade.test', now(), now());

-- the owner's identity for auth.uid() (session-level, kept for the following statements)
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}', false);

select public.onboarding_create_company(jsonb_build_object(
  'request_id', '00000000-0000-4000-8000-0000000000b1', 'name', 'شركة الترقية', 'branch_name', 'الفرع الرئيسي',
  'activity_type', 'other', 'usd_rate', 2500.5, 'tax_enabled', false));

select public.branch_upsert(
  (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b1'),
  '{"code":"NORTH","name_ar":"فرع الشمال","name_en":"North"}'::jsonb);

select public.branch_upsert(
  (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b1'),
  '{"code":"OLD","name_ar":"فرع قديم","is_active":false}'::jsonb);

-- T003 Task CA: a second company of the WHOLESALE activity (its chart gets 1133 from the template), request b2
select public.onboarding_create_company(jsonb_build_object(
  'request_id', '00000000-0000-4000-8000-0000000000b2', 'name', 'شركة الجملة', 'branch_name', 'الفرع الرئيسي',
  'activity_type', 'wholesale', 'tax_enabled', false));

-- fix round 3: and a SUPERMARKET company (request b3), so the upgrade (and the CA guard) runs over one company per activity
select public.onboarding_create_company(jsonb_build_object(
  'request_id', '00000000-0000-4000-8000-0000000000b3', 'name', 'شركة السوبرماركت', 'branch_name', 'الفرع الرئيسي',
  'activity_type', 'supermarket', 'tax_enabled', false));

-- T010: an invitation open since T001 (its token is 43 letters 'u'; only the hash is stored, as member_invite stores it)
insert into public.company_members (company_id, invited_email, role, all_branches, status, invite_token_hash, invite_expires_at, created_by)
select company_id, 'invited@upgrade.test', 'accountant', true, 'invited', encode(extensions.digest(repeat('u', 43), 'sha256'), 'hex'), now() + interval '5 days',
       '00000000-0000-4000-8000-0000000000a1'
  from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b1';

-- what T001 left: no accounting table exists yet; the company, three branches (one inactive), the owner, the rate setting
do $$
declare
  v_c uuid := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b1');
begin
  if (select count(*) from public.branches where company_id = v_c) <> 3
     or (select count(*) from public.branches where company_id = v_c and not is_active) <> 1
     or (select count(*) from public.company_members where company_id = v_c and role = 'owner' and status = 'active') <> 1
     or (select settings ->> 'onboarding_usd_rate' from public.companies where id = v_c) is distinct from '2500.5'
     or to_regclass('public.accounts') is not null then
    raise exception 'seed: the T001 company is not as expected';
  end if;
end $$;
