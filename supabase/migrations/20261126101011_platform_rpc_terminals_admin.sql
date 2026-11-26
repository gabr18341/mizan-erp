-- Task 9: POS terminal RPCs (TRD 03) and platform-admin RPCs (admin_*).
-- Terminal RPCs call private.authorize first and filter by p_company_id explicitly.
-- admin_* RPCs are exempt from authorize (invariant 07 by name): they check platform_admins instead.

-- One fingerprint per company (a device registers once). Partial: legacy/NULL fingerprints allowed.
create unique index pos_terminals_company_fingerprint_uq
  on public.pos_terminals (company_id, device_fingerprint) where device_fingerprint is not null;

-- ================================================================ terminal_register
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

  if exists (select 1 from public.pos_terminals t
              where t.company_id = p_company_id and t.device_fingerprint = v_fp) then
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

-- ================================================================ terminal_approve / terminal_revoke
create or replace function public.terminal_approve(p_company_id uuid, p_terminal_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_t public.pos_terminals%rowtype;
begin
  perform private.authorize(p_company_id, 'terminals.manage');   -- membership + permission first
  select t.* into v_t from public.pos_terminals t
   where t.id = p_terminal_id and t.company_id = p_company_id
     for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'terminals.manage', v_t.branch_id);   -- branch scope

  if v_t.status = 'revoked' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'status', 'code', 'revoked')))::text;
  end if;
  if v_t.status = 'pending' then
    update public.pos_terminals t
       set status = 'active', approved_by = auth.uid(), approved_at = now(),
           updated_at = now(), updated_by = auth.uid()
     where t.id = p_terminal_id and t.company_id = p_company_id;
  end if;
  return jsonb_build_object('id', p_terminal_id, 'status', 'active');
end $$;

create or replace function public.terminal_revoke(p_company_id uuid, p_terminal_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_t public.pos_terminals%rowtype;
begin
  -- p_write false: a lost or stolen device can be revoked even on a read-only/suspended company
  perform private.authorize(p_company_id, 'terminals.manage', null, false);
  select t.* into v_t from public.pos_terminals t
   where t.id = p_terminal_id and t.company_id = p_company_id
     for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'terminals.manage', v_t.branch_id, false);

  if v_t.status <> 'revoked' then
    update public.pos_terminals t
       set status = 'revoked', updated_at = now(), updated_by = auth.uid()
     where t.id = p_terminal_id and t.company_id = p_company_id;
  end if;
  return jsonb_build_object('id', p_terminal_id, 'status', 'revoked');
end $$;

-- ================================================================ admin_company_list
-- p_filters: {status?, q?, limit? (1..100, default 50), after_name?, after_id?}. Keyset on (name, id).
create or replace function public.admin_company_list(p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_status text;
  v_q text;
  v_limit int;
  v_after_name text;
  v_after_id uuid;
  v_rows jsonb;
  v_next jsonb := null;
  v_count int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;

  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  begin
    v_status := nullif(v_f ->> 'status', '');
    v_q := nullif(btrim(coalesce(v_f ->> 'q', '')), '');
    v_limit := coalesce((v_f ->> 'limit')::int, 50);
    v_after_name := v_f ->> 'after_name';
    v_after_id := nullif(v_f ->> 'after_id', '')::uuid;
    if v_limit < 1 or v_limit > 100
       or (v_status is not null and v_status not in ('trial', 'active', 'past_due', 'read_only', 'suspended'))
       or (v_q is not null and char_length(v_q) > 100)
       or ((v_after_name is null) <> (v_after_id is null)) then
      raise invalid_parameter_value;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.name, x.id), '[]'::jsonb), count(*) into v_rows, v_count
    from (
      select c.id, c.name, c.status, c.plan_code, c.trial_ends_at, c.subscription_ends_at, c.max_branches
        from public.companies c
       where (v_status is null or c.status = v_status)
         and (v_q is null or c.name ilike '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%')
         and (v_after_id is null or (c.name, c.id) > (v_after_name, v_after_id))
       order by c.name, c.id
       limit v_limit + 1
    ) x;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;   -- drop the probe row
    v_next := jsonb_build_object('after_name', v_rows -> (v_limit - 1) ->> 'name',
                                 'after_id', v_rows -> (v_limit - 1) ->> 'id');
  end if;
  return jsonb_build_object('items', v_rows, 'next', v_next);
end $$;

