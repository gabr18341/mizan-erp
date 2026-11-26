-- Explicit API-role privileges on public tables (no environment-dependent grants).
-- Why: 20261125110915 only revokes WRITE privileges from authenticated. Whatever table-level SELECT
-- (or MAINTAIN) an environment's default privileges hand out survives, and those defaults differ
-- between the hosted project and the CLI's local stack (CI found authenticated able to select
-- platform_admins locally). This migration makes the end state exact and identical everywhere.

-- 1. platform_admins: invisible to API roles (no grant, no policy).
revoke all on public.platform_admins from anon, authenticated;

-- 2. authenticated gets table-level SELECT on exactly the intended list (as granted by
--    20261125113911_platform_rls.sql + 20261126052314_platform_sequences.sql), nothing else.
--    company_members is handled separately (column-level grant). anon gets nothing.
do $$
declare
  v_intended constant text[] := array[
    'plans', 'companies', 'branches', 'warehouses', 'roles', 'role_permissions',
    'member_branches', 'company_role_overrides', 'pos_terminals', 'profiles',
    'subscription_events', 'document_sequences'];
  r record;
begin
  for r in
    select c.oid::regclass as rel, c.relname
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind in ('r', 'p')
       and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
  loop
    execute format('revoke all on %s from anon', r.rel);
    if r.relname = any (v_intended) then
      -- strip anything beyond SELECT (e.g. MAINTAIN, which the older write-revoke list misses),
      -- then re-grant the intended SELECT: effective grant unchanged.
      execute format('revoke all on %s from authenticated', r.rel);
      execute format('grant select on %s to authenticated', r.rel);
    else
      -- not in the list (platform_admins, company_members, any unlisted table): no table-level access.
      execute format('revoke all on %s from authenticated', r.rel);
    end if;
  end loop;
end $$;

-- 3. company_members: column-level SELECT only, so the PIN columns stay unreadable.
--    Copied exactly from 20261125113911_platform_rls.sql.
revoke select on public.company_members from authenticated;
grant select (id, company_id, user_id, invited_email, role, all_branches, status,
              created_at, created_by, updated_at, updated_by)
  on public.company_members to authenticated;

-- 4. Future objects start with NO API privileges. Environments (Supabase) default-grant ALL on new
--    public tables/sequences/functions to anon and authenticated; without this, a forgotten
--    revoke in a later migration silently exposes the object. Safe for the existing convention:
--    every migration already grants function EXECUTE (and table SELECT) to authenticated
--    explicitly, which still works; this only removes the implicit grant. service_role is untouched.
--    Scope: objects created by postgres (the role that runs migrations) in schema public.
--    (The global default EXECUTE-to-PUBLIC on functions is separate; migrations revoke it per function.)
alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on functions from anon, authenticated;
