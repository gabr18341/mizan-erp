-- Two-step verification is binding in the database for COMPANY MEMBERS too (follow-up of T005 Task 13b, docs/tasks/T005-followups.md §أ;
-- owner 2026-12-20). Until now only platform admins were refused below aal2 (20270120000013); a member who turned two-step on was protected
-- by the app's gate alone (src/proxy.ts), which page requests pass through but a direct call to the Supabase API does not: a session made
-- with the password alone, or by an emailed recovery link alone, read and wrote the company's data at aal1.
-- Rule: an account with a VERIFIED authenticator (auth.mfa_factors.status = 'verified') acts only from an aal2 session. An account without
-- one is answered exactly as before (two-step stays optional for members). An unverified factor (an abandoned setup) does not count.
-- New private helper: private.mfa_satisfied() (RLS helper: executable by authenticated, like private.is_member; 000_invariants #8 lists it).
-- Redefined (same signature, volatility, security definer, search_path and grants; the one change is marked "MFA (members)"):
--   private.authorize(uuid, text, uuid, boolean)   latest earlier body: 20261125112522_platform_authz.sql
-- New policies: «mfa_aal2», AS RESTRICTIVE, for select to authenticated, on EVERY public table with RLS (one loop below; pgTAP member_mfa/
-- member_mfa_01 fails when a later table lacks it), and «mfa_aal2» AS RESTRICTIVE for all to authenticated on storage.objects (the
-- company buckets: payment attachments, logos, receipts). A restrictive policy is ANDed with the table's own policies, so nothing else changes.
-- Decisions:
--  A. Order in private.authorize: NOT_AUTHENTICATED, NOT_A_MEMBER, then MFA_REQUIRED, then the rest. A non-member learns nothing about
--     the account's second step (same reasoning as 20270120000013 B).
--  B. The RLS side costs one probe of auth.mfa_factors (user_id index) per STATEMENT, not per row: the policy wraps the helper in a
--     scalar subquery (an InitPlan; measured in supabase/perf/mfa_cost.sql C1), and the helper skips the probe for an aal2 session.
--  C. A token without an aal claim counts as aal1 (Supabase: "JWTs without an aal claim are at the aal1 level").
--  D. Not changed: member_accept_invite and onboarding_create_company (they call no private.authorize; they read no existing company
--     data: accepting an invite needs the invite's token from the same mailbox, and onboarding makes a new company); the anon share view.
--  E. The till: an aal1 session of such a member is now refused MFA_REQUIRED by every RPC; the app stops selling and asks for a new
--     sign-in (src/pos/protocol.ts STOP_CODES). The queue is kept.
-- No new table, column, permission, top-level error code (MFA_REQUIRED exists) or backfill. Production today: no company member has a verified
-- authenticator, so no session of a member changes behaviour when this is applied.
set local lock_timeout = '5s';

-- ================================================================ private.mfa_satisfied (new)
-- plpgsql, not sql: auth.mfa_factors is GoTrue's table, resolved at call time (a database without it fails the call, not the migration).
create or replace function private.mfa_satisfied()
returns boolean
language plpgsql stable security definer set search_path = ''
as $$
begin
  if coalesce(auth.jwt() ->> 'aal', '') = 'aal2' then
    return true;
  end if;
  return not exists (select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified');
end $$;
revoke execute on function private.mfa_satisfied() from public, anon;
grant execute on function private.mfa_satisfied() to authenticated;

-- ================================================================ private.authorize (latest earlier body: 20261125112522_platform_authz.sql)
create or replace function private.authorize(
  p_company uuid, p_perm text, p_branch uuid default null, p_write boolean default true)
returns uuid
language plpgsql security definer set search_path = ''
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

  -- MFA (members): an account with a verified authenticator acts only from a two-step (aal2) session
  if not private.mfa_satisfied() then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;

  -- p_perm null = membership-only check (used by approval_request)
  if p_perm is not null and not private.role_grants(p_company, v_role, p_perm) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', p_perm)::text;
  end if;

  if p_branch is not null then
    if not (exists (select 1 from public.branches b where b.company_id = p_company and b.id = p_branch)
            and (v_all or exists (select 1 from public.member_branches mb
                                   where mb.company_id = p_company and mb.member_id = v_member
                                     and mb.branch_id = p_branch))) then
      raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
    end if;
  end if;

  if p_write and not private.company_write_allowed(p_company) then
    raise exception using errcode = 'P0001', message = 'SUBSCRIPTION_READ_ONLY';
  end if;

  perform set_config('mizan.member_id', v_member::text, true);
  return v_member;
end $$;

-- ================================================================ RLS: a restrictive policy on every public table with RLS
do $$
declare
  t text;
begin
  for t in
    select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind in ('r', 'p') and c.relrowsecurity
       and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
     order by c.relname
  loop
    execute format('drop policy if exists mfa_aal2 on public.%I', t);
    execute format('create policy mfa_aal2 on public.%I as restrictive for select to authenticated '
                   'using ((select private.mfa_satisfied()))', t);
  end loop;
end $$;

-- ================================================================ storage: the same rule for every object an API user reads or writes
drop policy if exists mfa_aal2 on storage.objects;
create policy mfa_aal2 on storage.objects as restrictive for all to authenticated
  using ((select private.mfa_satisfied()))
  with check ((select private.mfa_satisfied()));
