-- N5 item 6 (nav audit A-13): public.pos_quick_buttons (20270112000006) is read by pos_bootstrap / pos_delta but had no writer.
-- New: pos_quick_buttons_set(p_company_id uuid, p_branch_id uuid, p_buttons jsonb) returns jsonb. No earlier object is changed.
-- Decisions:
--  A. Who: terminals.manage (the permission that manages the branch's devices: owner and branch_manager by default) at p_branch_id
--     (BRANCH_OUT_OF_SCOPE otherwise). Write: refused when the subscription is read-only, like every write.
--  B. Per branch (PRD 04 §5.2 «قابلة للتخصيص لكل فرع»): p_branch_id is required (branch_id/required; not_found for another company's or an
--     unknown branch; an inactive branch may still be prepared). The call REPLACES the branch's whole list: p_buttons is the ordered list
--     [{item_id, item_unit_id?, label?}], position = its index (0, 1, ...); [] clears it. Company-wide rows (branch_id null), which nothing writes,
--     are left alone. (The device stores the buttons keyed by position, so one list per branch avoids two buttons on one position.)
--  C. At most 30 buttons (the PRD names no number; the till's grid shows them in rows: buttons/too_many {max}). Each: item_id of this company
--     (item_id/required | invalid | not_found), active (item_id/inactive); item_unit_id one of that item's units (item_unit_id/invalid | not_found;
--     absent = the device's default unit for the item); label 1..40 characters trimmed, no control character or bidi override (label/invalid), absent = the item's Arabic name cut to 40
--     (the till shows the label only). The same item and unit twice = {line, field:'item_id', code:'duplicate'}. Unknown keys {line, field, code:'unknown'}.
--     Errors are VALIDATION_FAILED {errors:[{line?, field, code}]} (line = 1-based position in p_buttons).
--  D. Serialised per branch by locking the branch row FOR NO KEY UPDATE. The table's audit trigger records every row deleted and inserted; one audit
--     event pos_quick_buttons_set {branch_id, count}. Result {branch_id, buttons:[{id, item_id, item_unit_id, position, label}]} (the order the device
--     receives them; pos_bootstrap / pos_delta send them in full in quick_buttons, unchanged).
set local lock_timeout = '5s';

create or replace function public.pos_quick_buttons_set(p_company_id uuid, p_branch_id uuid, p_buttons jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  c_max constant int := 30;
  v_errors jsonb := '[]'::jsonb;
  v_b jsonb;
  v_i int := 0;
  v_k text;
  v_item public.items%rowtype;
  v_unit uuid;
  v_label text;
  v_rows jsonb := '[]'::jsonb;
  v_seen text[] := '{}';
  v_ok boolean;
begin
  perform private.authorize(p_company_id, 'terminals.manage');
  if p_branch_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'branch_id', 'code', 'required')))::text;
  end if;
  perform 1 from public.branches b where b.company_id = p_company_id and b.id = p_branch_id for no key update;
  if not found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'branch_id', 'code', 'not_found')))::text;
  end if;
  perform private.authorize(p_company_id, 'terminals.manage', p_branch_id);

  if jsonb_typeof(p_buttons) is distinct from 'array' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'buttons', 'code', 'invalid')))::text;
  elsif jsonb_array_length(p_buttons) > c_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'buttons', 'code', 'too_many', 'max', c_max)))::text;
  end if;

  for v_b in select e from jsonb_array_elements(p_buttons) e loop
    v_i := v_i + 1;
    v_item := null; v_unit := null; v_label := null; v_ok := true;
    if jsonb_typeof(v_b) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'button', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_b) k loop
      if v_k not in ('item_id', 'item_unit_id', 'label') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        v_ok := false;
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_b -> 'item_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      continue;
    elsif jsonb_typeof(v_b -> 'item_id') <> 'string' or (v_b ->> 'item_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      continue;
    end if;
    select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_b ->> 'item_id')::uuid;
    if not found then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
      continue;
    elsif not v_item.is_active then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
      v_ok := false;
    end if;
    if coalesce(jsonb_typeof(v_b -> 'item_unit_id'), 'null') <> 'null' then
      if jsonb_typeof(v_b -> 'item_unit_id') <> 'string' or (v_b ->> 'item_unit_id') !~ c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_unit_id', 'code', 'invalid');
        v_ok := false;
      else
        select u.id into v_unit from public.item_units u
         where u.company_id = p_company_id and u.item_id = v_item.id and u.id = (v_b ->> 'item_unit_id')::uuid;
        if v_unit is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_unit_id', 'code', 'not_found');
          v_ok := false;
        end if;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_b -> 'label'), 'null') <> 'null' then
      if jsonb_typeof(v_b -> 'label') = 'string' and btrim(v_b ->> 'label') <> '' and char_length(btrim(v_b ->> 'label')) <= 40
         and (v_b ->> 'label') !~ '[\x01-\x1f\x7f\u202a-\u202e\u2066-\u2069]' then   -- no control character or bidi override (review m-5)
        v_label := btrim(v_b ->> 'label');
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'label', 'code', 'invalid');
        v_ok := false;
      end if;
    end if;
    if v_ok then
      if (v_item.id::text || ':' || coalesce(v_unit::text, '')) = any (v_seen) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'duplicate');
      else
        v_seen := v_seen || (v_item.id::text || ':' || coalesce(v_unit::text, ''));
        v_rows := v_rows || jsonb_build_array(jsonb_build_object('item_id', v_item.id, 'item_unit_id', v_unit, 'position', v_i - 1,
                                                                 'label', coalesce(v_label, left(v_item.name_ar, 40))));
      end if;
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  delete from public.pos_quick_buttons q where q.company_id = p_company_id and q.branch_id = p_branch_id;
  insert into public.pos_quick_buttons (company_id, branch_id, item_id, item_unit_id, position, label, created_by, updated_by)
  select p_company_id, p_branch_id, (e ->> 'item_id')::uuid, (e ->> 'item_unit_id')::uuid, (e ->> 'position')::int, e ->> 'label', auth.uid(), auth.uid()
    from jsonb_array_elements(v_rows) e;
  perform private.audit_event(p_company_id, 'pos_quick_buttons_set', 'pos_quick_buttons', p_branch_id, null,
    jsonb_build_object('branch_id', p_branch_id, 'count', jsonb_array_length(v_rows)));

  return jsonb_build_object('branch_id', p_branch_id,
    'buttons', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'item_id', q.item_id, 'item_unit_id', q.item_unit_id, 'position', q.position,
                                                             'label', q.label) order by q.position, q.id), '[]'::jsonb)
                  from public.pos_quick_buttons q where q.company_id = p_company_id and q.branch_id = p_branch_id));
end $$;
revoke execute on function public.pos_quick_buttons_set(uuid, uuid, jsonb) from public, anon;
grant execute on function public.pos_quick_buttons_set(uuid, uuid, jsonb) to authenticated;
