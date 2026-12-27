-- T005 Task 7 (migration 20270120000007): core HR - employees, salary and pay components, exception attendance, leave balances, advances,
-- the employee import, the employee party check.
--   hrc_01 isolation: companies (RLS, RPC) and branches; who reads what; the onboarding setup (hr_settings, leave types, pay component template)
--   hrc_02 the branch manager records attendance in his branch (BRANCH_OUT_OF_SCOPE in another) and reads 0 salary / component rows
--   hrc_03 attendance by exceptions: the same (employee, day) twice = an update; a plain present day clears it; row errors; the import
--   hrc_04 a leave beyond the balance is refused and the whole batch rolls back; a changed leave day gives its day back
--   hrc_05 an advance of 300,000 in 3 installments = 3 x 100,000; one payment voucher and one entry Dr 1151 (party = the employee) / Cr box;
--          replay / DUPLICATE / conflict; installment_amount; ended employee; postpone; the voucher's cancel cancels the advance
--   hrc_06 a member linked to two employees = DUPLICATE; a member of another company = not_found
--   hrc_07 a random employee party is refused (voucher, journal, opening rows, the journal line trigger); a real one is accepted
--   hrc_08 the employee import (validate / apply / replay / rights)
--   hrc_09 the role grant and the HR setup exist once (the backfill's re-run without change is CI db-upgrade's check)
--   hrc_10 salary and components: USD salary, a new start closes the earlier component row, pay_component_upsert's account rules
--   hrc_11 (fix round 1, I3) audit_log_list hides salary / component rows without hr.payroll.view and advance rows without an advance right
-- Helpers are local (not test_-prefixed) so this bundle stays small.

-- {code, detail} of the exception a statement raises (null when none)
create or replace function tests.hrc_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

create or replace function tests.hrc_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- a company through onboarding (owner `user`), a second branch B, members: hr (all), hrb (hr of B), mgr (branch manager of MAIN),
-- cs (cashier of MAIN), acc (accountant); employees e1 (MAIN) and e2 (B), hired 2020-01-01, created by hr
create or replace function tests.hrc_new(p_email text)
returns jsonb language plpgsql as $$
declare
  v_u uuid := tests.create_user(p_email);
  c uuid; m uuid; b uuid; v_tz text;
  r jsonb; v_hr uuid; v_hrb uuid; v_mgr uuid; v_cs uuid; v_acc uuid; v_csm uuid; e1 uuid; e2 uuid;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B', 'فرع ب') returning id into b;
  v_hr := tests.create_user('hr.' || p_email); perform tests.add_member(c, v_hr, 'hr', null);
  v_hrb := tests.create_user('hrb.' || p_email); perform tests.add_member(c, v_hrb, 'hr', array['B']);
  v_mgr := tests.create_user('mgr.' || p_email); perform tests.add_member(c, v_mgr, 'branch_manager', array['MAIN']);
  v_cs := tests.create_user('cs.' || p_email); v_csm := tests.add_member(c, v_cs, 'cashier', array['MAIN']);
  v_acc := tests.create_user('acc.' || p_email); perform tests.add_member(c, v_acc, 'accountant', null);
  select timezone into v_tz from public.companies where id = c;
  perform tests.as_user(v_hr);
  e1 := (public.employee_upsert(c, jsonb_build_object('full_name', 'أحمد علي', 'branch_id', m, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  e2 := (public.employee_upsert(c, jsonb_build_object('full_name', 'سارة محمد', 'branch_id', b, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  perform tests.as_postgres();
  return jsonb_build_object('user', v_u, 'company', c, 'main', m, 'b', b, 'hr', v_hr, 'hrb', v_hrb, 'mgr', v_mgr, 'cs', v_cs, 'csm', v_csm,
    'acc', v_acc, 'e1', e1, 'e2', e2, 'today', (now() at time zone v_tz)::date,
    'box', (select id from public.cash_accounts where company_id = c and branch_id = m and currency = 'SDG' limit 1),
    'annual', (select id from public.leave_types where company_id = c and code = 'ANNUAL'),
    'unpaid', (select id from public.leave_types where company_id = c and code = 'UNPAID'));
end $$;

-- a statement as a user, its error (null when none)
create or replace function tests.hrc_as(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hrc_k(r, p_user));
  v := tests.hrc_err(p_sql);
  perform tests.as_postgres();
  return v;
end $$;

-- attendance_record as a user
create or replace function tests.hrc_att(r jsonb, p_user text, p_rows jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hrc_k(r, p_user));
  v := public.attendance_record(tests.hrc_k(r, 'company'), p_rows);
  perform tests.as_postgres();
  return v;
end $$;

-- the invariants proved after each scenario: one entry per posted voucher, every entry balances, every employee_advances line names an
-- employee that exists, the ap lines name a supplier, the advance schedule sums to the amount
create or replace function tests.hrc_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from public.vouchers v
                   where v.company_id = p_company and v.status <> 'draft'
                     and (select count(*) from public.journal_entries e where e.company_id = p_company and e.source_type = 'voucher'
                                                                          and e.source_id = v.id and e.id = v.journal_entry_id) <> 1), 0,
                 p_label || 'every posted voucher has exactly one voucher entry');
  return next is((select count(*)::int from public.journal_entries e
                   where e.company_id = p_company
                     and (select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.company_id = p_company and l.entry_id = e.id) <> 0), 0,
                 p_label || 'every entry balances');
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.company_id = p_company and a.system_key = 'employee_advances'
                     and (l.party_type is distinct from 'employee'
                          or not exists (select 1 from public.employees e where e.company_id = l.company_id and e.id = l.party_id))), 0,
                 p_label || 'every employee_advances (1151) line names an existing employee');
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.company_id = p_company and a.system_key = 'ap' and l.party_id is null), 0,
                 p_label || 'every ap line names its supplier');
  return next is((select count(*)::int from public.employee_advances a
                   where a.company_id = p_company
                     and a.amount <> (select sum(i.amount) from public.advance_installments i
                                       where i.company_id = p_company and i.advance_id = a.id and i.status <> 'postponed')), 0,
                 p_label || 'every advance: its scheduled + deducted installments sum to its amount');
end $$;

-- ------------------------------------------------------------------ hrc_01 isolation and the onboarding setup
create or replace function tests.test_hrc_01_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc01@x.test');
  o jsonb := tests.hrc_new('hrc01o@x.test');
  c uuid := tests.hrc_k(r, 'company');
  e jsonb;
