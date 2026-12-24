-- T010, 5: «has not entered yet»: the first time a member who joined by an invitation opens the company (docs/tasks/T010-invite-flow.md §4.1, §6.3).
--
-- Why a function of its own. Opening a company calls one RPC, my_effective_permissions, which is STABLE: PostgREST runs it in a read-only
-- transaction, so it cannot write. Making it VOLATILE would count every page of every member against the 120 requests a minute of the request hook
-- and write a row for each. No other function is called by every member on entry, and the sign-in time of the account cannot say it: a person
-- who is accepting signs in BEFORE he accepts. So the read says «this is a first visit» to the member himself, and only then does the app call
-- member_first_seen, once in the member's life.
--
-- Decisions
--   A. my_effective_permissions answers one more key, first_visit: true, only while the member accepted an invitation and has not been seen. Otherwise
--      its answer is what it was.
--   B. member_first_seen(p_company_id) writes the caller's own row and no other; a second call changes nothing. Allowed when the subscription is
--      read-only: he did enter. A member who joined before this release (accepted_at is null) is not stamped.
-- New: public.member_first_seen(uuid) (scripts/rpc-signatures.json 202 -> 203). Redefined: public.my_effective_permissions.
set local lock_timeout = '5s';

create function public.member_first_seen(p_company_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  update public.company_members m set first_seen_at = now()
   where m.company_id = p_company_id and m.id = v_member and m.accepted_at is not null and m.first_seen_at is null;
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.member_first_seen(uuid) from public, anon;
grant execute on function public.member_first_seen(uuid) to authenticated;

-- ================================================================ public.my_effective_permissions (latest earlier body: 20261218000012_inv_ui_reads.sql)
create or replace function public.my_effective_permissions(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mz12_my_effective_permissions$
declare
  v_member uuid;
  v_role text;
  v_all boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select m.role, m.all_branches into v_role, v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  return jsonb_build_object(
    'role', v_role,
    'permissions', (select coalesce(jsonb_agg(p.permission order by p.permission), '[]'::jsonb)
                      from (select rp.permission from public.role_permissions rp where rp.role_code = v_role
                            union
                            select o.permission from public.company_role_overrides o where o.company_id = p_company_id and o.role_code = v_role) p
                     where private.role_grants(p_company_id, v_role, p.permission)),
    'all_branches', v_all,
    'branch_ids', (select coalesce(jsonb_agg(b.id order by b.code), '[]'::jsonb)
                     from public.branches b
                    where b.company_id = p_company_id
                      and (v_all or exists (select 1 from public.member_branches mb
                                             where mb.company_id = p_company_id and mb.member_id = v_member and mb.branch_id = b.id)))/*T10 was ");"*/
    ) || case when exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_member
                              and m.accepted_at is not null and m.first_seen_at is null)
              then jsonb_build_object('first_visit', true) else '{}'::jsonb end;/*<T10*/
end $mz12_my_effective_permissions$;
revoke execute on function public.my_effective_permissions(uuid) from public, anon;
grant execute on function public.my_effective_permissions(uuid) to authenticated;
