-- N5 item 10: open invites and suspended members. company_members.invite_expires_at and invite_token_hash are deliberately NOT readable by
-- `authenticated` (column grants; platform/members.test.sql test_members_15), so the expiry is read through an RPC. New RPCs, all members.manage
-- (owner by default), no existing function changed:
--  * member_invites(p_company_id) -> {invites:[{member_id, invited_email, role, all_branches, branch_ids, expires_at, expired, created_at}]}: every
--    invite not yet accepted (open or expired), oldest first. STABLE read (allowed on a read-only subscription). Never the token or its hash.
--  * member_invite_reissue(p_company_id, p_member_id) -> {member_id, invite_token, expires_at}: a NEW token valid 7 days (member_invite's rule) for an
--    invite not yet accepted; the old token's hash is replaced, so the old link is dead. Same rate rule as member_invite (30 per company per hour,
--    counter c:<company>:invite) and the same seat rule (active members + open invites, this one excluded, must stay below max_users:
--    max_users/limit). Not an invite = VALIDATION_FAILED {field:'member_id', code:'not_invited'}; unknown = NOT_FOUND. Audit 'member_invite_reissue'
--    {member_id} (never the token), besides the row trigger (audit_strip drops the hash).
--  * member_invite_cancel(p_company_id, p_member_id) -> {member_id, cancelled:true}: deletes the invite row (and its member_branches), so the seat
--    and the email are free and the link is dead. Same refusals; audit 'member_invite_cancel' {member_id} and the delete row.
--  * member_reactivate(p_company_id, p_member_id) -> {id, status:'active'}: a suspended member back to active with the rules member_invite /
--    member_suspend / member_update apply: the company row is locked FOR UPDATE (the owner rules serialise on it); reactivating an OWNER needs an owner
--    caller (INSUFFICIENT_PERMISSION {permission:'owner'}); the seat rule of member_invite (active + open invites < max_users, max_users/limit).
--    The last-owner rule guards removing an owner and cannot be broken by adding one back. Already active = {id, status:'active'}; an invite =
--    VALIDATION_FAILED {field:'member_id', code:'not_suspended'}; unknown = NOT_FOUND. Audit 'member_reactivate' {member_id, role}.
set local lock_timeout = '5s';

-- ================================================================ member_invites
create or replace function public.member_invites(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform private.authorize(p_company_id, 'members.manage', null, false);
  return jsonb_build_object('invites', (
    select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'invited_email', m.invited_email, 'role', m.role, 'all_branches', m.all_branches,
             'branch_ids', (select coalesce(jsonb_agg(mb.branch_id order by mb.branch_id), '[]'::jsonb) from public.member_branches mb
                             where mb.company_id = m.company_id and mb.member_id = m.id),
             'expires_at', m.invite_expires_at, 'expired', not coalesce(m.invite_expires_at > now(), false), 'created_at', m.created_at)
           order by m.created_at, m.id), '[]'::jsonb)
      from public.company_members m
     where m.company_id = p_company_id and m.status = 'invited' and m.user_id is null));
end $$;
revoke execute on function public.member_invites(uuid) from public, anon;
grant execute on function public.member_invites(uuid) to authenticated;

-- ================================================================ member_invite_reissue
create or replace function public.member_invite_reissue(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_m public.company_members%rowtype;
  v_max_users int;
  v_token text;
  v_exp timestamptz := now() + interval '7 days';
begin
  perform private.authorize(p_company_id, 'members.manage');
  perform private.hit('c:' || p_company_id::text || ':invite', 30, 3600);
  -- lock order of member_invite: the company, then the member row
  select c.max_users into v_max_users from public.companies c where c.id = p_company_id for no key update;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_m.status <> 'invited' or v_m.user_id is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'not_invited')))::text;
  end if;
  if v_max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = p_company_id and m.id <> p_member_id and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) >= v_max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'max_users', 'code', 'limit')))::text;
  end if;
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  update public.company_members m
     set invite_token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex'), invite_expires_at = v_exp,
         updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'member_invite_reissue', 'company_members', p_member_id, null, jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('member_id', p_member_id, 'invite_token', v_token, 'expires_at', v_exp);
end $$;
revoke execute on function public.member_invite_reissue(uuid, uuid) from public, anon;
grant execute on function public.member_invite_reissue(uuid, uuid) to authenticated;

-- ================================================================ member_invite_cancel
create or replace function public.member_invite_cancel(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_m public.company_members%rowtype;
begin
  perform private.authorize(p_company_id, 'members.manage');
  perform 1 from public.companies c where c.id = p_company_id for no key update;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_m.status <> 'invited' or v_m.user_id is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'not_invited')))::text;
  end if;
  delete from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = p_member_id;
  delete from public.company_members m where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'member_invite_cancel', 'company_members', p_member_id, null, jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('member_id', p_member_id, 'cancelled', true);
end $$;
revoke execute on function public.member_invite_cancel(uuid, uuid) from public, anon;
grant execute on function public.member_invite_cancel(uuid, uuid) to authenticated;

-- ================================================================ member_reactivate
create or replace function public.member_reactivate(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_caller_role text;
  v_cur public.company_members%rowtype;
  v_max_users int;
begin
  v_caller := private.authorize(p_company_id, 'members.manage');
  select m.role into v_caller_role from public.company_members m where m.id = v_caller and m.company_id = p_company_id;
  select c.max_users into v_max_users from public.companies c where c.id = p_company_id for update;
  select * into v_cur from public.company_members m where m.id = p_member_id and m.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_cur.status = 'active' then
    return jsonb_build_object('id', v_cur.id, 'status', 'active');
  elsif v_cur.status <> 'suspended' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'not_suspended')))::text;
  end if;
  if v_cur.role = 'owner' and v_caller_role <> 'owner' then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'owner')::text;
  end if;
  if v_max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = p_company_id and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) >= v_max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'max_users', 'code', 'limit')))::text;
  end if;
  update public.company_members m set status = 'active', updated_at = now(), updated_by = auth.uid()
   where m.id = v_cur.id and m.company_id = p_company_id;
  perform private.audit_event(p_company_id, 'member_reactivate', 'company_members', v_cur.id, null,
    jsonb_build_object('member_id', v_cur.id, 'role', v_cur.role));
  return jsonb_build_object('id', v_cur.id, 'status', 'active');
end $$;
revoke execute on function public.member_reactivate(uuid, uuid) from public, anon;
grant execute on function public.member_reactivate(uuid, uuid) to authenticated;
