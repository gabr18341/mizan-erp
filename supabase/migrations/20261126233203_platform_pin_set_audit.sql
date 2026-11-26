-- Final review I1(b): member_set_pin writes an explicit 'pin_set' audit event.
-- Signature, security definer, search_path and VOLATILE are unchanged. No PIN and no hash are logged.

create or replace function public.member_set_pin(p_company_id uuid, p_pin text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
begin
  v_member := private.authorize(p_company_id, null, null, true);

  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'pin', 'code', 'invalid')))::text;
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
