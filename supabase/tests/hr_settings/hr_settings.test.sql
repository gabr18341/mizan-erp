-- T005 Task 12 (migration 20270120000012): the HR settings setters the owner asked for (carry 1): hr_settings_set, leave_type_upsert,
-- department_upsert. The values stay the template's (divisor 30, overtime 1.5, late rule {grace 0, minute}, annual leave 20) until the
-- manager changes them; a change applies to future runs and to the recalculation of drafts, never to an approved run's stored lines.
--   hrs_01 hr_settings_set: values stored and audited; validation codes; rights (hr.employees.manage AND hr.payroll.view; the branch manager,
--          the accountant and an override that withdraws hr.payroll.view are refused); another company refused
--   hrs_02 an approved run keeps its stored lines after the overtime rate changes; a new draft takes the new rate
--   hrs_03 leave_type_upsert: create (auto code), rename, deactivate; annual_days moves this year's balances (refused below what is used);
--          `paid` changes pay (hr.payroll.view); the branch manager is refused; DUPLICATE code
--   hrs_04 department_upsert: create, rename, deactivate; DUPLICATE name; rights; isolation
-- Helpers are local (hrs_ prefix, not test_) so this bundle stays small.

create or replace function tests.hrs_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

create or replace function tests.hrs_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- an expression returning jsonb, as a user
create or replace function tests.hrs_as(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hrs_k(r, p_user));
  execute 'select (' || p_expr || ')::jsonb' into v;
  perform tests.as_postgres();
  return v;
end $$;

-- the error of an expression as a user (null when none)
create or replace function tests.hrs_ase(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hrs_k(r, p_user));
  v := tests.hrs_err('select ' || p_expr);
  perform tests.as_postgres();
  return v;
end $$;