begin
  -- the onboarding setup (J)
  return next is((select absence_divisor || ':' || default_present || ':' || overtime_rate::numeric(6,1) from public.hr_settings where company_id = c),
                 '30:true:1.5', 'onboarding: hr_settings (divisor 30, present by default)');
  return next is((select string_agg(p.code || ':' || p.kind || ':' || p.rate::numeric(5,1) || ':' || coalesce(x.code, '-') || '/' || coalesce(y.code, '-'), ' '
                                    order by p.code collate "C")
                    from public.pay_components p
                    left join public.accounts x on x.company_id = p.company_id and x.id = p.expense_account_id
                    left join public.accounts y on y.company_id = p.company_id and y.id = p.liability_account_id
                   where p.company_id = c),
                 'HOUSING:allowance:0.0:5212/- INCOME_TAX:deduction:0.0:-/2133 SI_EMPLOYEE:deduction:0.0:-/2125 '
                 || 'SI_EMPLOYER:employer_contribution:0.0:5213/2125 TRANSPORT:allowance:0.0:5212/-',
                 'onboarding: the pay component template at rate 0 on 5212 / 2125 / 5213 / 2133');
  return next is((select string_agg(code || ':' || coalesce(annual_days::text, '-') || ':' || paid, ' ' order by code collate "C")
                    from public.leave_types where company_id = c),
                 'ANNUAL:20:true SICK:-:true UNPAID:-:false', 'onboarding: three leave types');

  -- another company: no row, no RPC
  perform tests.as_user(tests.hrc_k(o, 'user'));
  return next is((select count(*)::int from public.employees where company_id = c), 0, 'another company''s owner reads none of our employees');
  return next is((select count(*)::int from public.pay_components where company_id = c), 0, '... nor our pay components');
  return next is((select count(*)::int from public.employees), 2, '... and reads his own two');
  perform tests.as_postgres();
  e := tests.hrc_as(o, 'user', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c,
         jsonb_build_object('id', r ->> 'e1', 'full_name', 'x')));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'another company cannot write our employee');
  e := tests.hrc_as(o, 'user', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c,
         jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e1', 'day', '2025-03-01', 'status', 'absent'))));
  return next is(e ->> 'code', 'NOT_A_MEMBER', '... nor record his attendance');
  -- our employee in the other company's call
  e := tests.hrc_as(o, 'user', format($q$select public.attendance_record(%L, %L::jsonb)$q$, tests.hrc_k(o, 'company'),
         jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e1', 'day', '2025-03-01', 'status', 'absent'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_found', 'another company''s attendance does not find our employee');

  -- branches: the hr of B reads B only, cannot create an employee in MAIN
  perform tests.as_user(tests.hrc_k(r, 'hrb'));
  return next is((select string_agg(full_name, ',') from public.employees where company_id = c), 'سارة محمد', 'the hr of B reads the employee of B only');
  perform tests.as_postgres();
  e := tests.hrc_as(r, 'hrb', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c,
         jsonb_build_object('full_name', 'س', 'branch_id', r ->> 'main', 'hired_on', '2024-01-01')));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the hr of B cannot add an employee to MAIN');
  e := tests.hrc_as(r, 'hrb', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c,
         jsonb_build_object('id', r ->> 'e2', 'branch_id', r ->> 'main')));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor move his employee to MAIN');
  -- a cashier holds no hr right: reads nothing, writes nothing
  perform tests.as_user(tests.hrc_k(r, 'cs'));
  return next is((select count(*)::int from public.employees), 0, 'a cashier reads no employee');
  return next is((select count(*)::int from public.hr_settings), 0, '... nor the hr settings');
  perform tests.as_postgres();
  e := tests.hrc_as(r, 'cs', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c,
         jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e1', 'day', '2025-03-01', 'status', 'absent'))));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.attendance.manage', 'a cashier cannot record attendance');
  -- the audit trail of an employee
  return next ok(exists (select 1 from audit.log where company_id = c and table_name = 'employees' and record_id = tests.hrc_k(r, 'e1')),
                 'an employee row is audited');
  return query select * from tests.hrc_ties(c, 'hrc_01: ');
end $$;

-- ------------------------------------------------------------------ hrc_02 the branch manager
create or replace function tests.test_hrc_02_branch_manager()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc02@x.test');
  c uuid := tests.hrc_k(r, 'company');
  e jsonb; v jsonb;
begin
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_salary_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('effective_from', '2020-01-01', 'basic', 300000));
  perform public.employee_component_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object(
    'component_id', (select id from public.pay_components where company_id = c and code = 'HOUSING'), 'rate', 10, 'effective_from', '2020-01-01'));
  perform tests.as_postgres();

  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e1', 'day', '2025-03-02', 'status', 'absent')));
  return next is((v ->> 'created')::int, 1, 'the branch manager records an absence in his branch');
  return next is((select status || ':' || source from public.attendance_days where company_id = c and employee_id = tests.hrc_k(r, 'e1')),
                 'absent:manual', '... stored as a manual exception');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c,
         jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e2', 'day', '2025-03-02', 'status', 'absent'))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'another branch''s employee: BRANCH_OUT_OF_SCOPE');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c,
         jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e1', 'day', '2025-03-03', 'status', 'absent'),
                           jsonb_build_object('employee_id', r ->> 'e2', 'day', '2025-03-03', 'status', 'absent'))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... also mixed with his own (nothing written)');
  return next is((select count(*)::int from public.attendance_days where company_id = c and day = '2025-03-03'), 0, '... no row of that batch');

  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.advance_create(c, jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', r ->> 'e1', 'amount', 1000, 'installments', 2,
    'start_month', to_char((r ->> 'today')::date + 31, 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
  return next is((select count(*)::int from public.employee_advances where company_id = c) || ':' || (select count(*)::int from public.advance_installments where company_id = c)
                 || ':' || (select count(*)::int from public.pay_components where company_id = c), '1:2:5', 'the hr role reads the advance, its installments, the components');
  perform tests.as_user(tests.hrc_k(r, 'mgr'));
  return next is((select count(*)::int from public.employee_advances), 0, 'fix round 1 (I2): the branch manager reads 0 advances');
  return next is((select count(*)::int from public.advance_installments), 0, '... 0 installments');
  return next is((select count(*)::int from public.pay_components), 0, '... and 0 pay components (m3)');
  return next is((select count(*)::int from public.employee_salary), 0, 'the branch manager reads 0 employee_salary rows (q9)');
  return next is((select count(*)::int from public.employee_components), 0, '... and 0 employee_components rows');
  return next is((select string_agg(full_name, ',') from public.employees), 'أحمد علي', '... he reads the employees of his branch only');
  return next is((select count(*)::int from public.attendance_days), 1, '... and their attendance');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  return next is((select count(*)::int from public.employee_salary where company_id = c), 1, 'the hr role reads the salary');
  perform tests.as_user(tests.hrc_k(r, 'acc'));
  return next is((select count(*)::int from public.employee_salary where company_id = c), 1, 'the accountant (hr.payroll.view) reads the salary');
  perform tests.as_postgres();
  e := tests.hrc_as(r, 'mgr', format($q$select public.employee_salary_set(%L, %L, %L::jsonb)$q$, c, r ->> 'e1',
         jsonb_build_object('effective_from', '2021-01-01', 'basic', 1)));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.employees.manage', 'the branch manager cannot set a salary');
  -- the grant is revocable: without it the branch manager records nothing
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'hr.attendance.manage', false);
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c,
         jsonb_build_array(jsonb_build_object('employee_id', r ->> 'e1', 'day', '2025-03-04', 'status', 'absent'))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'an owner override removes the branch manager''s attendance right');
  return query select * from tests.hrc_ties(c, 'hrc_02: ');
