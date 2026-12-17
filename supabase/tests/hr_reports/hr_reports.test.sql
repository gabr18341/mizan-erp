-- T005 Task 9 (migration 20270120000009): HR reports and the payslip share link (PRD 06 §5, §7; PRD 07 §8; PRD 04 §6).
--   hrr_01 (fix round 1: + a member of another company is refused by the four reports) report_payroll_summary: per branch it equals the payroll entries (2121 net, 5211 wages, 1151 advances), corrections included once,
--          a draft run not counted; by employee and by month; hr.payroll.view and the branch scope; filters/unknown_key
--   hrr_02 report_advances: per employee the remaining equals his 1151 balance (a voucher advance partly deducted, a cancelled one, a
--          converted overpayment without a voucher, an ENDED employee who still owes); sources and statuses; who reads it
--   hrr_03 report_attendance: absences, leave, lateness, overtime and present days per employee; the branch manager reads his branch and
--          no pay; a cashier and an accountant (no hr.view / hr.attendance.manage) are refused
--   hrr_04 report_leave_balances: entitled / used / available per leave type with a balance, used days of a type without one
--   hrr_05 (fix round 1) hr of branch B: an employee moved out of B is not listed (attendance, leave) and his days in another branch are
--          not counted; an advance of B whose employee moved out shows no name, code or status
--   slip_01 a payslip link expires after 7 days; the live link is returned again; after expiry a new one is made
--   slip_02 revoking a payslip link; a line of a draft run is not shareable; an unknown line = NOT_FOUND; a POS token is refused
--   slip_03 a member without hr.payroll.view (or out of the line's branch, or of another company - fix round 1) makes no link
--   slip_04 the public page carries only the slip: name, month, components, net - no bank account, no id, no other employee, no reason,
--           no employer contribution
-- Helpers are local (not test_-prefixed).

create or replace function tests.hrr_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

create or replace function tests.hrr_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- an expression (jsonb or text) as a user
create or replace function tests.hrr_as(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hrr_k(r, p_user));
  execute 'select to_jsonb(' || p_expr || ')' into v;
  perform tests.as_postgres();
  return v;
end $$;

-- the error of an expression as a user (null when none)
create or replace function tests.hrr_ase(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hrr_k(r, p_user));
  v := tests.hrr_err('select ' || p_expr);
  perform tests.as_postgres();
  return v;
end $$;

-- a company through onboarding (owner `user`), branches MAIN and B; members hr (all branches), hrb (hr of B), mgr (branch manager of
-- MAIN), cs (cashier of MAIN), acc (accountant), ext (external accountant); months cm (this one), pm (the last), m0 (the one before);
-- the fiscal years back to m0
create or replace function tests.hrr_new(p_email text)
returns jsonb language plpgsql as $$
declare
  v_u uuid := tests.create_user(p_email);
  c uuid; m uuid; b uuid; v_tz text; v_today date; v_cm date; v_min date; v_y int; v_fy uuid;
  r jsonb; v jsonb := '{}'::jsonb; x text;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B', 'فرع ب') returning id into b;
  foreach x in array array['hr:hr:', 'hrb:hr:B', 'mgr:branch_manager:MAIN', 'cs:cashier:MAIN', 'acc:accountant:', 'ext:external_accountant:'] loop
    v := v || jsonb_build_object(split_part(x, ':', 1), tests.create_user(split_part(x, ':', 1) || '.' || p_email));
    perform tests.add_member(c, (v ->> split_part(x, ':', 1))::uuid, split_part(x, ':', 2),
                             case when split_part(x, ':', 3) = '' then null else array[split_part(x, ':', 3)] end);
  end loop;
  select timezone into v_tz from public.companies where id = c;
  v_today := (now() at time zone v_tz)::date;
  v_cm := date_trunc('month', v_today)::date;
  select min(f.start_date) into v_min from public.fiscal_years f where f.company_id = c;
  while v_min > (v_cm - interval '3 months')::date loop
    v_y := extract(year from v_min)::int - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (c, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select c, v_fy, (make_date(v_y, 1, 1) + make_interval(months => g.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => g.n + 1))::date - 1)
      from generate_series(0, 11) as g(n);
    v_min := make_date(v_y, 1, 1);
  end loop;
  return v || jsonb_build_object('user', v_u, 'company', c, 'main', m, 'b', b, 'today', v_today, 'cm', v_cm,
    'pm', (v_cm - interval '1 month')::date, 'm0', (v_cm - interval '2 months')::date,
    'box', (select id from public.cash_accounts where company_id = c and branch_id = m and currency = 'SDG' limit 1),
    'unpaid', (select id from public.leave_types where company_id = c and code = 'UNPAID'),
    'annual', (select id from public.leave_types where company_id = c and code = 'ANNUAL'));
end $$;

-- an employee (as hr) with a basic salary effective from his hire date
create or replace function tests.hrr_emp(r jsonb, p_name text, p_branch text, p_basic numeric, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.hrr_k(r, 'hr'));
  v := (public.employee_upsert(tests.hrr_k(r, 'company'), jsonb_build_object('full_name', p_name, 'branch_id', r ->> p_branch,
                                                                            'hired_on', '2020-01-01') || p_extra) ->> 'id')::uuid;
  perform public.employee_salary_set(tests.hrr_k(r, 'company'), v, jsonb_build_object('effective_from', '2020-01-01', 'basic', p_basic));
  perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.hrr_line(p_run uuid, p_emp uuid)
returns uuid language sql as $$ select l.id from public.payroll_lines l where l.run_id = p_run and l.employee_id = p_emp $$;

-- an advance (as hr) paid from the main box; its installments then moved (as postgres) to start at p_month
create or replace function tests.hrr_adv(r jsonb, p_emp uuid, p_amount numeric, p_n int, p_month date)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.hrr_k(r, 'hr'));
  v := (public.advance_create(tests.hrr_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', p_emp,
          'amount', p_amount, 'installments', p_n, 'start_month', to_char((r ->> 'cm')::date, 'YYYY-MM'), 'cash_account_id', r ->> 'box')) ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.employee_advances set start_month = p_month where id = v;
  update public.advance_installments set month = (p_month + make_interval(months => seq - 1))::date where advance_id = v;
  return v;
