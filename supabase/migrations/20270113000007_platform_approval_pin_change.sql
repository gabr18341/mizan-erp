-- N5 item 7: the APPROVAL PIN (company_members.pin_hash, checked by private.check_approval) follows the POS PIN rule of pos_pin_set (E2-C3): a FIRST
-- set needs only the session; CHANGING or CLEARING an existing one needs the current approval PIN, so anyone at a device left signed in cannot replace a
-- supervisor's PIN. And a holder of members.manage can CLEAR another member's approval PIN (a forgotten PIN), like member_clear_pos_pin.
-- Choice (the rpc-signature guard freezes member_set_pin(uuid, text) -> jsonb): the least invasive way is
--  * member_set_pin keeps its signature, permission, rate rule (rpc:member_set_pin 5/user/hour), validation and result {ok:true}, and now REFUSES when
--    the member already has an approval PIN: VALIDATION_FAILED {field:'pin', code:'already_set'} (checked after the shape and same_as_pos_pin checks,
--    so the earlier errors keep their order). Nothing in src/ calls it today (nav audit A-7: setPinAction has no caller), so no screen changes meaning.
--  * NEW member_change_pin(p_company_id uuid, p_current_pin text, p_new_pin text): changes (4-6 digits) or clears (p_new_pin null) the caller's OWN
--    existing approval PIN. No PIN yet = VALIDATION_FAILED {field:'pin', code:'not_set'} (use member_set_pin). A wrong or missing current PIN is counted
--    on the approval PIN's own counter (pin_failed_count / pin_locked_until, the counter check_approval uses): the 5th wrong one locks for 5 minutes,
--    while locked every attempt is refused without counting; the refusal is RETURNED, not raised, so the count persists:
--    {ok:false, code:'INVALID_PIN', locked_until?}; audit 'pin_change_refused' {locked} without any value. The new PIN may not be the POS PIN
--    (pin/same_as_pos_pin). Success resets the counter: {ok:true, has_pin}. Audit 'pin_set' / 'pin_cleared' without the PIN or its hash.
--    Rate rule rpc:member_change_pin 5 per user per hour (the request hook). Any active member (own row only), a write.
--    (Why not a third argument on member_set_pin: a new overload would make two-argument calls ambiguous for PostgREST, and a drop changes the
--    snapshot; a separate RPC also keeps "first set" and "change" as two plain contracts for the UI.)
--  * NEW member_clear_pin(p_company_id uuid, p_member_id uuid): members.manage; clears the member's approval PIN and its lock; never sets or reads one.
--    Unknown member = NOT_FOUND. Audit 'pin_cleared_by_admin' {member_id, had_pin, by_member_id}. Result {ok:true, member_id, had_pin}.
set local lock_timeout = '5s';

-- ================================================================ member_set_pin (latest earlier body: 20270112000006)
create or replace function public.member_set_pin(p_company_id uuid, p_pin text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_pos text;
  v_cur text;   -- N5
begin
  v_member := private.authorize(p_company_id, null, null, true);

  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'pin', 'code', 'invalid')))::text;
  end if;
  select m.pos_pin_hash, m.pin_hash into v_pos, v_cur from public.company_members m where m.id = v_member and m.company_id = p_company_id for update;
  if v_pos is not null and extensions.crypt(p_pin, v_pos) = v_pos then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'pin', 'code', 'same_as_pos_pin')))::text;
  end if;
  -- N5: a first set only; an existing approval PIN is changed or cleared with member_change_pin (the current PIN is required)
  if v_cur is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'pin', 'code', 'already_set')))::text;
  end if;

  update public.company_members m
     set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 10)),
         pin_failed_count = 0, pin_locked_until = null, updated_at = now(), updated_by = auth.uid()
   where m.id = v_member and m.company_id = p_company_id;

  -- Explicit event: the trigger row alone depends on updated_at because audit_strip removes pin_*.
  -- No PIN and no hash are passed.
  perform private.audit_event(p_company_id, 'pin_set', 'company_members', v_member, null, '{}'::jsonb);

  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.member_set_pin(uuid, text) from public, anon;
grant execute on function public.member_set_pin(uuid, text) to authenticated;

-- ================================================================ member_change_pin
create or replace function public.member_change_pin(p_company_id uuid, p_current_pin text, p_new_pin text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_m public.company_members%rowtype;
  v_lock timestamptz;
begin
  v_member := private.authorize(p_company_id, null, null, true);
  if p_new_pin is not null and p_new_pin !~ '^[0-9]{4,6}$' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'pin', 'code', 'invalid')))::text;
  end if;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = v_member for update;
  if v_m.pin_hash is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'pin', 'code', 'not_set')))::text;
  end if;
  if v_m.pin_locked_until is not null and v_m.pin_locked_until > now() then
    perform private.audit_event(p_company_id, 'pin_change_refused', 'company_members', v_member, null, jsonb_build_object('locked', true));
    return jsonb_build_object('ok', false, 'code', 'INVALID_PIN', 'locked_until', v_m.pin_locked_until);
  end if;
  if p_current_pin is null or extensions.crypt(p_current_pin, v_m.pin_hash) <> v_m.pin_hash then
    if v_m.pin_failed_count + 1 >= 5 then
      v_lock := now() + interval '5 minutes';
      update public.company_members m set pin_failed_count = 0, pin_locked_until = v_lock where m.id = v_member;
    else
      update public.company_members m set pin_failed_count = v_m.pin_failed_count + 1, pin_locked_until = null where m.id = v_member;
    end if;
    perform private.audit_event(p_company_id, 'pin_change_refused', 'company_members', v_member, null, jsonb_build_object('locked', v_lock is not null));
    return jsonb_build_object('ok', false, 'code', 'INVALID_PIN') || case when v_lock is not null then jsonb_build_object('locked_until', v_lock) else '{}'::jsonb end;
  end if;
  if p_new_pin is not null and v_m.pos_pin_hash is not null and extensions.crypt(p_new_pin, v_m.pos_pin_hash) = v_m.pos_pin_hash then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'pin', 'code', 'same_as_pos_pin')))::text;
  end if;
  update public.company_members m
     set pin_hash = case when p_new_pin is null then null else extensions.crypt(p_new_pin, extensions.gen_salt('bf', 10)) end,
         pin_failed_count = 0, pin_locked_until = null, updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = v_member;
  perform private.audit_event(p_company_id, case when p_new_pin is null then 'pin_cleared' else 'pin_set' end, 'company_members', v_member, null, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'has_pin', p_new_pin is not null);
end $$;
revoke execute on function public.member_change_pin(uuid, text, text) from public, anon;
grant execute on function public.member_change_pin(uuid, text, text) to authenticated;

insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:member_change_pin', 'user', 5, 3600)
on conflict (scope) do nothing;

-- ================================================================ member_clear_pin
create or replace function public.member_clear_pin(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_m public.company_members%rowtype;
begin
  v_caller := private.authorize(p_company_id, 'members.manage');
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  update public.company_members m
     set pin_hash = null, pin_failed_count = 0, pin_locked_until = null, updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'pin_cleared_by_admin', 'company_members', p_member_id, null,
    jsonb_build_object('member_id', p_member_id, 'had_pin', v_m.pin_hash is not null, 'by_member_id', v_caller));
  return jsonb_build_object('ok', true, 'member_id', p_member_id, 'had_pin', v_m.pin_hash is not null);
end $$;
revoke execute on function public.member_clear_pin(uuid, uuid) from public, anon;
grant execute on function public.member_clear_pin(uuid, uuid) to authenticated;