-- a company through onboarding (owner `user`), branch B, members hr (all), mgr (branch manager of MAIN), acc (accountant), ext (external
-- accountant); employees e1 (MAIN) and e2 (B) at 240,000 from 2020-01-01; this month, the last one, today, the fiscal year of the last month
create or replace function tests.hrs_new(p_email text)
returns jsonb language plpgsql as $$
declare
  v_u uuid := tests.create_user(p_email);
  c uuid; m uuid; b uuid; v_tz text; v_today date; v_cm date; v_min date; v_y int; v_fy uuid;
  r jsonb; v jsonb := '{}'::jsonb; x text; e1 uuid; e2 uuid;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B', 'فرع ب') returning id into b;
  foreach x in array array['hr:hr:', 'mgr:branch_manager:MAIN', 'acc:accountant:', 'ext:external_accountant:'] loop
    v := v || jsonb_build_object(split_part(x, ':', 1), tests.create_user(split_part(x, ':', 1) || '.' || p_email));
    perform tests.add_member(c, (v ->> split_part(x, ':', 1))::uuid, split_part(x, ':', 2),
                             case when split_part(x, ':', 3) = '' then null else array[split_part(x, ':', 3)] end);
  end loop;
  select timezone into v_tz from public.companies where id = c;
  v_today := (now() at time zone v_tz)::date;
  v_cm := date_trunc('month', v_today)::date;
  select min(f.start_date) into v_min from public.fiscal_years f where f.company_id = c;
  while v_min > (v_cm - interval '1 month')::date loop
    v_y := extract(year from v_min)::int - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (c, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select c, v_fy, (make_date(v_y, 1, 1) + make_interval(months => g.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => g.n + 1))::date - 1)
      from generate_series(0, 11) as g(n);
    v_min := make_date(v_y, 1, 1);
  end loop;
  perform tests.as_user((v ->> 'hr')::uuid);
  e1 := (public.employee_upsert(c, jsonb_build_object('full_name', 'أحمد الإعدادات', 'branch_id', m, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  e2 := (public.employee_upsert(c, jsonb_build_object('full_name', 'سارة الإعدادات', 'branch_id', b, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  perform public.employee_salary_set(c, e1, jsonb_build_object('effective_from', '2020-01-01', 'basic', 240000));
  perform public.employee_salary_set(c, e2, jsonb_build_object('effective_from', '2020-01-01', 'basic', 240000));
  perform tests.as_postgres();
  return v || jsonb_build_object('user', v_u, 'company', c, 'main', m, 'b', b, 'today', v_today, 'cm', v_cm,
    'pm', (v_cm - interval '1 month')::date, 'e1', e1, 'e2', e2,
    'annual', (select id from public.leave_types where company_id = c and code = 'ANNUAL'));
end $$;

-- ------------------------------------------------------------------ hrs_01 hr_settings_set
create or replace function tests.test_hrs_01_settings_set()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrs_new('hrs01@x.test');
  o jsonb := tests.hrs_new('hrs01o@x.test');
  c uuid := tests.hrs_k(r, 'company');
  v jsonb;
begin
  return next is((select absence_divisor || ':' || overtime_rate::numeric(6,1) || ':' || (late_rule ->> 'grace_minutes') || ':' || (late_rule ->> 'unit')
                    from public.hr_settings where company_id = c), '30:1.5:0:minute', 'hrs_01: the template values until changed');
  v := tests.hrs_as(r, 'hr', format('public.hr_settings_set(%L, %L)', c,
    jsonb_build_object('absence_divisor', 26, 'overtime_rate', 2, 'late_rule', jsonb_build_object('grace_minutes', 15, 'unit', 'hour'))));
  return next is(v ->> 'absence_divisor' || ':' || (v ->> 'overtime_rate')::numeric(6,1) || ':' || (v -> 'late_rule' ->> 'grace_minutes') || ':' || (v -> 'late_rule' ->> 'unit'),
                 '26:2.0:15:hour', 'hrs_01: the result carries the stored values');
  return next is((select absence_divisor || ':' || overtime_rate::numeric(6,1) || ':' || (late_rule ->> 'grace_minutes') || ':' || (late_rule ->> 'unit')
                    from public.hr_settings where company_id = c), '26:2.0:15:hour', 'hrs_01: stored');
  -- only the keys present change
  perform tests.hrs_as(r, 'hr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('overtime_rate', 1.75)));
  return next is((select absence_divisor || ':' || overtime_rate::numeric(6,2) from public.hr_settings where company_id = c), '26:1.75',
                 'hrs_01: a key absent keeps its value');
  return next ok((select count(*) from audit.log l where l.company_id = c and l.table_name = 'hr_settings' and l.action = 'update') >= 2,
                 'hrs_01: every change is in the audit log');
  -- validation
  v := tests.hrs_ase(r, 'hr', format('public.hr_settings_set(%L, %L)', c,
    jsonb_build_object('absence_divisor', 0, 'overtime_rate', 11, 'late_rule', jsonb_build_object('grace_minutes', -1, 'unit', 'day'), 'colour', 'x')));
  return next is(v ->> 'code', 'VALIDATION_FAILED', 'hrs_01: bad values = VALIDATION_FAILED');
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field' collate "C") from jsonb_array_elements(v -> 'detail' -> 'errors') x),
                 'absence_divisor/invalid,colour/unknown,late_rule.grace_minutes/invalid,late_rule.unit/invalid,overtime_rate/invalid',
                 'hrs_01: each bad key is named');
  v := tests.hrs_ase(r, 'hr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('late_rule', jsonb_build_object('grace', 5))));
  return next is(v -> 'detail' -> 'errors' -> 0 ->> 'field', 'late_rule.grace', 'hrs_01: an unknown key of the late rule is named');
  v := tests.hrs_ase(r, 'hr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('default_present', false)));
  return next is(v -> 'detail' -> 'errors' -> 0, jsonb_build_object('field', 'default_present', 'code', 'unknown'),
                 'hrs_01: attendance by exceptions is not a setting (q6)');
  return next is((select absence_divisor from public.hr_settings where company_id = c), 26, 'hrs_01: a refused call changes nothing');
  -- rights
  v := tests.hrs_ase(r, 'mgr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('absence_divisor', 30)));
  return next is(v ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrs_01: the branch manager is refused');
  v := tests.hrs_ase(r, 'acc', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('absence_divisor', 30)));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.employees.manage',
                 'hrs_01: the accountant (payroll, no employees right) is refused');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'hr', 'hr.payroll.view', false);
  v := tests.hrs_ase(r, 'hr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('absence_divisor', 30)));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.payroll.view',
                 'hrs_01: without hr.payroll.view the values that change pay are refused');
  delete from public.company_role_overrides where company_id = c;
  v := tests.hrs_ase(o, 'hr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('absence_divisor', 30)));
  return next ok(v ->> 'code' = 'NOT_A_MEMBER', 'hrs_01: another company''s member is refused');
  return next is((select absence_divisor from public.hr_settings where company_id = c), 26, 'hrs_01: still 26');
  return next is((select absence_divisor from public.hr_settings where company_id = tests.hrs_k(o, 'company')), 30, 'hrs_01: the other company is untouched');
end $$;

-- ------------------------------------------------------------------ hrs_02 approved payroll is never rewritten
create or replace function tests.test_hrs_02_approved_untouched()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrs_new('hrs02@x.test');
  c uuid := tests.hrs_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  v_run uuid; v_run2 uuid; v_before jsonb;
begin
  perform tests.hrs_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', r ->> 'e1', 'day', pm + 3, 'status', 'present', 'overtime_hours', 2),
    jsonb_build_object('employee_id', r ->> 'e2', 'day', pm + 3, 'status', 'present', 'overtime_hours', 2))));
  v_run := (tests.hrs_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'main')) ->> 'id')::uuid;
  perform tests.hrs_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  select to_jsonb(l) into v_before from public.payroll_lines l where l.run_id = v_run;
  return next is((v_before ->> 'overtime')::numeric, 3000.00, 'hrs_02: 2 hours x 1.5 x 240,000 / 30 / 8 = 3,000 at approval');
  perform tests.hrs_as(r, 'hr', format('public.hr_settings_set(%L, %L)', c, jsonb_build_object('overtime_rate', 3, 'absence_divisor', 24)));
  return next is((select to_jsonb(l) from public.payroll_lines l where l.run_id = v_run), v_before, 'hrs_02: the approved line is unchanged');
  return next is((select status from public.payroll_runs where id = v_run), 'approved', 'hrs_02: the approved run is unchanged');
  -- a new draft (branch B) takes the new values
  v_run2 := (tests.hrs_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'b')) ->> 'id')::uuid;
  return next is((select overtime from public.payroll_lines where run_id = v_run2), 7500.00,
                 'hrs_02: a new run uses the new values: 2 hours x 3 x 240,000 / 24 / 8 = 7,500');
end $$;

-- ------------------------------------------------------------------ hrs_03 leave_type_upsert
create or replace function tests.test_hrs_03_leave_types()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrs_new('hrs03@x.test');
  c uuid := tests.hrs_k(r, 'company');
  v jsonb; v_id uuid; v_day date;
begin
  -- a leave day of this year opens the ANNUAL balance at 20 (a planned day: leave may be future)
  v_day := (r ->> 'today')::date;
  perform tests.hrs_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', r ->> 'e1', 'day', v_day, 'status', 'leave', 'leave_type_id', r ->> 'annual'))));
  return next is((select entitled::numeric(6,1) || '/' || used::numeric(6,1) from public.leave_balances where employee_id = tests.hrs_k(r, 'e1')),
                 '20.0/1.0', 'hrs_03: the template: 20 days');
  v := tests.hrs_as(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('id', r ->> 'annual', 'annual_days', 25, 'name_ar', 'إجازة سنوية')));
  return next is(v ->> 'created', 'false', 'hrs_03: an update');
  return next is((select name_ar || ':' || annual_days from public.leave_types where id = tests.hrs_k(r, 'annual')), 'إجازة سنوية:25', 'hrs_03: renamed, 25 days');
  return next is((select entitled::numeric(6,1)::text from public.leave_balances where employee_id = tests.hrs_k(r, 'e1')), '25.0',
                 'hrs_03: this year''s balance follows the new entitlement');
  v := tests.hrs_ase(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('id', r ->> 'annual', 'annual_days', 0)));
  return next is(v -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (v -> 'detail' -> 'errors' -> 0 ->> 'code') || '/' || (v -> 'detail' -> 'errors' -> 0 ->> 'used'),
                 'annual_days/below_used/1.0', 'hrs_03: an entitlement below the days already used this year is refused');
  -- a new type: auto code, unpaid needs hr.payroll.view
  v := tests.hrs_as(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('name_ar', 'حج', 'annual_days', null, 'paid', false)));
  v_id := (v ->> 'id')::uuid;
  return next is(v ->> 'code' || ':' || (v ->> 'created'), 'L001:true', 'hrs_03: a new type gets L001');
  return next is((select paid::text || ':' || coalesce(annual_days::text, '-') || ':' || is_active from public.leave_types where id = v_id), 'false:-:true',
                 'hrs_03: unpaid, no balance kept');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'hr', 'hr.payroll.view', false);
  v := tests.hrs_ase(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('id', v_id, 'paid', true)));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.payroll.view',
                 'hrs_03: whether a leave is paid changes pay: hr.payroll.view');
  return next is(tests.hrs_ase(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('id', v_id, 'name_ar', 'الحج'))), null,
                 'hrs_03: renaming needs no payroll right');
  return next is(tests.hrs_ase(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('id', v_id, 'paid', false))), null,
                 'hrs_03: paid sent unchanged needs no payroll right');
  delete from public.company_role_overrides where company_id = c;
  -- deactivate: attendance refuses it afterwards
  perform tests.hrs_as(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('id', v_id, 'is_active', false)));
  v := tests.hrs_ase(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', r ->> 'e1', 'day', v_day + 1, 'status', 'leave', 'leave_type_id', v_id))));
  return next is(v -> 'detail' -> 'errors' -> 0 ->> 'code', 'inactive', 'hrs_03: a stopped type is refused by attendance');
  -- duplicate code, validation, rights
  v := tests.hrs_ase(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('name_ar', 'أخرى', 'code', 'annual')));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:code', 'hrs_03: a code in use (any case) = DUPLICATE');
  v := tests.hrs_ase(r, 'hr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('name_ar', ' ', 'annual_days', 400)));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field' collate "C") from jsonb_array_elements(v -> 'detail' -> 'errors') x),
                 'annual_days/invalid,name_ar/required', 'hrs_03: validation');
  v := tests.hrs_ase(r, 'mgr', format('public.leave_type_upsert(%L, %L)', c, jsonb_build_object('name_ar', 'مدير')));
  return next is(v ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrs_03: the branch manager is refused');
  return next ok((select count(*) from audit.log l where l.company_id = c and l.table_name = 'leave_types') >= 3, 'hrs_03: audited');
end $$;

-- ------------------------------------------------------------------ hrs_04 department_upsert
create or replace function tests.test_hrs_04_departments()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrs_new('hrs04@x.test');
  o jsonb := tests.hrs_new('hrs04o@x.test');
  c uuid := tests.hrs_k(r, 'company');
  v jsonb; v_id uuid;
begin
  v := tests.hrs_as(r, 'hr', format('public.department_upsert(%L, %L)', c, jsonb_build_object('name_ar', 'المبيعات')));
  v_id := (v ->> 'id')::uuid;
  return next is(v ->> 'created', 'true', 'hrs_04: created');
  perform tests.hrs_as(r, 'hr', format('public.department_upsert(%L, %L)', c, jsonb_build_object('id', v_id, 'name_ar', 'قسم المبيعات')));
  return next is((select name_ar from public.departments where id = v_id), 'قسم المبيعات', 'hrs_04: renamed');
  perform tests.hrs_as(r, 'hr', format('public.department_upsert(%L, %L)', c, jsonb_build_object('id', v_id, 'is_active', false)));
  return next is((select is_active from public.departments where id = v_id), false, 'hrs_04: stopped (its employees keep it)');
  v := tests.hrs_ase(r, 'hr', format('public.department_upsert(%L, %L)', c, jsonb_build_object('name_ar', ' قسم المبيعات ')));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:name_ar', 'hrs_04: the same name (trimmed, any case) = DUPLICATE');
  v := tests.hrs_ase(r, 'hr', format('public.department_upsert(%L, %L)', c, jsonb_build_object('name_ar', '', 'x', 1)));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field' collate "C") from jsonb_array_elements(v -> 'detail' -> 'errors') x),
                 'name_ar/required,x/unknown', 'hrs_04: validation');
  v := tests.hrs_ase(r, 'mgr', format('public.department_upsert(%L, %L)', c, jsonb_build_object('name_ar', 'م')));
  return next is(v ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrs_04: the branch manager is refused');
  v := tests.hrs_ase(o, 'hr', format('public.department_upsert(%L, %L)', tests.hrs_k(o, 'company'), jsonb_build_object('id', v_id, 'name_ar', 'سرقة')));
  return next is(v ->> 'code', 'NOT_FOUND', 'hrs_04: another company''s department is not found');
  return next is((select name_ar from public.departments where id = v_id), 'قسم المبيعات', 'hrs_04: untouched');
  return next ok((select count(*) from audit.log l where l.company_id = c and l.table_name = 'departments') >= 3, 'hrs_04: audited');
end $$;