end $$;

-- signed sum of a system account on the payroll run entries of a company, per branch (credit - debit, or debit - credit)
create or replace function tests.hrr_acct(p_company uuid, p_key text, p_branch uuid, p_credit boolean)
returns numeric language sql as $$
  select coalesce(sum(case when p_credit then l.credit - l.debit else l.debit - l.credit end), 0)::numeric(20, 2)
    from public.journal_lines l
    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and e.source_type = 'payroll_run' and a.system_key = p_key and l.branch_id = p_branch
$$;

create or replace function tests.hrr_1151(p_company uuid, p_emp uuid)
returns numeric language sql as $$
  select coalesce(sum(l.debit - l.credit), 0)::numeric(20, 2) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = 'employee_advances' and l.party_type = 'employee' and l.party_id = p_emp
$$;

create or replace function tests.hrr_row(p_rows jsonb, p_key text, p_val text)
returns jsonb language sql immutable as $$ select x from jsonb_array_elements(p_rows) x where x ->> p_key = p_val limit 1 $$;

-- a run of m0 for all branches, approved by the accountant (the lines' ids by employee)
create or replace function tests.hrr_run(r jsonb, p_month date, p_branch uuid default null, p_approve boolean default true)
returns uuid language plpgsql as $$
declare v uuid; c uuid := tests.hrr_k(r, 'company');
begin
  v := (tests.hrr_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, p_month, p_branch)) ->> 'id')::uuid;
  if p_approve then
    perform tests.hrr_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v));
  end if;
  return v;
end $$;

-- ------------------------------------------------------------------ hrr_01 report_payroll_summary
create or replace function tests.test_hrr_01_payroll_summary_ties_to_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_new('hrr01@x.test'); c uuid := tests.hrr_k(r, 'company');
  m0 date := (r ->> 'm0')::date; pm date := (r ->> 'pm')::date;
  e1 uuid; e2 uuid; e3 uuid; v_run uuid; v_cor uuid; v jsonb; f jsonb; x jsonb; b text; e jsonb; r2 jsonb;