end $$;

-- ------------------------------------------------------------------ hrc_03 attendance by exceptions
create or replace function tests.test_hrc_03_attendance_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc03@x.test');
  c uuid := tests.hrc_k(r, 'company');
  e1 text := r ->> 'e1';
  v jsonb; e jsonb; d date := (r ->> 'today')::date;
begin
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-01', 'status', 'absent')));
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-01', 'status', 'present', 'late_minutes', 15)));
  return next is(v -> 'results' -> 0 ->> 'action', 'updated', 'the same employee and day again = an update');
  return next is((select count(*)::int || ':' || max(status) || ':' || max(late_minutes) from public.attendance_days where company_id = c and employee_id = e1::uuid),
                 '1:present:15', '... one row: present, 15 minutes late');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-01', 'status', 'present', 'late_minutes', 15)));
  return next is(v -> 'results' -> 0 ->> 'action', 'unchanged', 'the same row a third time changes nothing');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-01', 'status', 'present', 'overtime_hours', 2.5)));
  return next is((select late_minutes || ':' || overtime_hours from public.attendance_days where company_id = c and employee_id = e1::uuid),
                 '0:2.50', 'overtime in hours replaces the lateness');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-01', 'status', 'present')));
  return next is(v -> 'results' -> 0 ->> 'action', 'cleared', 'a plain present day clears the exception (q6: present is the default)');
  return next is((select count(*)::int from public.attendance_days where company_id = c), 0, '... no row is kept');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-02', 'status', 'present')));
  return next is(v -> 'results' -> 0 ->> 'action', 'unchanged', 'a plain present day with nothing recorded writes nothing');

  -- row errors (all reported, nothing written)
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2019-12-31', 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 3)::text, 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', '2025-04-05', 'status', 'absent', 'late_minutes', 5),
         jsonb_build_object('employee_id', e1, 'day', '2025-04-06', 'status', 'leave'),
         jsonb_build_object('employee_id', gen_random_uuid(), 'day', '2025-04-07', 'status', 'absent'))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(
                   jsonb_build_object('row', 3, 'field', 'late_minutes', 'code', 'not_allowed'),
                   jsonb_build_object('row', 4, 'field', 'leave_type_id', 'code', 'required')),
                 'shape errors first, with their rows');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2019-12-31', 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 3)::text, 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 3)::text, 'status', 'absent'),
         jsonb_build_object('employee_id', gen_random_uuid(), 'day', '2025-04-07', 'status', 'absent'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 '3:day/duplicate_row', 'the same employee and day twice in one batch');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2019-12-31', 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 3)::text, 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 3)::text, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'),
         jsonb_build_object('employee_id', gen_random_uuid(), 'day', '2025-04-07', 'status', 'absent'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 '3:day/duplicate_row', '... whatever the status');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2019-12-31', 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 3)::text, 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', (d + 4)::text, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'),
         jsonb_build_object('employee_id', gen_random_uuid(), 'day', '2025-04-07', 'status', 'absent'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 '1:day/before_hire 2:day/future 4:employee_id/not_found',
                 'state errors: before the hire date, an absence in the future (a planned leave is fine), an unknown employee');
  return next is((select count(*)::int from public.attendance_days where company_id = c), 0, 'nothing of a refused batch is written');
  -- an ended employee: nothing after his last day
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', e1, 'ended_on', '2025-04-30'));
  perform tests.as_postgres();
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2025-05-01', 'status', 'absent'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'after_end', 'no attendance after the end of service');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-04-30', 'status', 'absent')));
  return next is((v ->> 'created')::int, 1, '... his last day is still recorded');

  -- the import: employee and leave type by code, the same rules, source import, atomic
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  v := public.attendance_import(c, jsonb_build_object('file_name', 'device.csv', 'rows', jsonb_build_array(
          jsonb_build_object('employee_code', (select code from public.employees where id = tests.hrc_k(r, 'e2')), 'day', '2025-04-10', 'status', 'leave',
                             'leave_type_code', 'unpaid'),
          jsonb_build_object('employee_id', e1, 'day', '2025-04-30', 'status', 'present', 'late_minutes', 30))));
  perform tests.as_postgres();
  return next is((v ->> 'created')::int || ':' || (v ->> 'updated')::int || ':' || (v ->> 'source'), '1:1:import', 'the import upserts with source import');
  return next is((select string_agg(status || '/' || source, ',' order by day) from public.attendance_days where company_id = c),
                 'leave/import,present/import', '... both rows are import rows');
  e := tests.hrc_as(r, 'hr', format($q$select public.attendance_import(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_code', 'NOPE', 'day', '2025-04-11', 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', '2025-04-29', 'status', 'absent'))));
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'employee_code/not_found',
                 'an unknown code in the file');
  return next is((select count(*)::int from public.attendance_days where company_id = c and day = '2025-04-29'), 0, '... and the import is atomic');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_import(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', r ->> 'e2', 'day', '2025-04-11', 'status', 'absent'))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the import is branch-scoped too');
  return next ok(current_setting('mizan.attendance_source', true) is distinct from 'import', 'the import mark does not outlive the call');
  e := tests.hrc_as(r, 'hr', format($q$select public.attendance_import(%L, %L::jsonb)$q$, c,
         (select jsonb_agg(jsonb_build_object('employee_code', 'X' || g, 'day', '2025-04-11', 'status', 'absent')) from generate_series(1, 3001) g)));
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'code') || ':' || (e -> 'detail' -> 'errors' -> 0 ->> 'max'), 'too_many_rows:3000',
                 'fix round 1 (m4): an import over 3000 rows is refused before any code is resolved');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'attendance_import'), 1, 'the import is audited');
  return query select * from tests.hrc_ties(c, 'hrc_03: ');
