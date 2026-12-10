-- N5 item 8: a member reads whether THEY have a POS PIN and an approval PIN. A new read RPC rather than two keys on my_effective_permissions: that
-- result is pinned as {role, permissions, all_branches, branch_ids} ("nothing about other members", inventory/ui_reads.test.sql test_ur_09), and the
-- PIN screens need the answer only there, not on every page.
-- my_pin_status(p_company_id uuid) returns jsonb {has_pos_pin, has_approval_pin, approval_pin_locked_until?}: the caller's own membership only (active
-- member; a read: allowed on a read-only subscription), two booleans and, while the approval PIN change is locked (member_change_pin / check_approval),
-- the time the lock ends. Never a hash, never another member. STABLE (read-only under PostgREST, outside the rate-limit budget like
-- my_effective_permissions). Errors: NOT_AUTHENTICATED, NOT_A_MEMBER.
create or replace function public.my_pin_status(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_m public.company_members%rowtype;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  return jsonb_build_object('has_pos_pin', v_m.pos_pin_hash is not null, 'has_approval_pin', v_m.pin_hash is not null)
         || case when v_m.pin_locked_until > now() then jsonb_build_object('approval_pin_locked_until', v_m.pin_locked_until) else '{}'::jsonb end;
end $$;
revoke execute on function public.my_pin_status(uuid) from public, anon;
grant execute on function public.my_pin_status(uuid) to authenticated;