begin
  e1 := tests.hrr_emp(r, 'موظف أول', 'main', 100000);
  e2 := tests.hrr_emp(r, 'موظف ثان', 'main', 200000);
  e3 := tests.hrr_emp(r, 'موظف ثالث', 'b', 150000);
  perform tests.hrr_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', m0 + 3, 'status', 'absent'),
    jsonb_build_object('employee_id', e3, 'day', m0 + 4, 'status', 'present', 'overtime_hours', 4))));
  perform tests.hrr_adv(r, e2, 30000, 3, m0);
  v_run := tests.hrr_run(r, m0, null, false);
  perform tests.hrr_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, tests.hrr_line(v_run, e3),
                                       jsonb_build_object('kind', 'bonus', 'amount', 5000, 'reason', 'حافز')));
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  -- a correction: +7,000 for e1, -2,000 for e3 (absorbed by the pay of the regular line)
  v_cor := (tests.hrr_as(r, 'hr', format('public.payroll_run_correct(%L, %L, %L)', c, v_run, 'تصحيح')) ->> 'id')::uuid;
  perform tests.hrr_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, tests.hrr_line(v_cor, e1),
                                       jsonb_build_object('kind', 'other', 'amount', 7000, 'reason', 'فرق')));
  perform tests.hrr_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, tests.hrr_line(v_cor, e3),
                                       jsonb_build_object('kind', 'other', 'amount', -2000, 'reason', 'فرق')));
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_cor));
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  -- a draft run of the next month (main) is not counted
  perform tests.hrr_run(r, pm, tests.hrr_k(r, 'main'), false);

  f := jsonb_build_object('from', m0, 'to', (r ->> 'cm')::date - 1);
  v := tests.hrr_as(r, 'hr', format('public.report_payroll_summary(%L, %L)', c, f));
  return next is(v ->> 'group_by', 'branch', 'hrr_01: grouped by branch by default');
  foreach b in array array['main', 'b'] loop
    x := tests.hrr_row(v -> 'rows', 'branch_id', r ->> b);
    return next is((x ->> 'net')::numeric, tests.hrr_acct(c, 'salaries_payable', tests.hrr_k(r, b), true),
                   'hrr_01: ' || b || ' net = the 2121 credit of the payroll entries (corrections once)');
    return next is((x ->> 'wages')::numeric, tests.hrr_acct(c, 'salaries_expense', tests.hrr_k(r, b), false),
                   'hrr_01: ' || b || ' wages = the 5211 debit of the payroll entries');
    return next is((x ->> 'advances')::numeric, tests.hrr_acct(c, 'employee_advances', tests.hrr_k(r, b), true),
                   'hrr_01: ' || b || ' advances = the 1151 credit of the payroll entries');
  end loop;
  x := tests.hrr_row(v -> 'rows', 'branch_id', r ->> 'main');
  return next is((x ->> 'employees')::int, 2, 'hrr_01: two employees in main');
  return next is((x ->> 'advances')::numeric, 10000.00, 'hrr_01: the installment of e2 is in main');
  return next is((v -> 'totals' ->> 'net')::numeric,
                 tests.hrr_acct(c, 'salaries_payable', tests.hrr_k(r, 'main'), true) + tests.hrr_acct(c, 'salaries_payable', tests.hrr_k(r, 'b'), true),
                 'hrr_01: the totals are the sum of the branches');
  return next is((v -> 'totals' ->> 'net')::numeric - (v -> 'totals' ->> 'paid')::numeric, (v -> 'totals' ->> 'outstanding')::numeric,
                 'hrr_01: outstanding = net - paid');
  return next is((tests.hrr_row(v -> 'rows', 'branch_id', r ->> 'b') ->> 'outstanding')::numeric, 0.00,
                 'hrr_01: branch b is fully paid (its correction delta absorbed)');
  return next is((tests.hrr_row(v -> 'rows', 'branch_id', r ->> 'main') ->> 'outstanding')::numeric, 7000.00,
                 'hrr_01: main still owes e1 his +7,000 correction');
  -- by employee
  v := tests.hrr_as(r, 'hr', format('public.report_payroll_summary(%L, %L)', c, f || '{"group_by": "employee"}'));
  x := tests.hrr_row(v -> 'rows', 'employee_id', e1::text);
  return next is((x ->> 'net')::numeric,
                 (select sum(l.net) from public.payroll_lines l where l.employee_id = e1 and l.run_id in (v_run, v_cor)),
                 'hrr_01: e1 by employee = his regular line + his correction');
  return next is(x ->> 'full_name', 'موظف أول', 'hrr_01: the employee row carries his name');
  return next is(jsonb_array_length(v -> 'rows'), 3, 'hrr_01: three employees');
  -- by month: the draft month is absent
  v := tests.hrr_as(r, 'hr', format('public.report_payroll_summary(%L, %L)', c, f || '{"group_by": "month"}'));
  return next is((select string_agg(j ->> 'month', ',') from jsonb_array_elements(v -> 'rows') j), to_char(m0, 'YYYY-MM'),
                 'hrr_01: by month, only the approved month (the draft is not counted)');
  -- the branch scope: hr of B
  v := tests.hrr_as(r, 'hrb', format('public.report_payroll_summary(%L, %L)', c, f));
  return next is((select string_agg(j ->> 'branch_id', ',') from jsonb_array_elements(v -> 'rows') j), r ->> 'b', 'hrr_01: hr of B reads B only');
  -- who may not
  foreach b in array array['mgr', 'cs'] loop
    e := tests.hrr_ase(r, b, format('public.report_payroll_summary(%L, %L)', c, f));
    return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.payroll.view', 'hrr_01: ' || b || ' is refused');
  end loop;
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'external_accountant', 'hr.payroll.view', false);
  e := tests.hrr_ase(r, 'ext', format('public.report_payroll_summary(%L, %L)', c, f));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrr_01: an external accountant whose hr.payroll.view was withdrawn is refused');
  -- filters
  e := tests.hrr_ase(r, 'hr', format('public.report_payroll_summary(%L, %L)', c, '{"foo": 1}'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'unknown_key', 'hrr_01: an unknown key = filters/unknown_key');
  e := tests.hrr_ase(r, 'hr', format('public.report_payroll_summary(%L, %L)', c, '{"group_by": "x"}'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'group_by', 'hrr_01: a bad group_by is refused');
  return next ok((select p.proconfig::text like '%statement_timeout=15s%' and p.provolatile = 'v' from pg_proc p
                   where p.oid = 'public.report_payroll_summary(uuid, jsonb)'::regprocedure), 'hrr_01: volatile with a 15 s timeout');
  -- fix round 1: isolation between companies - hr of this company asks another company's reports
  r2 := tests.hrr_new('hrr01x@x.test');
  foreach b in array array['report_payroll_summary', 'report_advances', 'report_attendance', 'report_leave_balances'] loop
    e := tests.hrr_ase(r, 'hr', format('public.%I(%L, %L)', b, r2 ->> 'company', '{}'));
    return next is(e ->> 'code', 'NOT_A_MEMBER', 'hrr_01: ' || b || ' of another company is refused');
  end loop;
end $$;

-- ------------------------------------------------------------------ hrr_02 report_advances
create or replace function tests.test_hrr_02_advances_tie_1151()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_new('hrr02@x.test'); c uuid := tests.hrr_k(r, 'company'); m0 date := (r ->> 'm0')::date;
  e1 uuid; e2 uuid; e3 uuid; a1 uuid; a2 uuid; a3 uuid; a4 uuid; v_run uuid; v_cor uuid; v jsonb; x jsonb; e jsonb; u text;
begin
  e1 := tests.hrr_emp(r, 'صاحب سلفة', 'main', 100000);
  e2 := tests.hrr_emp(r, 'سلفة ملغاة', 'main', 100000);
  e3 := tests.hrr_emp(r, 'منتهي الخدمة', 'b', 100000);
  a1 := tests.hrr_adv(r, e1, 30000, 3, m0);                       -- one installment deducted by the m0 run
  a2 := tests.hrr_adv(r, e2, 10000, 1, (r ->> 'cm')::date);       -- cancelled by voucher_cancel
  a3 := tests.hrr_adv(r, e3, 12000, 2, (r ->> 'cm')::date);       -- the employee then ends; he still owes it
  v_run := tests.hrr_run(r, m0);
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  -- an overpayment of e2 after the full pay becomes an advance without a voucher
  v_cor := (tests.hrr_as(r, 'hr', format('public.payroll_run_correct(%L, %L, %L)', c, v_run, 'زيادة')) ->> 'id')::uuid;
  perform tests.hrr_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, tests.hrr_line(v_cor, e2),
                                       jsonb_build_object('kind', 'other', 'amount', -4000, 'reason', 'زيادة')));
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_cor));
  select id into a4 from public.employee_advances where company_id = c and employee_id = e2 and voucher_id is null;
  perform tests.hrr_as(r, 'user', format('public.voucher_cancel(%L, %L, %L)', c, (select voucher_id from public.employee_advances where id = a2), 'خطأ'));
  perform tests.hrr_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e3, 'ended_on', r ->> 'today')));

  v := tests.hrr_as(r, 'hr', format('public.report_advances(%L, %L)', c, '{}'));
  return next is((select string_agg(j ->> 'employee_id' || '=' || (j ->> 'remaining')::numeric, ',' order by j ->> 'employee_id')
                    from jsonb_array_elements(v -> 'employees') j),
                 (select string_agg(q.id || '=' || tests.hrr_1151(c, q.id), ',' order by q.id::text) from (values (e1), (e2), (e3)) q(id)),
                 'hrr_02: each employee''s remaining = his 1151 balance');
  return next is((select string_agg(j ->> 'employee_id' || '=' || (j ->> 'remaining')::numeric, ',' order by j ->> 'employee_id')
                    from jsonb_array_elements(v -> 'employees') j),
                 (select string_agg(q.id || '=' || q.n, ',' order by q.id::text) from (values (e1, 20000.00), (e2, 4000.00), (e3, 12000.00)) q(id, n)),
                 'hrr_02: e1 20,000, e2 4,000 (converted), e3 12,000 (ended)');
  x := tests.hrr_row(v -> 'rows', 'id', a1::text);
  return next is((x ->> 'deducted')::numeric || ':' || (x ->> 'remaining')::numeric || ':' || (x ->> 'source') || ':' || (x ->> 'status'),
                 '10000.00:20000.00:voucher:active', 'hrr_02: a voucher advance partly deducted');
  return next is(x ->> 'next_month', to_char(m0 + interval '1 month', 'YYYY-MM'), 'hrr_02: its next installment month');
  x := tests.hrr_row(v -> 'rows', 'id', a2::text);
  return next is((x ->> 'remaining')::numeric || ':' || (x ->> 'status'), '0.00:cancelled', 'hrr_02: a cancelled advance owes nothing');
  x := tests.hrr_row(v -> 'rows', 'id', a4::text);
  return next is((x ->> 'source') || ':' || coalesce(x ->> 'voucher_number', '-') || ':' || (x ->> 'source_run_number') || ':' || (x ->> 'remaining')::numeric,
                 'payroll_correction:-:' || (select number from public.payroll_runs where id = v_cor) || ':4000.00',
                 'hrr_02: a converted overpayment: no voucher, the correction run named');
  x := tests.hrr_row(v -> 'rows', 'id', a3::text);
  return next is((x ->> 'employee_status') || ':' || (x ->> 'remaining')::numeric, 'ended:12000.00', 'hrr_02: an ended employee still owes');
  return next is((v -> 'totals' ->> 'remaining')::numeric, 36000.00, 'hrr_02: the total remaining');
  v := tests.hrr_as(r, 'hr', format('public.report_advances(%L, %L)', c, '{"employee_status": "ended"}'));
  return next is((select string_agg(j ->> 'id', ',') from jsonb_array_elements(v -> 'rows') j), a3::text, 'hrr_02: the ended employees only');
  v := tests.hrr_as(r, 'hr', format('public.report_advances(%L, %L)', c, '{"status": "active"}'));
  return next is(jsonb_array_length(v -> 'rows'), 3, 'hrr_02: the active advances only');
  -- who reads it
  v := tests.hrr_as(r, 'acc', format('public.report_advances(%L, %L)', c, '{}'));
  return next is(jsonb_array_length(v -> 'rows'), 4, 'hrr_02: the accountant (a payroll right) reads it');
  v := tests.hrr_as(r, 'hrb', format('public.report_advances(%L, %L)', c, '{}'));
  return next is((select string_agg(j ->> 'id', ',') from jsonb_array_elements(v -> 'rows') j), a3::text, 'hrr_02: hr of B reads B only');
  foreach u in array array['mgr', 'cs'] loop
    e := tests.hrr_ase(r, u, format('public.report_advances(%L, %L)', c, '{}'));
    return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrr_02: ' || u || ' (no advances right) is refused');
  end loop;
  e := tests.hrr_ase(r, 'hr', format('public.report_advances(%L, %L)', c, '{"from": "2020-01-01"}'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'unknown_key', 'hrr_02: an unknown key = filters/unknown_key');
end $$;

-- ------------------------------------------------------------------ hrr_03 report_attendance
create or replace function tests.test_hrr_03_attendance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_new('hrr03@x.test'); c uuid := tests.hrr_k(r, 'company'); m0 date := (r ->> 'm0')::date;
  m0e date := ((r ->> 'm0')::date + interval '1 month')::date - 1;
  e1 uuid; e3 uuid; v jsonb; x jsonb; e jsonb; u text; f jsonb;
begin
  e1 := tests.hrr_emp(r, 'حاضر', 'main', 100000);
  e3 := tests.hrr_emp(r, 'فرع ب', 'b', 100000);
  perform tests.hrr_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', m0 + 1, 'status', 'absent'),
    jsonb_build_object('employee_id', e1, 'day', m0 + 2, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'),
    jsonb_build_object('employee_id', e1, 'day', m0 + 3, 'status', 'present', 'late_minutes', 30),
    jsonb_build_object('employee_id', e1, 'day', m0 + 4, 'status', 'present', 'overtime_hours', 2),
    jsonb_build_object('employee_id', e3, 'day', m0 + 1, 'status', 'absent'))));
  f := jsonb_build_object('from', m0, 'to', m0e);
  v := tests.hrr_as(r, 'hr', format('public.report_attendance(%L, %L)', c, f));
  x := tests.hrr_row(v -> 'rows', 'employee_id', e1::text);
  return next is(concat_ws(':', x ->> 'days', x ->> 'present_days', x ->> 'absent_days', x ->> 'leave_days', x ->> 'late_days',
                           x ->> 'late_minutes', (x ->> 'overtime_hours')::numeric),
                 concat_ws(':', m0e - m0 + 1, m0e - m0 - 1, 1, 1, 1, 30, 2.00), 'hrr_03: e1''s month: absent 1, leave 1, late 30 min, overtime 2 h');
  return next is(x -> 'leave' -> 0 ->> 'code', 'UNPAID', 'hrr_03: the leave by type');
  return next is(jsonb_array_length(v -> 'rows'), 2, 'hrr_03: hr reads both branches');
  return next ok(v::text !~ '"(basic|net|salary|salary_basic|amount)"', 'hrr_03: no pay in the attendance report');
  v := tests.hrr_as(r, 'mgr', format('public.report_attendance(%L, %L)', c, f));
  return next is((select string_agg(j ->> 'employee_id', ',') from jsonb_array_elements(v -> 'rows') j), e1::text,
                 'hrr_03: the branch manager reads his branch');
  foreach u in array array['cs', 'acc'] loop
    e := tests.hrr_ase(r, u, format('public.report_attendance(%L, %L)', c, f));
    return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrr_03: ' || u || ' is refused');
  end loop;
  e := tests.hrr_ase(r, 'hr', format('public.report_attendance(%L, %L)', c, '{"month": 1}'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'unknown_key', 'hrr_03: an unknown key = filters/unknown_key');
end $$;

-- ------------------------------------------------------------------ hrr_04 report_leave_balances
create or replace function tests.test_hrr_04_leave_balances()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_new('hrr04@x.test'); c uuid := tests.hrr_k(r, 'company'); m0 date := (r ->> 'm0')::date;
  e1 uuid; e3 uuid; v jsonb; x jsonb; e jsonb; y int := extract(year from (r ->> 'm0')::date)::int;
begin
  e1 := tests.hrr_emp(r, 'إجازة', 'main', 100000);
  e3 := tests.hrr_emp(r, 'بلا إجازة', 'b', 100000);
  perform tests.hrr_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', m0 + 1, 'status', 'leave', 'leave_type_id', r ->> 'annual'),
    jsonb_build_object('employee_id', e1, 'day', m0 + 2, 'status', 'leave', 'leave_type_id', r ->> 'annual'),
    jsonb_build_object('employee_id', e1, 'day', m0 + 3, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'))));
  v := tests.hrr_as(r, 'hr', format('public.report_leave_balances(%L, %L)', c, jsonb_build_object('year', y)));
  x := tests.hrr_row(tests.hrr_row(v -> 'rows', 'employee_id', e1::text) -> 'balances', 'code', 'ANNUAL');
  return next is(concat_ws(':', x ->> 'entitled', x ->> 'used', x ->> 'available'), '20.0:2.0:18.0', 'hrr_04: annual 20, used 2, 18 left');
  x := tests.hrr_row(tests.hrr_row(v -> 'rows', 'employee_id', e1::text) -> 'balances', 'code', 'UNPAID');
  return next is(coalesce(x ->> 'entitled', '-') || ':' || (x ->> 'used')::numeric, '-:1.0', 'hrr_04: unpaid has no balance, 1 day used');
  x := tests.hrr_row(tests.hrr_row(v -> 'rows', 'employee_id', e3::text) -> 'balances', 'code', 'ANNUAL');
  return next is(concat_ws(':', x ->> 'entitled', x ->> 'used', x ->> 'available'), '20.0:0.0:20.0', 'hrr_04: no leave yet = the annual days');
  v := tests.hrr_as(r, 'mgr', format('public.report_leave_balances(%L, %L)', c, jsonb_build_object('year', y)));
  return next is(jsonb_array_length(v -> 'rows'), 1, 'hrr_04: the branch manager reads his branch');
  e := tests.hrr_ase(r, 'cs', format('public.report_leave_balances(%L, %L)', c, '{}'));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'hrr_04: a cashier is refused');
  e := tests.hrr_ase(r, 'hr', format('public.report_leave_balances(%L, %L)', c, '{"year": 1990}'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'year', 'hrr_04: a year out of range is refused');
end $$;

-- ------------------------------------------------------------------ hrr_05 branch scope (fix round 1)
create or replace function tests.test_hrr_05_branch_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_new('hrr05@x.test'); c uuid := tests.hrr_k(r, 'company'); m0 date := (r ->> 'm0')::date;
  f jsonb; y int := extract(year from (r ->> 'm0')::date)::int; e1 uuid; e3 uuid; a3 uuid; v jsonb; x jsonb;
begin
  f := jsonb_build_object('from', m0, 'to', ((r ->> 'm0')::date + interval '1 month')::date - 1);
  e1 := tests.hrr_emp(r, 'انتقل إلى ب', 'main', 100000);
  e3 := tests.hrr_emp(r, 'انتقل إلى الرئيسي', 'b', 100000);
  a3 := tests.hrr_adv(r, e3, 6000, 2, (r ->> 'cm')::date);   -- an advance of branch B
  -- days recorded in the old branch, then the moves, then days in the new branch
  perform tests.hrr_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', m0 + 1, 'status', 'absent'),
    jsonb_build_object('employee_id', e1, 'day', m0 + 2, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'),
    jsonb_build_object('employee_id', e3, 'day', m0 + 1, 'status', 'absent'))));
  perform tests.hrr_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e1, 'branch_id', r ->> 'b')));
  perform tests.hrr_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e3, 'branch_id', r ->> 'main')));
  perform tests.hrr_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', m0 + 5, 'status', 'absent'),
    jsonb_build_object('employee_id', e1, 'day', m0 + 6, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'))));
  -- attendance
  v := tests.hrr_as(r, 'hrb', format('public.report_attendance(%L, %L)', c, f));
  return next is((select string_agg(j ->> 'employee_id', ',') from jsonb_array_elements(v -> 'rows') j), e1::text,
                 'hrr_05: hr of B lists only the employees now in B (not the one who moved out)');
  x := tests.hrr_row(v -> 'rows', 'employee_id', e1::text);
  return next is((x ->> 'absent_days') || ':' || (x ->> 'leave_days'), '1:1', 'hrr_05: ... counting only the days recorded in B');
  return next ok(v::text !~ 'انتقل إلى الرئيسي', 'hrr_05: ... and never the name of the one who moved out');
  v := tests.hrr_as(r, 'hr', format('public.report_attendance(%L, %L)', c, f));
  x := tests.hrr_row(v -> 'rows', 'employee_id', e1::text);
  return next is((x ->> 'absent_days') || ':' || (x ->> 'leave_days'), '2:2', 'hrr_05: hr of every branch counts both branches');
  -- leave balances
  v := tests.hrr_as(r, 'hrb', format('public.report_leave_balances(%L, %L)', c, jsonb_build_object('year', y)));
  return next is((select string_agg(j ->> 'employee_id', ',') from jsonb_array_elements(v -> 'rows') j), e1::text,
                 'hrr_05: leave balances of hr of B: only the employees now in B');
  return next is(tests.hrr_row(tests.hrr_row(v -> 'rows', 'employee_id', e1::text) -> 'balances', 'code', 'UNPAID') ->> 'used', '1.0',
                 'hrr_05: ... the unpaid days of B only');
  v := tests.hrr_as(r, 'hr', format('public.report_leave_balances(%L, %L)', c, jsonb_build_object('year', y)));
  return next is(tests.hrr_row(tests.hrr_row(v -> 'rows', 'employee_id', e1::text) -> 'balances', 'code', 'UNPAID') ->> 'used', '2.0',
                 'hrr_05: hr of every branch: both');
  -- advances: the advance of B stays (its amounts), its employee (now in main) is not named
  v := tests.hrr_as(r, 'hrb', format('public.report_advances(%L, %L)', c, '{}'));
  x := tests.hrr_row(v -> 'rows', 'id', a3::text);
  return next is(coalesce(x ->> 'employee_name', '-') || ':' || coalesce(x ->> 'employee_code', '-') || ':' || coalesce(x ->> 'employee_status', '-')
                 || ':' || (x ->> 'remaining')::numeric, '-:-:-:6000.00', 'hrr_05: hr of B: the advance of B, its employee not named');
  return next ok(v::text !~ 'انتقل إلى الرئيسي', 'hrr_05: ... nowhere in the answer');
  v := tests.hrr_as(r, 'hrb', format('public.report_advances(%L, %L)', c, '{"employee_status": "active"}'));
  return next is(jsonb_array_length(v -> 'rows'), 0, 'hrr_05: ... nor found by filtering on his hidden status');
  v := tests.hrr_as(r, 'hr', format('public.report_advances(%L, %L)', c, '{}'));
  return next is(tests.hrr_row(v -> 'rows', 'id', a3::text) ->> 'employee_name', 'انتقل إلى الرئيسي', 'hrr_05: hr of every branch sees the name');
end $$;

-- ------------------------------------------------------------------ payslip fixture: e1 (bank account, components, a bonus), e2, e3 (B)
create or replace function tests.hrr_slip(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.hrr_new(p_email); c uuid := tests.hrr_k(r, 'company'); m0 date := (r ->> 'm0')::date;
  e1 uuid; e2 uuid; e3 uuid; v_run uuid; v_draft uuid; k text;
begin
  e1 := tests.hrr_emp(r, 'سارة القسيمة', 'main', 100000, '{"pay_method": "bank", "bank_account_display": "BNK-778899"}');
  e2 := tests.hrr_emp(r, 'زميل آخر', 'main', 90000);
  e3 := tests.hrr_emp(r, 'موظف ب', 'b', 80000);
  foreach k in array array['HOUSING:10', 'SI_EMPLOYEE:5', 'SI_EMPLOYER:8'] loop
    perform tests.hrr_as(r, 'hr', format('public.employee_component_set(%L, %L, %L)', c, e1, jsonb_build_object(
      'component_id', (select id from public.pay_components where company_id = c and code = split_part(k, ':', 1)),
      'rate', split_part(k, ':', 2)::numeric, 'effective_from', '2020-01-01')));
  end loop;
  v_run := tests.hrr_run(r, m0, null, false);
  perform tests.hrr_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, tests.hrr_line(v_run, e1),
                                       jsonb_build_object('kind', 'bonus', 'amount', 2500, 'reason', 'سبب داخلي خاص')));
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  v_draft := tests.hrr_run(r, (r ->> 'pm')::date, tests.hrr_k(r, 'main'), false);
  return r || jsonb_build_object('e1', e1, 'e2', e2, 'e3', e3, 'run', v_run, 'l1', tests.hrr_line(v_run, e1), 'l3', tests.hrr_line(v_run, e3),
                                 'ld', tests.hrr_line(v_draft, e1));