end $$;

-- ------------------------------------------------------------------ hrc_04 leave balances
create or replace function tests.test_hrc_04_leave_balance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc04@x.test');
  c uuid := tests.hrc_k(r, 'company');
  e1 text := r ->> 'e1';
  lt uuid; v jsonb; e jsonb;
begin
  insert into public.leave_types (company_id, code, name_ar, annual_days, paid) values (c, 'SHORT', 'قصيرة', 2, true) returning id into lt;
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2025-05-04', 'status', 'leave', 'leave_type_id', lt),
         jsonb_build_object('employee_id', e1, 'day', '2025-05-05', 'status', 'leave', 'leave_type_id', lt)));
  return next is((select entitled || ':' || used from public.leave_balances where company_id = c and leave_type_id = lt and year = 2025),
                 '2.0:2.0', 'two leave days of a 2-day type: the balance is used up');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2025-05-07', 'status', 'absent'),
         jsonb_build_object('employee_id', e1, 'day', '2025-05-06', 'status', 'leave', 'leave_type_id', lt))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('row', 2, 'field', 'leave', 'code', 'insufficient_balance',
                                                                                    'available', 0, 'year', 2025)),
                 'a third day: leave/insufficient_balance with its row');
  return next is((select count(*)::int from public.attendance_days where company_id = c and day in ('2025-05-06', '2025-05-07')), 0,
                 '... and the batch rolls back (the absence of the same call too)');
  return next is((select used from public.leave_balances where company_id = c and leave_type_id = lt and year = 2025), 2.0, '... the balance is unchanged');
  -- another year has its own balance
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2024-05-06', 'status', 'leave', 'leave_type_id', lt)));
  return next is((select used from public.leave_balances where company_id = c and leave_type_id = lt and year = 2024), 1.0, 'the year of the day has its own balance');
  -- a leave day turned into an absence gives the day back; then a third day fits
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-05-05', 'status', 'absent')));
  return next is((select used from public.leave_balances where company_id = c and leave_type_id = lt and year = 2025), 1.0, 'a changed leave day gives its day back');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-05-06', 'status', 'leave', 'leave_type_id', lt)));
  return next is((select used from public.leave_balances where company_id = c and leave_type_id = lt and year = 2025), 2.0, '... so another day fits');
  -- the same leave recorded again does not count twice; a type without a balance keeps none
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-05-06', 'status', 'leave', 'leave_type_id', lt)));
  return next is((select used from public.leave_balances where company_id = c and leave_type_id = lt and year = 2025), 2.0, 'the same leave again is not counted twice');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', '2025-05-10', 'status', 'leave', 'leave_type_id', r ->> 'unpaid')));
  return next is((select count(*)::int from public.leave_balances where company_id = c and leave_type_id = tests.hrc_k(r, 'unpaid')), 0,
                 'an unpaid leave keeps no balance (annual_days null)');
  -- a planned leave next month
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', ((r ->> 'today')::date + 20)::text, 'status', 'leave',
                                                                    'leave_type_id', r ->> 'annual')));
  return next is((v ->> 'created')::int, 1, 'a leave may be planned ahead');
  -- fix round 1 (I1): a planned leave is withdrawn (its day goes back) or changed to another type (the day moves)
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', ((r ->> 'today')::date + 20)::text, 'status', 'present')));
  return next is(v -> 'results' -> 0 ->> 'action', 'cleared', 'a planned leave is withdrawn with a plain present day');
  return next is((select count(*)::int from public.attendance_days where company_id = c and day = (r ->> 'today')::date + 20), 0, '... its row is gone');
  return next is((select used from public.leave_balances where company_id = c and leave_type_id = tests.hrc_k(r, 'annual')
                   and year = extract(year from (r ->> 'today')::date + 20)::int), 0.0, '... and its day is given back');
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', ((r ->> 'today')::date + 21)::text, 'status', 'leave',
                                                                    'leave_type_id', r ->> 'annual')));
  v := tests.hrc_att(r, 'mgr', jsonb_build_array(jsonb_build_object('employee_id', e1, 'day', ((r ->> 'today')::date + 21)::text, 'status', 'leave',
                                                                    'leave_type_id', lt)));
  return next is((select string_agg(t.code || ':' || b.used, ',' order by t.code collate "C") from public.leave_balances b join public.leave_types t on t.id = b.leave_type_id
                   where b.company_id = c and b.year = extract(year from (r ->> 'today')::date + 21)::int),
                 'ANNUAL:0.0,SHORT:1.0', 'a planned leave changed to another type moves its day between the balances');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', ((r ->> 'today')::date + 21)::text, 'status', 'absent'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'future', '... but a planned leave cannot become a future absence');
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', ((r ->> 'today')::date + 22)::text, 'status', 'present'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'future', '... and a future day without a stored leave is still refused');
  -- an inactive leave type
  update public.leave_types set is_active = false where id = lt;
  e := tests.hrc_as(r, 'mgr', format($q$select public.attendance_record(%L, %L::jsonb)$q$, c, jsonb_build_array(
         jsonb_build_object('employee_id', e1, 'day', '2025-06-01', 'status', 'leave', 'leave_type_id', lt))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'inactive', 'an inactive leave type is refused');
  return query select * from tests.hrc_ties(c, 'hrc_04: ');
end $$;

-- ------------------------------------------------------------------ hrc_05 advances
create or replace function tests.test_hrc_05_advance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc05@x.test');
  c uuid := tests.hrc_k(r, 'company');
  m date := (date_trunc('month', (r ->> 'today')::date) + interval '1 month')::date;
  req uuid := gen_random_uuid();
  pl jsonb; a jsonb; a2 jsonb; e jsonb; p jsonb;
begin
  pl := jsonb_build_object('request_id', req, 'employee_id', r ->> 'e1', 'amount', 300000, 'installments', 3,
                           'start_month', to_char(m, 'YYYY-MM'), 'cash_account_id', r ->> 'box');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  a := public.advance_create(c, pl);
  perform tests.as_postgres();
  return next is((select string_agg(i.seq || ':' || to_char(i.month, 'YYYY-MM') || ':' || i.amount::numeric(20,0), ' ' order by i.seq)
                    from public.advance_installments i where i.advance_id = (a ->> 'id')::uuid),
                 format('1:%s:100000 2:%s:100000 3:%s:100000', to_char(m, 'YYYY-MM'), to_char(m + interval '1 month', 'YYYY-MM'),
                        to_char(m + interval '2 months', 'YYYY-MM')),
                 '300,000 in 3 installments = 3 x 100,000 in the three months from the start month (PRD 06 §9)');
  return next is((select v.type || ':' || v.status || ':' || v.party_type || ':' || v.party_id::text || ':' || v.amount::numeric(20,0)
                    from public.vouchers v where v.id = (a ->> 'voucher_id')::uuid),
                 'payment:posted:employee:' || (r ->> 'e1') || ':300000', 'one posted payment voucher, party = the employee');
  return next is((select string_agg(ac.code || ':' || case when l.debit > 0 then 'D:' || l.debit::numeric(20,0) else 'C:' || l.credit::numeric(20,0) end
                                    || ':' || coalesce(l.party_type || '=' || (l.party_id = tests.hrc_k(r, 'e1'))::text, '-'), ' ' order by l.line_no)
                    from public.journal_lines l join public.accounts ac on ac.company_id = l.company_id and ac.id = l.account_id
                   where l.entry_id = (a ->> 'journal_entry_id')::uuid),
                 '1151:D:300000:employee=true 1111:C:300000:-', 'the entry: Dr 1151 with the employee as party / Cr the box');
  return next is(a ->> 'number', (select number from public.vouchers where id = (a ->> 'voucher_id')::uuid), 'the advance carries the voucher number');
  -- replay / duplicate / conflict (Review Focus 2)
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  a2 := public.advance_create(c, pl);
  perform tests.as_postgres();
  return next is((a2 ->> 'replayed')::boolean, true, 'the same request again = replayed');
  return next is(a2 - 'replayed' - 'warnings', a - 'warnings', '... with the same result');
  return next is((select count(*)::int from public.vouchers where company_id = c and party_type = 'employee'), 1, '... and nothing written');
  e := tests.hrc_as(r, 'user', format($q$select public.advance_create(%L, %L::jsonb)$q$, c, pl));
  return next is(e ->> 'code', 'DUPLICATE', 'another user with that request id = DUPLICATE');
  e := tests.hrc_as(r, 'hr', format($q$select public.advance_create(%L, %L::jsonb)$q$, c, pl || jsonb_build_object('amount', 300001)));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'conflict', 'another payload = request_id/conflict');

  -- installment_amount: 250,000 by 100,000 = 100,000, 100,000, 50,000
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  a2 := public.advance_create(c, jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', r ->> 'e1', 'amount', 250000,
          'installment_amount', 100000, 'start_month', to_char(m, 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
  perform tests.as_postgres();
  return next is((select string_agg(x ->> 'amount', ',' order by (x ->> 'seq')::int) from jsonb_array_elements(a2 -> 'schedule') x),
                 '100000.00,100000.00,50000.00', 'installment_amount: the rest on the last installment');
  -- refusals
  e := tests.hrc_as(r, 'hr', format($q$select public.advance_create(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', gen_random_uuid(),
         'employee_id', r ->> 'e1', 'amount', 100, 'installments', 2, 'installment_amount', 50, 'start_month', '2020-01', 'cash_account_id', r ->> 'box',
         'extra', 1)));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 'extra/unknown installment_amount/conflict start_month/before_advance', 'an unknown key, both schedules, a past start month');
  e := tests.hrc_as(r, 'mgr', format($q$select public.advance_create(%L, %L::jsonb)$q$, c, pl || jsonb_build_object('request_id', gen_random_uuid())));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.advances.manage', 'the branch manager cannot pay an advance');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', r ->> 'e2', 'ended_on', '2025-01-31'));
  perform tests.as_postgres();
  e := tests.hrc_as(r, 'hr', format($q$select public.advance_create(%L, %L::jsonb)$q$, c, pl || jsonb_build_object('request_id', gen_random_uuid(),
         'employee_id', r ->> 'e2')));
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'employee_id/ended',
                 'an ended employee gets no advance');

  -- postpone: the first installment moves to the end of the schedule
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  p := public.advance_installment_postpone(c, (a -> 'schedule' -> 0 ->> 'id')::uuid, 'ظرف عائلي');
  perform tests.as_postgres();
  return next is((select string_agg(i.seq || ':' || to_char(i.month, 'YYYY-MM') || ':' || i.status, ' ' order by i.seq)
                    from public.advance_installments i where i.advance_id = (a ->> 'id')::uuid),
                 format('1:%s:postponed 2:%s:scheduled 3:%s:scheduled 4:%s:scheduled', to_char(m, 'YYYY-MM'), to_char(m + interval '1 month', 'YYYY-MM'),
                        to_char(m + interval '2 months', 'YYYY-MM'), to_char(m + interval '3 months', 'YYYY-MM')),
                 'a postponed installment is carried to the end of the schedule');
  e := tests.hrc_as(r, 'hr', format($q$select public.advance_installment_postpone(%L, %L, 'x')$q$, c, a -> 'schedule' -> 0 ->> 'id'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_scheduled', 'a postponed installment is not postponed twice');
  e := tests.hrc_as(r, 'hr', format($q$select public.advance_installment_postpone(%L, %L, '  ')$q$, c, a -> 'schedule' -> 1 ->> 'id'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'required', 'a reason is required');
  return query select * from tests.hrc_ties(c, 'hrc_05 (posted): ');

  -- the voucher's cancel cancels the advance
  perform tests.as_user(tests.hrc_k(r, 'acc'));
  perform public.voucher_cancel(c, (a2 ->> 'voucher_id')::uuid, 'خطأ');
  perform tests.as_postgres();
  return next is((select status from public.employee_advances where id = (a2 ->> 'id')::uuid), 'cancelled', 'cancelling the voucher cancels the advance');
  update public.advance_installments set status = 'deducted' where advance_id = (a ->> 'id')::uuid and seq = 2;
  e := tests.hrc_as(r, 'acc', format($q$select public.voucher_cancel(%L, %L, 'x')$q$, c, a ->> 'voucher_id'));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'reason'), 'IN_USE:has_deductions', 'not once a payroll deducted an installment');
  e := tests.hrc_as(r, 'hr', format($q$select public.advance_installment_postpone(%L, %L, 'x')$q$, c, a2 -> 'schedule' -> 0 ->> 'id'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_active', 'an installment of a cancelled advance is not postponed');
  return next is((select count(*)::int from audit.log where company_id = c and action in ('advance_create', 'advance_installment_postpone')), 3,
                 'advances and postponements are audited');
  return query select * from tests.hrc_ties(c, 'hrc_05: ');
end $$;

-- ------------------------------------------------------------------ hrc_06 member link
create or replace function tests.test_hrc_06_member_link()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc06@x.test');
  o jsonb := tests.hrc_new('hrc06o@x.test');
  c uuid := tests.hrc_k(r, 'company');
  e jsonb;
begin
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', r ->> 'e1', 'member_id', r ->> 'csm'));
  perform tests.as_postgres();
  return next is((select member_id from public.employees where id = tests.hrc_k(r, 'e1')), tests.hrc_k(r, 'csm'), 'the cashier is linked to an employee');
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', r ->> 'e2', 'member_id', r ->> 'csm')));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'field'), 'DUPLICATE:member_id', 'the same member on a second employee = DUPLICATE');
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('full_name', 'جديد', 'branch_id', r ->> 'main',
         'hired_on', '2024-01-01', 'member_id', r ->> 'csm')));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'field'), 'DUPLICATE:member_id', '... also on a new employee');
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', r ->> 'e2', 'member_id', o ->> 'csm')));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_found', 'a member of another company is not found');
  -- a suspended member stays linked; unlinking frees him
  update public.company_members set status = 'suspended' where id = tests.hrc_k(r, 'csm');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', r ->> 'e1', 'full_name', 'أحمد علي حسن'));
  perform public.employee_upsert(c, jsonb_build_object('id', r ->> 'e1', 'member_id', null));
  perform public.employee_upsert(c, jsonb_build_object('id', r ->> 'e2', 'member_id', r ->> 'csm'));
  perform tests.as_postgres();
  return next is((select member_id from public.employees where id = tests.hrc_k(r, 'e2')), tests.hrc_k(r, 'csm'), 'unlinked, the member can be linked to another employee');
  -- the end of service is a date, never a deletion; re-activation clears it
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  e := public.employee_upsert(c, jsonb_build_object('id', r ->> 'e1', 'ended_on', '2025-06-30'));
  perform tests.as_postgres();
  return next is(e ->> 'status', 'ended', 'ended_on ends the service');
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', r ->> 'e1', 'ended_on', '2019-01-01')));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'before_hire', 'an end before the hire date is refused');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'employee_end' and record_id = tests.hrc_k(r, 'e1')), 'the end of service is audited');
  return next is((select count(*)::int from information_schema.role_table_grants where table_name = 'employees' and grantee = 'authenticated'
                    and privilege_type in ('DELETE', 'UPDATE', 'INSERT')), 0, 'no write grant on employees');
  return query select * from tests.hrc_ties(c, 'hrc_06: ');