-- ================================================================ admin_subscription_activate
create or replace function public.admin_subscription_activate(
  p_company_id uuid, p_plan_code text, p_months int, p_payment_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_plan public.plans%rowtype;
  v_note text := nullif(btrim(coalesce(p_payment_note, '')), '');
  v_ends timestamptz;
  v_errors jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;

  if p_months is null or p_months < 1 or p_months > 36 then
    v_errors := v_errors || jsonb_build_object('field', 'months', 'code', 'invalid');
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    v_errors := v_errors || jsonb_build_object('field', 'payment_note', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select p.* into v_plan from public.plans p where p.code = p_plan_code and p.is_active;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'plan_code')::text;
  end if;

  perform 1 from public.companies c where c.id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'company_id')::text;
  end if;

  v_ends := now() + make_interval(months => p_months);
  update public.companies c
     set status = 'active', plan_code = v_plan.code, subscription_ends_at = v_ends,
         max_branches = v_plan.max_branches, updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id;

  insert into public.subscription_events (company_id, event, plan_code, period_start, period_end, payment_note, created_by)
  values (p_company_id, 'activated', v_plan.code, current_date, v_ends::date, v_note, auth.uid());

  return jsonb_build_object('company_id', p_company_id, 'status', 'active', 'plan_code', v_plan.code,
                            'subscription_ends_at', v_ends, 'max_branches', v_plan.max_branches);
end $$;

-- ================================================================ admin_subscription_extend
-- Extends from greatest(subscription_ends_at, now()). Needs a plan (company was activated before).
-- A suspended company stays suspended (use admin_subscription_activate to reinstate it).
create or replace function public.admin_subscription_extend(
  p_company_id uuid, p_months int, p_payment_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_c public.companies%rowtype;
  v_note text := nullif(btrim(coalesce(p_payment_note, '')), '');
  v_start timestamptz;
  v_ends timestamptz;
  v_status text;
  v_errors jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;

  if p_months is null or p_months < 1 or p_months > 36 then
    v_errors := v_errors || jsonb_build_object('field', 'months', 'code', 'invalid');
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    v_errors := v_errors || jsonb_build_object('field', 'payment_note', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select c.* into v_c from public.companies c where c.id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'company_id')::text;
  end if;
  if v_c.plan_code is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'plan_code', 'code', 'required')))::text;
  end if;

  v_start := greatest(coalesce(v_c.subscription_ends_at, now()), now());
  v_ends := v_start + make_interval(months => p_months);
  v_status := case when v_c.status = 'suspended' then 'suspended' else 'active' end;

  update public.companies c
     set subscription_ends_at = v_ends, status = v_status, updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id;

  insert into public.subscription_events (company_id, event, plan_code, period_start, period_end, payment_note, created_by)
  values (p_company_id, 'extended', v_c.plan_code, v_start::date, v_ends::date, v_note, auth.uid());

  return jsonb_build_object('company_id', p_company_id, 'status', v_status, 'plan_code', v_c.plan_code,
                            'subscription_ends_at', v_ends, 'max_branches', v_c.max_branches);
end $$;

-- ================================================================ admin_company_suspend
create or replace function public.admin_company_suspend(p_company_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_plan text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;

  if v_reason is null or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select c.plan_code into v_plan from public.companies c where c.id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'company_id')::text;
  end if;

  update public.companies c set status = 'suspended', updated_at = now(), updated_by = auth.uid() where c.id = p_company_id;
  insert into public.subscription_events (company_id, event, plan_code, payment_note, created_by)
  values (p_company_id, 'suspended', v_plan, v_reason, auth.uid());

  return jsonb_build_object('company_id', p_company_id, 'status', 'suspended');
end $$;

-- ================================================================ grants (only the functions created here)
revoke execute on function public.terminal_register(uuid, uuid, text, text) from public, anon;
revoke execute on function public.terminal_approve(uuid, uuid) from public, anon;
revoke execute on function public.terminal_revoke(uuid, uuid) from public, anon;
revoke execute on function public.admin_company_list(jsonb) from public, anon;
revoke execute on function public.admin_subscription_activate(uuid, text, int, text) from public, anon;
revoke execute on function public.admin_subscription_extend(uuid, int, text) from public, anon;
revoke execute on function public.admin_company_suspend(uuid, text) from public, anon;

grant execute on function public.terminal_register(uuid, uuid, text, text) to authenticated;
grant execute on function public.terminal_approve(uuid, uuid) to authenticated;
grant execute on function public.terminal_revoke(uuid, uuid) to authenticated;
grant execute on function public.admin_company_list(jsonb) to authenticated;
grant execute on function public.admin_subscription_activate(uuid, text, int, text) to authenticated;
grant execute on function public.admin_subscription_extend(uuid, int, text) to authenticated;
grant execute on function public.admin_company_suspend(uuid, text) to authenticated;
