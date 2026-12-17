-- T005 Task 12: the HR settings setters (إعدادات الموارد البشرية) - the smallest database half of the HR settings screen
-- (plan-T005 task-12 brief and carry item 1; docs/prd/06-hr-payroll.md §3-§5).
-- Owner decision (carry 1, 2026-12-17): the HR default values stay (annual leave 20 days, overtime 1.5, late rule {grace_minutes 0, unit
-- 'minute'}, absence divisor 30) but the manager must be able to EDIT them. Task 7 shipped no setter (its decision E / G: "no setter in this
-- task"). Task 13's performance migration, planned as 000011 then 000012, becomes 20270120000013.
-- New RPCs (added to scripts/rpc-signatures.json): hr_settings_set, leave_type_upsert, department_upsert.
-- No new table, no new column, no new policy (RLS unchanged: the three tables are read with any hr.* right, Task 7 A), no new private
-- helper, no redefined function, no new permission, no new top-level error code (VALIDATION_FAILED {field, code}, DUPLICATE {field},
-- NOT_FOUND, INSUFFICIENT_PERMISSION), no backfill. Audit: hr_settings, leave_types, departments and leave_balances carry the audit trigger
-- since Task 7 (every insert / update is in audit.log).
-- Decisions:
--  A. Rights. Every setter: hr.employees.manage (company-wide reference data, like pay_component_upsert). A value that changes pay ALSO needs
--     hr.payroll.view (Task 7 A's ruling: who writes pay must be allowed to read it): every key of hr_settings_set (the divisor, the overtime
--     rate and the late rule all enter private.payroll_run_compute), and leave_type_upsert's `paid` when it would change the stored value (an
--     unpaid leave day is deducted like an absence; a new type sent with paid false counts as a change from the default true).
--  B. Approved payroll is never rewritten (carry 1). An approved or paid run's lines are stored rows; nothing here recomputes them. A setting
--     applies to runs created afterwards and to the recalculation (and the approval) of DRAFT runs - payroll_run_approve recomputes a draft at
--     the approval instant (Task 8 F), so a draft approved after a change takes the new values. Corrections stay manual deltas (Task 8 I).
--     There is therefore nothing for these setters to refuse on that account; the screen says it in words.
--  C. hr_settings_set(p_company_id, p_settings {absence_divisor?, overtime_rate?, late_rule?: {grace_minutes?, unit?}}): only the keys present
--     change (a late_rule object merges into the stored one); absence_divisor an integer 1..31; overtime_rate a number 0..10 with at most 3
--     decimals; late_rule.grace_minutes an integer 0..240; late_rule.unit 'minute' | 'hour' (the two units Task 8 D reads). default_present is
--     NOT a setting (q6: attendance by exceptions) = {field, code:'unknown'}. Codes: {field, code: unknown | invalid}; nested keys are named
--     'late_rule.<key>'. The row is created when absent (a company made before Task 7's backfill). Result: the stored values.
--  D. leave_type_upsert(p_company_id, p_leave_type {id?, code?, name_ar, name_en?, paid?, annual_days?, is_active?}): only the keys present
--     change on update; code L001.. when absent (lock 'leave_type_code:<company>'), unique case-insensitive (DUPLICATE {field:'code'});
--     annual_days null = no balance kept, else 0..366. A change of annual_days moves the entitlement of this year's (and later) balance rows
--     of that type (the company's year, its time zone) - the owner's "20 days, editable" means this year's balances follow - and is refused
--     with {field:'annual_days', code:'below_used', used} when a balance already used more days than the new value; past years keep theirs.
--     annual_days set to null keeps the balance rows (no balance is checked any more). A stopped type (is_active false) is refused by
--     attendance_record (Task 7: leave_type_id/inactive); its past days stay. Result {id, code, created}.
--  E. department_upsert(p_company_id, p_department {id?, name_ar?, is_active?}): create, rename, stop or restart a department; the name is
--     unique trimmed and case-insensitive (DUPLICATE {field:'name_ar'}). A stopped department keeps its employees (the screen no longer
--     offers it; employee_upsert is not redefined, so a direct call may still name it - a follow-up). Result {id, created, is_active}.
--  F. Locks: hr_settings row FOR UPDATE; a leave type FOR UPDATE then its balance rows (attendance_record takes the employee, then the
--     balance row: no cycle - it never locks a leave type). A leave day recorded concurrently with an annual_days change may still open its
--     balance with the old entitlement (read committed); the next change of the type corrects it (documented, not guarded). Re-saving
--     the SAME annual_days does not correct it (an unchanged value moves no balance): change the value, or set it back afterwards.
set local lock_timeout = '5s';

-- ================================================================ hr_settings_set (A, B, C)
create or replace function public.hr_settings_set(p_company_id uuid, p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_cur public.hr_settings%rowtype;
  v_div int;
  v_otr numeric;
  v_rule jsonb;
  v_t text;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  perform private.authorize(p_company_id, 'hr.payroll.view');   -- A: every value here changes pay
  if p_settings is null or jsonb_typeof(p_settings) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'settings', 'code', 'invalid')))::text;
  end if;

  insert into public.hr_settings (company_id, created_by, updated_by) values (p_company_id, auth.uid(), auth.uid())
  on conflict (company_id) do nothing;
  select s.* into v_cur from public.hr_settings s where s.company_id = p_company_id for update of s;
  v_div := v_cur.absence_divisor; v_otr := v_cur.overtime_rate; v_rule := v_cur.late_rule;

  for v_k in select k from jsonb_object_keys(p_settings) k loop
    if v_k not in ('absence_divisor', 'overtime_rate', 'late_rule') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if p_settings ? 'absence_divisor' then
    v_t := p_settings ->> 'absence_divisor';
    if jsonb_typeof(p_settings -> 'absence_divisor') <> 'number' or v_t !~ '^[0-9]{1,2}$' or v_t::int not between 1 and 31 then
      v_errors := v_errors || jsonb_build_object('field', 'absence_divisor', 'code', 'invalid');
    else
      v_div := v_t::int;
    end if;
  end if;
  if p_settings ? 'overtime_rate' then
    v_t := p_settings ->> 'overtime_rate';
    if jsonb_typeof(p_settings -> 'overtime_rate') <> 'number' or v_t !~ '^[0-9]{1,2}(\.[0-9]{1,3})?$' or v_t::numeric > 10 then
      v_errors := v_errors || jsonb_build_object('field', 'overtime_rate', 'code', 'invalid');
    else
      v_otr := v_t::numeric;
    end if;
  end if;
  if p_settings ? 'late_rule' then
    if jsonb_typeof(p_settings -> 'late_rule') <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'late_rule', 'code', 'invalid');
    else
      for v_k in select k from jsonb_object_keys(p_settings -> 'late_rule') k loop
        if v_k not in ('grace_minutes', 'unit') then
          v_errors := v_errors || jsonb_build_object('field', 'late_rule.' || v_k, 'code', 'unknown');
        end if;
      end loop;
      if p_settings -> 'late_rule' ? 'grace_minutes' then
        v_t := p_settings -> 'late_rule' ->> 'grace_minutes';
        if jsonb_typeof(p_settings -> 'late_rule' -> 'grace_minutes') <> 'number' or v_t !~ '^[0-9]{1,3}$' or v_t::int > 240 then
          v_errors := v_errors || jsonb_build_object('field', 'late_rule.grace_minutes', 'code', 'invalid');
        else
          v_rule := v_rule || jsonb_build_object('grace_minutes', v_t::int);
        end if;
      end if;
      if p_settings -> 'late_rule' ? 'unit' then
        if jsonb_typeof(p_settings -> 'late_rule' -> 'unit') <> 'string' or (p_settings -> 'late_rule' ->> 'unit') not in ('minute', 'hour') then
          v_errors := v_errors || jsonb_build_object('field', 'late_rule.unit', 'code', 'invalid');
        else
          v_rule := v_rule || jsonb_build_object('unit', p_settings -> 'late_rule' ->> 'unit');
        end if;
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  update public.hr_settings s
     set absence_divisor = v_div, overtime_rate = v_otr, late_rule = v_rule, updated_at = now(), updated_by = auth.uid()
   where s.company_id = p_company_id
     and (s.absence_divisor, s.overtime_rate, s.late_rule) is distinct from (v_div, v_otr, v_rule);
  return jsonb_build_object('absence_divisor', v_div, 'overtime_rate', v_otr, 'late_rule', v_rule, 'default_present', v_cur.default_present);