end $$;

-- ------------------------------------------------------------------ hrc_07 the employee party check
create or replace function tests.test_hrc_07_party_check()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc07@x.test');
  o jsonb := tests.hrc_new('hrc07o@x.test');
  c uuid := tests.hrc_k(r, 'company');
  e jsonb; v jsonb; x uuid := gen_random_uuid(); acc1151 uuid; acc1111 uuid;
begin
  select id into acc1151 from public.accounts where company_id = c and code = '1151';
  select id into acc1111 from public.accounts where company_id = c and code = '1111';
  e := tests.hrc_as(r, 'acc', format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'payment',
         'cash_account_id', r ->> 'box', 'party_type', 'employee', 'party_id', x, 'amount', 100)));
  return next is((e ->> 'code') || ':' || (e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED:party_id/not_found', 'a payment voucher to a random employee is refused at save');
  e := tests.hrc_as(r, 'acc', format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'payment',
         'cash_account_id', r ->> 'box', 'party_type', 'employee', 'party_id', o ->> 'e1', 'amount', 100)));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_found', '... and so is another company''s employee');
  e := tests.hrc_as(r, 'acc', format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('entry_date', r ->> 'today',
         'branch_id', r ->> 'main', 'description', 'قيد', 'lines', jsonb_build_array(
           jsonb_build_object('account_id', acc1151, 'debit', 50, 'party_type', 'employee', 'party_id', x),
           jsonb_build_object('account_id', acc1111, 'credit', 50)))));
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code') || '@' || (e -> 'detail' -> 'errors' -> 0 ->> 'line'),
                 'party_id/not_found@1', 'a journal line with a random employee is refused at save, with its line');
  perform tests.as_user(tests.hrc_k(r, 'user'));
  v := public.opening_balances_validate(c, jsonb_build_array(
         jsonb_build_object('account_code', '1151', 'debit', 10, 'party_type', 'employee', 'party_id', x),
         jsonb_build_object('account_code', '3111', 'credit', 10)));
  perform tests.as_postgres();
  return next ok(v -> 'errors' @> jsonb_build_array(jsonb_build_object('row', 1, 'field', 'party_id', 'code', 'not_found')),
                 'opening rows report a random employee with its row');
  -- the trigger: any writer of journal lines (as the owner of the tables)
  e := tests.hrc_err(format($q$select private.post_journal(%L, %L, %L::date, 'voucher', gen_random_uuid(), 'x', %L::jsonb)$q$, c, r ->> 'main', r ->> 'today',
         jsonb_build_array(jsonb_build_object('account_id', acc1151, 'debit', 5, 'branch_id', r ->> 'main', 'currency', 'SDG', 'exchange_rate', 1,
                                              'party_type', 'employee', 'party_id', x),
                           jsonb_build_object('account_id', acc1111, 'credit', 5, 'branch_id', r ->> 'main', 'currency', 'SDG', 'exchange_rate', 1))));
  return next is((e ->> 'code') || ':' || (e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED:party_id/not_found', 'the journal line trigger refuses a random employee whoever writes it');
  -- a real employee is accepted on the generic path (Dr 1151)
  perform tests.as_user(tests.hrc_k(r, 'acc'));
  v := public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'employee', 'party_id', r ->> 'e1', 'amount', 100));
  perform public.voucher_post(c, (v ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_lines l where l.company_id = c and l.party_type = 'employee' and l.party_id = tests.hrc_k(r, 'e1')), 1,
                 'a payment to a real employee posts on 1151 with the employee as party');
  return query select * from tests.hrc_ties(c, 'hrc_07: ');
