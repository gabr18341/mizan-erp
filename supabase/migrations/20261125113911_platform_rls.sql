-- Task 4: force RLS + one select policy per public platform table (TRD 01 §5, TRD 07 §2).
-- No insert/update/delete policies: direct writes stay impossible (grants are already revoked).
-- private.approval_tokens is not exposed (no grants, not in public); no policy needed.

-- Policies run as the querying role, so authenticated must be able to call exactly these helpers.
-- Notes:
--  * The helpers read company_members/branches under FORCE RLS only because their owner (postgres)
--    has BYPASSRLS. Keep them owned by postgres.
--  * Granting USAGE on private means any future private function that forgets the trailing
--    `revoke execute ... from public, anon, authenticated` would be callable by API roles.
--    Invariant 08 (000_invariants) is the guard.
grant usage on schema private to authenticated;
grant execute on function
  private.is_member(uuid),
  private.can_access_branch(uuid, uuid),
  private.has_permission(uuid, text)
  to authenticated;

-- ------------------------------------------------------------------ force RLS (enable is idempotent)
alter table public.plans                  enable row level security;
alter table public.companies              enable row level security;
alter table public.branches               enable row level security;
alter table public.warehouses             enable row level security;
alter table public.roles                  enable row level security;
alter table public.role_permissions       enable row level security;
alter table public.company_members        enable row level security;
alter table public.member_branches        enable row level security;
alter table public.company_role_overrides enable row level security;
alter table public.pos_terminals          enable row level security;
alter table public.platform_admins        enable row level security;
alter table public.profiles               enable row level security;
alter table public.subscription_events    enable row level security;

alter table public.plans                  force row level security;
alter table public.companies              force row level security;
alter table public.branches               force row level security;
alter table public.warehouses             force row level security;
alter table public.roles                  force row level security;
alter table public.role_permissions       force row level security;
alter table public.company_members        force row level security;
alter table public.member_branches        force row level security;
alter table public.company_role_overrides force row level security;
alter table public.pos_terminals          force row level security;
alter table public.platform_admins        force row level security;
alter table public.profiles               force row level security;
alter table public.subscription_events    force row level security;

-- ------------------------------------------------------------------ select grants
-- Table privileges gate first, RLS second: authenticated needs SELECT for policies to apply.
-- platform_admins gets no grant at all (and no policy): invisible to API roles.
-- company_members is granted per column below.
-- NEVER `grant select on all tables in schema public to authenticated`: a table-level grant
-- overrides company_members' column-level exclusion of the PIN columns.
grant select on public.plans, public.companies, public.branches, public.warehouses,
  public.roles, public.role_permissions, public.member_branches,
  public.company_role_overrides, public.pos_terminals, public.profiles,
  public.subscription_events
  to authenticated;

-- ------------------------------------------------------------------ policies
-- Static / reference data: any signed-in user.
create policy plans_select on public.plans
  for select to authenticated using (true);
create policy roles_select on public.roles
  for select to authenticated using (true);
create policy role_permissions_select on public.role_permissions
  for select to authenticated using (true);

-- Tenant data: active members of the company.
create policy companies_select on public.companies
  for select to authenticated using ((select private.is_member(id)));
create policy company_members_select on public.company_members
  for select to authenticated using ((select private.is_member(company_id)));
create policy member_branches_select on public.member_branches
  for select to authenticated using ((select private.is_member(company_id)));

-- Branch-scoped data. warehouses.branch_id is NULL for the transit warehouse; can_access_branch
-- returns true for a NULL branch for any active member, so no extra clause is needed.
create policy branches_select on public.branches
  for select to authenticated using ((select private.can_access_branch(company_id, id)));
create policy warehouses_select on public.warehouses
  for select to authenticated using ((select private.can_access_branch(company_id, branch_id)));
create policy pos_terminals_select on public.pos_terminals
  for select to authenticated using ((select private.can_access_branch(company_id, branch_id)));

-- Sensitive tenant data: settings.manage.
create policy company_role_overrides_select on public.company_role_overrides
  for select to authenticated using ((select private.has_permission(company_id, 'settings.manage')));
create policy subscription_events_select on public.subscription_events
  for select to authenticated using ((select private.has_permission(company_id, 'settings.manage')));

-- Own row only.
create policy profiles_select on public.profiles
  for select to authenticated using (user_id = (select auth.uid()));

-- platform_admins: deliberately NO policy => nothing is visible to API roles.

-- ------------------------------------------------------------------ PIN columns are never readable
-- RLS cannot hide columns, so select is granted per column, excluding the PIN secrets.
-- Any column added later is invisible to authenticated until granted explicitly.
revoke select on public.company_members from authenticated;
grant select (id, company_id, user_id, invited_email, role, all_branches, status,
              created_at, created_by, updated_at, updated_by)
  on public.company_members to authenticated;
