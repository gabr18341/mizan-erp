-- N5 item 9: terminals.
--  * Reinstate: TRD 04 / PRD 01 do not make revocation final (pos_terminals.status pending | active | revoked; TRD 04 §6: revoking a device clears its
--    local database after the queue is uploaded). A revoked device keeps its fingerprint, so it cannot register again (DUPLICATE); the way back is
--    NEW terminal_reinstate(p_company_id uuid, p_terminal_id uuid): whoever may approve terminals (terminals.manage at the terminal's branch, a write,
--    like terminal_approve), revoked -> active under the same plan rule as an approval (max_terminals counts the active terminals; the company row
--    FOR NO KEY UPDATE serialises it: VALIDATION_FAILED max_terminals/limit), approved_by / approved_at = the reinstater, now. Already active =
--    {id, status:'active'} (idempotent); pending = VALIDATION_FAILED {field:'status', code:'pending'} (approve it instead). Unknown = NOT_FOUND. Audit
--    event 'terminal_reinstate' {branch_id, code} besides the row trigger. Result {id, status:'active'}. The device then bootstraps again.
--  * Registration survives a lost answer: terminal_register (latest body 20261126101011; same signature, rate limit, branch lock and checks) answers a
--    repeat by the SAME member for the SAME branch, device fingerprint and name while that earlier request is still PENDING with the pending terminal
--    {id, code, status:'pending', replayed:true} instead of DUPLICATE. The fingerprint stays unique per company (no rule weakened): another member,
--    another branch or name, or a terminal already active / revoked = DUPLICATE {field:'fingerprint'} as before. Change marked "N5".
set local lock_timeout = '5s';

-- ================================================================ terminal_register (latest earlier body: 20261126101011)
create or replace function public.terminal_register(
  p_company_id uuid, p_branch_id uuid, p_fingerprint text, p_name text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_fp text := btrim(coalesce(p_fingerprint, ''));
  v_name text := nullif(btrim(coalesce(p_name, '')), '');
  v_branch_code text;
  v_seq int;
  v_code text;
  v_id uuid;
  v_constraint text;
  v_tries int := 0;
  v_active boolean;
  v_prev public.pos_terminals%rowtype;   -- N5
begin
  perform private.authorize(p_company_id, 'pos.use', p_branch_id);
  perform private.hit('c:' || p_company_id::text || ':terminal_register', 30, 3600);

  if v_fp = '' or char_length(v_fp) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'fingerprint', 'code', 'invalid');
  end if;
  if v_name is not null and char_length(v_name) > 80 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- Lock the branch row: serialises code allocation per branch.
  select b.code, b.is_active into v_branch_code, v_active
    from public.branches b
   where b.company_id = p_company_id and b.id = p_branch_id
     for update;
  if v_branch_code is null then
    raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
  end if;

  if not v_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch_id', 'code', 'inactive')))::text;
  end if;

  select t.* into v_prev from public.pos_terminals t
   where t.company_id = p_company_id and t.device_fingerprint = v_fp;
  if found then
    -- N5: a lost answer. The same member registering the same device again for the same branch and name while that request is still pending gets
    -- the pending terminal back (replayed); anything else stays DUPLICATE (the one-fingerprint-per-company rule is unchanged).
    if v_prev.status = 'pending' and v_prev.branch_id = p_branch_id and v_prev.created_by = auth.uid()
       and v_prev.name = coalesce(v_name, v_prev.code) then
      return jsonb_build_object('id', v_prev.id, 'code', v_prev.code, 'status', 'pending', 'replayed', true);
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'fingerprint')::text;
  end if;

  select coalesce(max(substr(t.code, char_length(v_branch_code) + 1)::int), 0) + 1 into v_seq
    from public.pos_terminals t
   where t.company_id = p_company_id and t.branch_id = p_branch_id
     and t.code ~ ('^' || regexp_replace(v_branch_code, '([^A-Za-z0-9])', '\\\1', 'g') || '[0-9]{1,9}$');
  -- codes of terminals in other branches (e.g. B1+11 vs B11+1) may collide: skip used codes;
  -- a concurrent insert that still collides is retried (the branch lock makes this rare)
  v_id := gen_random_uuid();
  loop
    v_code := v_branch_code || v_seq;
    if not exists (select 1 from public.pos_terminals t
                    where t.company_id = p_company_id and t.code = v_code) then
      begin
        insert into public.pos_terminals (id, company_id, branch_id, code, name, status, device_fingerprint, created_by)
        values (v_id, p_company_id, p_branch_id, v_code, coalesce(v_name, v_code), 'pending', v_fp, auth.uid());
        exit;
      exception when unique_violation then
        get stacked diagnostics v_constraint = constraint_name;
        if v_constraint = 'pos_terminals_company_fingerprint_uq' then
          raise exception using errcode = 'P0001', message = 'DUPLICATE',
            detail = jsonb_build_object('field', 'fingerprint')::text;
        end if;
        v_tries := v_tries + 1;
        if v_tries > 20 then
          raise exception using errcode = 'P0001', message = 'DUPLICATE',
            detail = jsonb_build_object('field', 'code')::text;
        end if;
      end;
    end if;
    v_seq := v_seq + 1;
  end loop;

  return jsonb_build_object('id', v_id, 'code', v_code, 'status', 'pending');
end $$;
revoke execute on function public.terminal_register(uuid, uuid, text, text) from public, anon;
grant execute on function public.terminal_register(uuid, uuid, text, text) to authenticated;

-- ================================================================ terminal_reinstate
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