end $$;

-- ------------------------------------------------------------------ hrc_08 the employee import
create or replace function tests.test_hrc_08_import()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc08@x.test');
  c uuid := tests.hrc_k(r, 'company');
  rows jsonb; v jsonb; e jsonb; req uuid := gen_random_uuid();
begin
  rows := jsonb_build_array(
    jsonb_build_object('full_name', 'خالد عمر', 'phone', '0912345678', 'branch', 'B', 'department', 'المبيعات', 'hired_on', '15/03/2024',
                       'pay_method', 'بنكك', 'bank_account', '١٢٣٤٥', 'basic_salary', '250,000'),
    jsonb_build_object('code', 'EMP-9', 'full_name', 'منى حسن', 'branch', 'الرئيسي', 'department', 'المبيعات', 'hired_on', '2023-07-01'),
    jsonb_build_object('full_name', 'يوسف', 'branch', 'B', 'hired_on', '2024-01-01', 'job_title', 'سائق'));
  -- errors
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  v := public.import_employees_validate(c, jsonb_build_array(
         jsonb_build_object('full_name', 'أحمد علي', 'branch', 'MAIN', 'hired_on', '2024-01-01'),
         jsonb_build_object('branch', 'MAIN', 'hired_on', '2024-02-30'),
         jsonb_build_object('full_name', 'x', 'branch', 'Z', 'hired_on', '2024-01-01', 'code', (select code from public.employees where id = tests.hrc_k(r, 'e1'))),
         jsonb_build_object('full_name', 'y', 'hired_on', '2024-01-01', 'pay_method', 'شيك')));
  perform tests.as_postgres();
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(v -> 'errors') x),
                 '1:full_name/duplicate 2:full_name/required 2:hired_on/invalid 3:code/duplicate 3:branch/not_found 4:pay_method/invalid 4:branch/required',
                 'validate: an existing person, a missing name, a bad date, an existing code, an unknown branch, a bad pay method, no branch');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  v := public.import_employees_validate(c, rows);
  perform tests.as_postgres();
  return next is((v ->> 'valid')::boolean || ':' || (v ->> 'employees') || ':' || (v ->> 'salaries'), 'true:3:1', 'validate: three valid rows, one salary');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  v := public.import_employees_apply(c, jsonb_build_object('request_id', req, 'file_name', 'staff.xlsx', 'rows', rows));
  perform tests.as_postgres();
  return next is((v ->> 'employees')::int || ':' || (v ->> 'salaries')::int, '3:1', 'apply: three employees, one salary');
  return next is((select string_agg(e.code || ':' || e.full_name || ':' || b.code || ':' || coalesce(d.name_ar, '-') || ':' || e.hired_on || ':' || e.pay_method
                                    || ':' || coalesce(e.bank_account_display, '-'), ' | ' order by e.full_name collate "C")
                    from public.employees e join public.branches b on b.id = e.branch_id left join public.departments d on d.id = e.department_id
                   where e.company_id = c and e.full_name in ('خالد عمر', 'منى حسن', 'يوسف')),
                 'E00003:خالد عمر:B:المبيعات:2024-03-15:bank:12345 | EMP-9:منى حسن:MAIN:المبيعات:2023-07-01:cash:- | E00004:يوسف:B:-:2024-01-01:cash:-',
                 'the rows: codes E00003.. (after the two fixtures), branches by code or name, one department created once, dates and digits normalised');
  return next is((select count(*)::int from public.departments where company_id = c), 1, 'one department «المبيعات»');
  return next is((select basic || ':' || currency || ':' || effective_from from public.employee_salary s join public.employees e on e.id = s.employee_id
                   where e.company_id = c and e.full_name = 'خالد عمر'), '250000.00:SDG:2024-03-15', 'the salary from the hire date');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  e := public.import_employees_apply(c, jsonb_build_object('request_id', req, 'file_name', 'staff.xlsx', 'rows', rows));
  perform tests.as_postgres();
  return next is((e ->> 'replayed')::boolean, true, 'the same request again = replayed');
  return next is((select count(*)::int from public.employees where company_id = c), 5, '... nothing written twice');
  return next is((select count(*)::int from public.import_jobs where company_id = c and kind = 'employees'), 1, 'one import job');
  -- rights
  e := tests.hrc_as(r, 'mgr', format($q$select public.import_employees_validate(%L, %L::jsonb)$q$, c, rows));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.employees.manage', 'the branch manager cannot import');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'hr', 'hr.payroll.view', false);
  e := tests.hrc_as(r, 'hr', format($q$select public.import_employees_validate(%L, %L::jsonb)$q$, c, rows));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.payroll.view', 'a salary column needs hr.payroll.view');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  return next is((select count(*)::int from public.import_jobs where company_id = c), 1, 'the hr role reads the employees import job');
  perform tests.as_user(tests.hrc_k(r, 'acc'));
  return next is((select count(*)::int from public.import_jobs where company_id = c), 0, 'the accountant (no hr.employees.manage) does not');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'import_employees_apply'), 1, 'the import is audited');
  return query select * from tests.hrc_ties(c, 'hrc_08: ');
