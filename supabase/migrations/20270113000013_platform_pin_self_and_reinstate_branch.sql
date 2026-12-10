-- N6 item 3, two rulings on N5 re-review minors (controller, 2026-12-10):
--  * m-D: member_clear_pin (latest body 20270113000007) refuses clearing the caller's OWN approval PIN: VALIDATION_FAILED {field:'member_id',
--    code:'self'} (use member_change_pin with the current PIN). Otherwise unchanged (members.manage, NOT_FOUND, audit, result).
--  * m-F: terminal_reinstate (latest body 20270113000009) refuses a revoked terminal whose branch is not active: VALIDATION_FAILED
--    {field:'branch_id', code:'inactive'} (checked after the active / pending answers, before the plan rule). Otherwise unchanged.
--  * fix round 1 (review minor 9, parity): member_clear_pos_pin (latest body 20270112000006) refuses the caller's OWN POS PIN the same way
--    (member_id/self: change it with pos_pin_set and the current PIN).
-- Same signatures, security definer, search_path and grants; changes marked "N6".
set local lock_timeout = '5s';

-- ================================================================ member_clear_pin (latest earlier body: 20270113000007)
create or replace function public.member_clear_pin(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_m public.company_members%rowtype;
begin
  v_caller := private.authorize(p_company_id, 'members.manage');
  -- N6: never one's own PIN (the change with the current PIN is member_change_pin)
  if p_member_id = v_caller then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'self')))::text;
  end if;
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

-- ================================================================ terminal_reinstate (latest earlier body: 20270113000009)
create or replace function public.terminal_reinstate(p_company_id uuid, p_terminal_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_t public.pos_terminals%rowtype;
  v_max_terminals int;
begin
  perform private.authorize(p_company_id, 'terminals.manage');
  -- the company row first (as the plan rule of terminal_approve), then the terminal
  select c.max_terminals into v_max_terminals from public.companies c where c.id = p_company_id for no key update;
  select t.* into v_t from public.pos_terminals t where t.id = p_terminal_id and t.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'terminals.manage', v_t.branch_id);
  if v_t.status = 'active' then
    return jsonb_build_object('id', p_terminal_id, 'status', 'active');
  elsif v_t.status = 'pending' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'pending')))::text;
  end if;
  -- N6: never into a branch that is not active (the device could not bootstrap there)
  if not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = v_t.branch_id and b.is_active) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'branch_id', 'code', 'inactive')))::text;
  end if;
  if v_max_terminals is not null
     and (select count(*) from public.pos_terminals t where t.company_id = p_company_id and t.status = 'active') >= v_max_terminals then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'max_terminals', 'code', 'limit')))::text;
  end if;
  update public.pos_terminals t
     set status = 'active', approved_by = auth.uid(), approved_at = now(), updated_at = now(), updated_by = auth.uid()
   where t.id = p_terminal_id and t.company_id = p_company_id;
  perform private.audit_event(p_company_id, 'terminal_reinstate', 'pos_terminals', p_terminal_id, v_t.code,
    jsonb_build_object('branch_id', v_t.branch_id, 'code', v_t.code));
  return jsonb_build_object('id', p_terminal_id, 'status', 'active');
end $$;
revoke execute on function public.terminal_reinstate(uuid, uuid) from public, anon;
grant execute on function public.terminal_reinstate(uuid, uuid) to authenticated;

-- ================================================================ member_clear_pos_pin (latest earlier body: 20270112000006)
create or replace function public.member_clear_pos_pin(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_m public.company_members%rowtype;
begin
  v_caller := private.authorize(p_company_id, 'members.manage');
  -- N6: never one's own POS PIN (it is also the supervisor's device-approval credential; change it with pos_pin_set and the current PIN)
  if p_member_id = v_caller then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'self')))::text;
  end if;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  update public.company_members m
     set pos_pin_hash = null, pos_pin_failed_count = 0, pos_pin_locked_until = null, updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'pos_pin_cleared_by_admin', 'company_members', p_member_id, null,
    jsonb_build_object('member_id', p_member_id, 'had_pos_pin', v_m.pos_pin_hash is not null, 'by_member_id', v_caller));
  return jsonb_build_object('ok', true, 'member_id', p_member_id, 'had_pos_pin', v_m.pos_pin_hash is not null);
end $$;
revoke execute on function public.member_clear_pos_pin(uuid, uuid) from public, anon;
grant execute on function public.member_clear_pos_pin(uuid, uuid) to authenticated;