end $$;

create or replace function tests.hrr_view(p_token text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_anon();
  v := public.public_document_view(p_token);
  perform tests.as_postgres();
  return v;
end $$;

-- ------------------------------------------------------------------ slip_01 expiry
create or replace function tests.test_slip_01_expires_in_7_days()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_slip('slip01@x.test'); c uuid := tests.hrr_k(r, 'company'); t1 text; t2 text; t3 text;
begin
  t1 := tests.hrr_as(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1')) #>> '{}';
  return next ok(t1 ~ '^[A-Za-z0-9_-]{43}$', 'slip_01: a token');
  return next is((select expires_at from private.share_links where token = t1), now() + interval '7 days', 'slip_01: it expires 7 days after its creation');
  t2 := tests.hrr_as(r, 'acc', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1')) #>> '{}';
  return next is(t2, t1, 'slip_01: the live link is returned again');
  return next is(tests.hrr_view(t1) ->> 'type', 'payslip', 'slip_01: the page opens while live');
  update private.share_links set expires_at = now() - interval '1 second' where token = t1;
  return next is(tests.hrr_err(format('select public.public_document_view(%L)', t1)) ->> 'code', 'NOT_FOUND', 'slip_01: an expired link is not found');
  t3 := tests.hrr_as(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1')) #>> '{}';
  return next ok(t3 <> t1 and (select expires_at from private.share_links where token = t3) = now() + interval '7 days',
                 'slip_01: after expiry a new link, again for 7 days');
  -- other document types keep no expiry
  return next is((select count(*)::int from private.share_links where document_type <> 'payslip' and expires_at is not null), 0,
                 'slip_01: no other type gets an expiry');
end $$;

-- ------------------------------------------------------------------ slip_02 revoke, draft, unknown, POS
create or replace function tests.test_slip_02_revoke()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_slip('slip02@x.test'); c uuid := tests.hrr_k(r, 'company'); t1 text; v jsonb; e jsonb;
begin
  t1 := tests.hrr_as(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1')) #>> '{}';
  v := tests.hrr_as(r, 'hr', format('public.share_link_revoke(%L, %L, %L)', c, 'payslip', r ->> 'l1'));
  return next is(v ->> 'revoked', '1', 'slip_02: one link revoked');
  return next is(tests.hrr_err(format('select public.public_document_view(%L)', t1)) ->> 'code', 'NOT_FOUND', 'slip_02: a revoked link is not found');
  e := tests.hrr_ase(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'ld'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'doc_id/not_posted',
                 'slip_02: a line of a draft run is not shareable');
  e := tests.hrr_ase(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'slip_02: an unknown line = NOT_FOUND');
  e := tests.hrr_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'payslip', r ->> 'l1', repeat('a', 43),
                            (select id from public.company_members where company_id = c and user_id = tests.hrr_k(r, 'hr'))));
  return next is(e ->> 'code', 'NOT_FOUND', 'slip_02: a POS device never registers a payslip token');
end $$;

-- ------------------------------------------------------------------ slip_03 who may share
create or replace function tests.test_slip_03_no_payroll_view_no_link()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_slip('slip03@x.test'); c uuid := tests.hrr_k(r, 'company'); e jsonb; u text; t text; r2 jsonb;
begin
  foreach u in array array['mgr', 'cs', 'hrb'] loop
    e := tests.hrr_ase(r, u, format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1'));
    return next is(e ->> 'code', 'NOT_FOUND', 'slip_03: ' || u || ' makes no link for a main payslip');
  end loop;
  t := tests.hrr_as(r, 'hrb', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l3')) #>> '{}';
  return next ok(t ~ '^[A-Za-z0-9_-]{43}$', 'slip_03: hr of B shares a payslip of B');
  e := tests.hrr_ase(r, 'mgr', format('public.share_link_revoke(%L, %L, %L)', c, 'payslip', r ->> 'l3'));
  return next is(e ->> 'code', 'NOT_FOUND', 'slip_03: the branch manager revokes nothing either');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'hr', 'hr.payroll.view', false);
  e := tests.hrr_ase(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1'));
  return next is(e ->> 'code', 'NOT_FOUND', 'slip_03: hr whose hr.payroll.view was withdrawn makes no link');
  return next is((select count(*)::int from private.share_links where company_id = c and document_type = 'payslip'), 1,
                 'slip_03: only the one allowed link exists');
  -- fix round 1: a payroll line of another company
  r2 := tests.hrr_slip('slip03x@x.test');
  e := tests.hrr_ase(r, 'acc', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r2 ->> 'l1'));
  return next is(e ->> 'code', 'NOT_FOUND', 'slip_03: another company''s line under this company = NOT_FOUND');
  e := tests.hrr_ase(r, 'acc', format('public.share_link_create(%L, %L, %L)', r2 ->> 'company', 'payslip', r2 ->> 'l1'));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'slip_03: under the other company = NOT_A_MEMBER');
  return next is((select count(*)::int from private.share_links where document_type = 'payslip' and document_id = tests.hrr_k(r2, 'l1')), 0,
                 'slip_03: no link to the other company''s payslip');
end $$;

-- ------------------------------------------------------------------ slip_04 the public page
create or replace function tests.test_slip_04_public_page_fields()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_slip('slip04@x.test'); c uuid := tests.hrr_k(r, 'company'); t text; v jsonb; l jsonb;
begin
  t := tests.hrr_as(r, 'hr', format('public.share_link_create(%L, %L, %L)', c, 'payslip', r ->> 'l1')) #>> '{}';
  v := tests.hrr_view(t);
  select to_jsonb(x) into l from public.payroll_lines x where x.id = tests.hrr_k(r, 'l1');
  return next is((select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(v) k), 'adjustments,branch,company,document,employee,lines,type',
                 'slip_04: the top-level keys (no customer, no supplier)');
  return next is((select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(v -> 'employee') k), 'code,name', 'slip_04: the employee: name and code');
  return next is(v -> 'employee' ->> 'name', 'سارة القسيمة', 'slip_04: his name');
  return next is((select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(v -> 'document') k),
                 'absence,absent_days,adjustments,advances,allowances,basic,currency,days_served,deductions,kind,late,late_minutes,month,net,number,overtime,overtime_hours,paid_amount,salary_basic,salary_currency,status',
                 'slip_04: the document keys');
  return next is(v -> 'document' ->> 'month', to_char((r ->> 'm0')::date, 'YYYY-MM'), 'slip_04: the month');
  return next is((v -> 'document' ->> 'net')::numeric, (l ->> 'net')::numeric, 'slip_04: the net of his line');
  return next is((select string_agg(x ->> 'code' || '=' || (x ->> 'amount')::numeric, ',' order by x ->> 'code') from jsonb_array_elements(v -> 'lines') x),
                 'HOUSING=10000.00,SI_EMPLOYEE=5000.00', 'slip_04: the allowance and the deduction (no employer contribution)');
  return next is((select string_agg(k, ',' order by k collate "C") from jsonb_array_elements(v -> 'lines') x, jsonb_object_keys(x) k where x ->> 'code' = 'HOUSING'),
                 'amount,code,kind,name_ar', 'slip_04: a component line carries no account');
  return next is((select string_agg(x ->> 'kind' || '=' || (x ->> 'amount')::numeric, ',') from jsonb_array_elements(v -> 'adjustments') x), 'bonus=2500.00',
                 'slip_04: the bonus, without its reason');
  return next ok(v::text !~ 'BNK-778899', 'slip_04: no bank account');
  return next ok(v::text !~ '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', 'slip_04: no id of any kind');
  return next ok(v::text !~ 'زميل آخر' and v::text !~ 'موظف ب', 'slip_04: no other employee');
  return next ok(v::text !~ 'سبب داخلي', 'slip_04: no adjustment reason');
  return next ok(v::text !~ 'SI_EMPLOYER' and v::text !~ 'employer', 'slip_04: no employer contribution');
end $$;