end $$;

-- ------------------------------------------------------------------ hrc_09 the role grant and the HR setup, once
create or replace function tests.test_hrc_09_backfill_once()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc09@x.test');
  c uuid := tests.hrc_k(r, 'company');
begin
  return next is((select count(*)::int from public.role_permissions where role_code = 'branch_manager' and permission = 'hr.attendance.manage'), 1,
                 'the branch manager holds hr.attendance.manage once');
  return next is((select count(*)::int from public.role_permissions where role_code = 'branch_manager' and permission like 'hr.%'), 1,
                 '... and no other hr right (no payroll)');
  return next is((select count(*)::int from public.hr_settings where company_id = c), 1, 'one hr_settings row per company');
  return next is((select count(*)::int from public.pay_components where company_id = c), 5, 'the five template components, once');
  return next is((select count(*)::int from public.leave_types where company_id = c), 3, 'the three leave types, once');
  -- every company has its setup (the migration's backfill for companies older than this task, onboarding for new ones)
  return next is((select count(*)::int from public.companies x where not exists (select 1 from public.hr_settings s where s.company_id = x.id)), 0,
                 'every company has hr_settings');
end $$;

-- ------------------------------------------------------------------ hrc_10 salary and components
create or replace function tests.test_hrc_10_salary_components()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc10@x.test');
  c uuid := tests.hrc_k(r, 'company');
  hous uuid; v jsonb; e jsonb; acc uuid;
begin
  select id into hous from public.pay_components where company_id = c and code = 'HOUSING';
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_salary_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('effective_from', '2020-01-01', 'basic', 300000));
  v := public.employee_salary_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('effective_from', '2025-01-01', 'basic', 120, 'currency', 'USD'));
  perform public.employee_salary_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('effective_from', '2025-01-01', 'basic', 150, 'currency', 'USD'));
  perform public.employee_component_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('component_id', hous, 'rate', 10, 'effective_from', '2020-01-01'));
  perform public.employee_component_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('component_id', hous, 'rate', 15, 'effective_from', '2025-01-01'));
  perform tests.as_postgres();
  return next is((select string_agg(effective_from || ':' || basic || ':' || currency, ' ' order by effective_from) from public.employee_salary where employee_id = tests.hrc_k(r, 'e1')),
                 '2020-01-01:300000.00:SDG 2025-01-01:150.00:USD', 'a salary history; a USD basic is accepted (q4); the same date replaces it');
  return next is((select string_agg(effective_from || '..' || coalesce(effective_to::text, '') || ':' || rate::numeric(5,0), ' ' order by effective_from)
                    from public.employee_components where employee_id = tests.hrc_k(r, 'e1')),
                 '2020-01-01..2024-12-31:10 2025-01-01..:15', 'a new start closes the earlier component row the day before');
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_component_set(%L, %L, %L::jsonb)$q$, c, r ->> 'e1',
         jsonb_build_object('component_id', hous, 'rate', 5, 'effective_from', '2024-06-01')));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_latest', 'a start before a later row is refused');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', r ->> 'e2', 'ended_on', '2025-06-30'));
  perform tests.as_postgres();
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_component_set(%L, %L, %L::jsonb)$q$, c, r ->> 'e2',
         jsonb_build_object('component_id', hous, 'effective_from', '2025-07-01')));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'after_end', 'fix round 1 (m2): a component starting after the end of service is refused');
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_salary_set(%L, %L, %L::jsonb)$q$, c, r ->> 'e1',
         jsonb_build_object('effective_from', '2019-01-01', 'basic', 1)));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'before_hire', 'a salary before the hire date is refused');
  -- writing a salary needs hr.payroll.view too
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'hr', 'hr.payroll.view', false);
  e := tests.hrc_as(r, 'hr', format($q$select public.employee_salary_set(%L, %L, %L::jsonb)$q$, c, r ->> 'e1',
         jsonb_build_object('effective_from', '2026-01-01', 'basic', 1)));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.payroll.view', 'setting a salary needs hr.payroll.view');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  return next is((select count(*)::int from public.employee_salary where company_id = c), 0, '... and without it the hr role reads no salary');
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c;

  -- pay_component_upsert: the accounts' rules (D)
  e := tests.hrc_as(r, 'hr', format($q$select public.pay_component_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'بدل', 'kind', 'allowance',
         'calc', 'fixed', 'rate', 1000, 'expense_account_id', (select id from public.accounts where company_id = c and code = '1111'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'cash_account', 'a box account is refused');
  e := tests.hrc_as(r, 'hr', format($q$select public.pay_component_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'خصم', 'kind', 'deduction',
         'calc', 'fixed', 'liability_account_id', (select id from public.accounts where company_id = c and code = '2111'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'control', 'a control account is refused');
  e := tests.hrc_as(r, 'hr', format($q$select public.pay_component_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'خصم', 'kind', 'deduction',
         'calc', 'percent_of_basic', 'rate', 101, 'liability_account_id', (select id from public.accounts where company_id = c and code = '5212'))));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 'rate/invalid liability_account_id/wrong_type', 'a percent above 100 and an expense account as the liability');
  e := tests.hrc_as(r, 'hr', format($q$select public.pay_component_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'مساهمة',
         'kind', 'employer_contribution', 'calc', 'fixed', 'expense_account_id', (select id from public.accounts where company_id = c and code = '5213'))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'liability_account_id', 'an employer contribution needs both accounts');
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  v := public.pay_component_upsert(c, jsonb_build_object('name_ar', 'بدل وجبة', 'kind', 'allowance', 'calc', 'fixed', 'rate', 20000,
         'expense_account_id', (select id from public.accounts where company_id = c and code = '5212')));
  perform tests.as_postgres();
  return next is(v ->> 'code', 'C001', 'a new component gets the next code');
  e := tests.hrc_as(r, 'hr', format($q$select public.pay_component_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v ->> 'id', 'kind', 'deduction')));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'immutable', 'the kind is fixed once created');
  e := tests.hrc_as(r, 'mgr', format($q$select public.pay_component_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v ->> 'id', 'rate', 1)));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'the branch manager cannot change a component');
  return query select * from tests.hrc_ties(c, 'hrc_10: ');