end $$;
revoke execute on function public.hr_settings_set(uuid, jsonb) from public, anon;
grant execute on function public.hr_settings_set(uuid, jsonb) to authenticated;

-- ================================================================ leave_type_upsert (A, D, F)
create or replace function public.leave_type_upsert(p_company_id uuid, p_leave_type jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_new boolean;
  v_id uuid;
  v_cur public.leave_types%rowtype;
  v_k text;
  v_code text;
  v_name text;
  v_name_en text;
  v_paid boolean := true;
  v_days int;
  v_active boolean := true;
  v_t text;
  v_n bigint;
  v_cname text;
  v_year int;
  v_used numeric;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_leave_type is null or jsonb_typeof(p_leave_type) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'leave_type', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_leave_type -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_leave_type -> 'id') <> 'string' or (p_leave_type ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_leave_type ->> 'id')::uuid;
    select t.* into v_cur from public.leave_types t where t.company_id = p_company_id and t.id = v_id for update of t;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.name_ar; v_name_en := v_cur.name_en; v_paid := v_cur.paid; v_days := v_cur.annual_days;
    v_active := v_cur.is_active;
  else
    v_new := true;
  end if;

  for v_k in select k from jsonb_object_keys(p_leave_type) k loop
    if v_k not in ('id', 'code', 'name_ar', 'name_en', 'paid', 'annual_days', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_leave_type ? 'name_ar' then
    v_name := case when jsonb_typeof(p_leave_type -> 'name_ar') = 'string' then btrim(p_leave_type ->> 'name_ar') end;
    if v_name is null or v_name = '' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'required');
    elsif char_length(v_name) > 120 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_leave_type ? 'name_en' then
    if jsonb_typeof(p_leave_type -> 'name_en') = 'null' then
      v_name_en := null;
    elsif jsonb_typeof(p_leave_type -> 'name_en') = 'string' and char_length(btrim(p_leave_type ->> 'name_en')) <= 120 then
      v_name_en := nullif(btrim(p_leave_type ->> 'name_en'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_leave_type ? 'code' and coalesce(jsonb_typeof(p_leave_type -> 'code'), 'null') <> 'null' then
    v_code := case when jsonb_typeof(p_leave_type -> 'code') = 'string' then btrim(p_leave_type ->> 'code') end;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_leave_type ? 'annual_days' then
    v_t := p_leave_type ->> 'annual_days';
    if jsonb_typeof(p_leave_type -> 'annual_days') = 'null' then
      v_days := null;
    elsif jsonb_typeof(p_leave_type -> 'annual_days') <> 'number' or v_t !~ '^[0-9]{1,3}$' or v_t::int > 366 then
      v_errors := v_errors || jsonb_build_object('field', 'annual_days', 'code', 'invalid');
    else
      v_days := v_t::int;
    end if;
  end if;
  if p_leave_type ? 'paid' then
    if jsonb_typeof(p_leave_type -> 'paid') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'paid', 'code', 'invalid');
    else
      v_paid := (p_leave_type ->> 'paid')::boolean;
    end if;
  end if;
  if p_leave_type ? 'is_active' then
    if jsonb_typeof(p_leave_type -> 'is_active') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    else
      v_active := (p_leave_type ->> 'is_active')::boolean;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- A: whether a leave is paid enters the pay (an unpaid day is deducted)
  if v_paid is distinct from (case when v_new then true else v_cur.paid end) then
    perform private.authorize(p_company_id, 'hr.payroll.view');
  end if;

  if v_new or (p_leave_type ? 'code' and coalesce(jsonb_typeof(p_leave_type -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('leave_type_code:' || p_company_id::text, 0));
  end if;
  if v_new and v_code is null then
    select coalesce(max(substr(t.code, 2)::bigint), 0) + 1 into v_n
      from public.leave_types t where t.company_id = p_company_id and t.code ~* '^L[0-9]{1,15}$';
    v_code := 'L' || lpad(v_n::text, 3, '0');
  end if;
  if exists (select 1 from public.leave_types t where t.company_id = p_company_id and lower(t.code) = lower(v_code) and t.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- D: this year's (and later) balances follow a new entitlement; never below what is used
  if not v_new and v_days is not null and v_days is distinct from v_cur.annual_days then
    select extract(year from (now() at time zone c.timezone))::int into v_year from public.companies c where c.id = p_company_id;
    perform 1 from public.leave_balances b
     where b.company_id = p_company_id and b.leave_type_id = v_id and b.year >= v_year
     order by b.id for update of b;
    select max(b.used) into v_used from public.leave_balances b
     where b.company_id = p_company_id and b.leave_type_id = v_id and b.year >= v_year and b.used > v_days;
    if v_used is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'annual_days', 'code', 'below_used', 'used', v_used)))::text;
    end if;
    update public.leave_balances b set entitled = v_days, updated_at = now(), updated_by = auth.uid()
     where b.company_id = p_company_id and b.leave_type_id = v_id and b.year >= v_year and b.entitled <> v_days;
  end if;

  begin
    if v_new then
      insert into public.leave_types (company_id, code, name_ar, name_en, annual_days, paid, is_active, created_by, updated_by)
      values (p_company_id, v_code, v_name, v_name_en, v_days, v_paid, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.leave_types t
         set code = v_code, name_ar = v_name, name_en = v_name_en, annual_days = v_days, paid = v_paid, is_active = v_active,
             updated_at = now(), updated_by = auth.uid()
       where t.company_id = p_company_id and t.id = v_id
         and (t.code, t.name_ar, t.name_en, t.annual_days, t.paid, t.is_active) is distinct from (v_code, v_name, v_name_en, v_days, v_paid, v_active);
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'leave_types_company_code_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end;
  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new);
end $$;
revoke execute on function public.leave_type_upsert(uuid, jsonb) from public, anon;
grant execute on function public.leave_type_upsert(uuid, jsonb) to authenticated;

-- ================================================================ department_upsert (A, E)
create or replace function public.department_upsert(p_company_id uuid, p_department jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_new boolean;
  v_id uuid;
  v_cur public.departments%rowtype;
  v_k text;
  v_name text;
  v_active boolean := true;
  v_cname text;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_department is null or jsonb_typeof(p_department) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'department', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_department -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_department -> 'id') <> 'string' or (p_department ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_department ->> 'id')::uuid;
    select d.* into v_cur from public.departments d where d.company_id = p_company_id and d.id = v_id for update of d;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_name := v_cur.name_ar; v_active := v_cur.is_active;
  else
    v_new := true;
  end if;

  for v_k in select k from jsonb_object_keys(p_department) k loop
    if v_k not in ('id', 'name_ar', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_department ? 'name_ar' then
    v_name := case when jsonb_typeof(p_department -> 'name_ar') = 'string' then btrim(p_department ->> 'name_ar') end;
    if v_name is null or v_name = '' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'required');
    elsif char_length(v_name) > 120 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_department ? 'is_active' then
    if jsonb_typeof(p_department -> 'is_active') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    else
      v_active := (p_department ->> 'is_active')::boolean;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if exists (select 1 from public.departments d where d.company_id = p_company_id and lower(btrim(d.name_ar)) = lower(v_name) and d.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;

  begin
    if v_new then
      insert into public.departments (company_id, name_ar, is_active, created_by, updated_by)
      values (p_company_id, v_name, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.departments d
         set name_ar = v_name, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where d.company_id = p_company_id and d.id = v_id and (d.name_ar, d.is_active) is distinct from (v_name, v_active);
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'departments_company_name_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;
  return jsonb_build_object('id', v_id, 'created', v_new, 'is_active', v_active);
end $$;
revoke execute on function public.department_upsert(uuid, jsonb) from public, anon;
grant execute on function public.department_upsert(uuid, jsonb) to authenticated;