end $$;

-- ------------------------------------------------------------------ hrc_11 (fix round 1, I3) the audit log keeps pay private
create or replace function tests.test_hrc_11_audit_privacy()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrc_new('hrc11@x.test');
  c uuid := tests.hrc_k(r, 'company');
  v jsonb;
begin
  perform tests.as_user(tests.hrc_k(r, 'hr'));
  perform public.employee_salary_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object('effective_from', '2020-01-01', 'basic', 300000));
  perform public.employee_component_set(c, tests.hrc_k(r, 'e1'), jsonb_build_object(
    'component_id', (select id from public.pay_components where company_id = c and code = 'HOUSING'), 'rate', 10, 'effective_from', '2020-01-01'));
  perform public.advance_create(c, jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', r ->> 'e1', 'amount', 1000, 'installments', 2,
    'start_month', to_char((r ->> 'today')::date + 31, 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
  perform tests.as_user(tests.hrc_k(r, 'acc'));
  v := public.audit_log_list(c, jsonb_build_object('limit', 200));
  return next is((select count(distinct x ->> 'table_name')::int from jsonb_array_elements(v -> 'items') x
                   where x ->> 'table_name' in ('employee_salary', 'employee_components', 'employee_advances', 'advance_installments')), 4,
                 'the accountant (audit.view and hr.payroll.view) sees the salary, component and advance rows');
  -- the owner removes hr.payroll.view from the accountant but keeps audit.view
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'hr.payroll.view', false);
  perform tests.audit_apart(c);   -- the employee was added by a call of its own
  perform tests.as_user(tests.hrc_k(r, 'acc'));
  v := public.audit_log_list(c, jsonb_build_object('limit', 200));
  return next is((select count(*)::int from jsonb_array_elements(v -> 'items') x
                   where x ->> 'table_name' in ('employee_salary', 'employee_components', 'employee_advances', 'advance_installments')), 0,
                 'without hr.payroll.view: no salary, component, advance or installment row in the audit log');
  v := public.audit_log_list(c, jsonb_build_object('table_name', 'employee_salary'));
  return next is(jsonb_array_length(v -> 'items'), 0, '... not even when asked for by table');
  return next ok(exists (select 1 from jsonb_array_elements(v -> 'items') x) or (select count(*) from jsonb_array_elements(
                   (public.audit_log_list(c, jsonb_build_object('table_name', 'employees'))) -> 'items')) > 0,
                 '... the employee rows themselves stay listed');
  perform tests.as_user(tests.hrc_k(r, 'user'));
  v := public.audit_log_list(c, jsonb_build_object('table_name', 'employee_salary'));
  return next is(jsonb_array_length(v -> 'items'), 1, 'the owner still sees the salary row');
  perform tests.as_postgres();
end $$;
