-- T005 Task 8 (migration 20270120000008): payroll runs with privacy-preserving entries (PRD 06 §6, §7, §9).
--   pay_01 50 employees in 3 branches: created and approved in < 5 s; one entry, balanced, one line per (branch, account), no employee party
--          except 1151
--   pay_02 hired on day 16 of a 30-day month at 300,000 => basic 150,000 (and ended on day 10 => 100,000)
--   pay_03 an installment of 100,000 against a net of 60,000 => 60,000 deducted and an extra installment of 40,000 after the last
--   pay_04 an advance of 300,000 in 3 installments: 100,000 in each of three runs, the advance settled and its 1151 balance 0
--   pay_05 a second approve = DOCUMENT_NOT_DRAFT and one entry
--   pay_06 a second regular run of the month (same branch, or all branches) = DUPLICATE {run_id}; after cancelling, allowed
--   pay_07 recalculate after attendance (absence, unpaid leave, lateness, overtime) keeps the manual adjustments; a day in an approved run is
--          refused day/payroll_approved, in a draft or cancelled run it is accepted (carry 2)
--   pay_08 an employee who moved between branches: his line is in the branch of his last day of service in the month
--   pay_09 a USD salary: the draft estimates at today's rate, the approval fixes the approval-day rate
--   pay_10 partial pay then the rest => paid; a second pay = already_paid; a box of another branch => 1155 lines; a cancelled pay voucher
--          gives the amount back to the run
--   pay_11 end of service as a manual adjustment (and the adjustment rules)
--   pay_12 an employee ending in the month with an advance: every remaining installment is due, capped by his net; the rest stays owed
--   pay_13 a correction run (payroll_run_correct): zero lines, signed adjustments, the deltas posted and paid; (fix round 1, I3) the pay of
--          the regular run absorbs the approved negative deltas (cash = net - delta; a pay with nothing left in cash has no voucher; never twice)
--   pay_14 (fix round 1) an installment never deducted in an approved month may be postponed, a deducted one may not (carry 3); isolation
--          between companies and branches (payroll_payments / payroll_payment_lines by branch)
--   pay_15 (fix round 1) late_rule unit 'hour': whole started hours beyond the grace
--   pay_17 (fix round 1, I3b) a negative correction approved after the full pay becomes an advance (Dr 1151 / Cr 2121, no box); the next
--          run deducts it; advance_cancel reverses its 1151 balance (the delta is open on 2121 again); (fix round 2, N3) advance_cancel is
--          refused IN_USE has_deductions on a partly deducted converted advance and BRANCH_OUT_OF_SCOPE for hr of another branch
--   pay_16 (fix round 1, I2) an approve whose recomputation would add or remove an employee or drop an adjustment = run_id/changed
--   pay_privacy_01..06 (Review Focus 4) the roles branch_manager, cashier, storekeeper, hr, accountant, external_accountant without
--          hr.payroll.view x the paths: payroll_lines, employee_salary, entry lines with an employee party, report_general_ledger 5211,
--          the dashboard, audit_log_list, the payroll RPCs
-- Helpers are local (not test_-prefixed).

create or replace function tests.pay_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

create or replace function tests.pay_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- a statement (an expression returning jsonb) as a user; raises like the RPC
create or replace function tests.pay_as(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.pay_k(r, p_user));
  execute 'select (' || p_expr || ')::jsonb' into v;
  perform tests.as_postgres();
  return v;
end $$;

-- the error of a statement as a user (null when none)
create or replace function tests.pay_ase(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.pay_k(r, p_user));
  v := tests.pay_err('select ' || p_expr);
  perform tests.as_postgres();
  return v;
end $$;

-- a company through onboarding (owner `user`), branches MAIN, B (and C), members: hr (all), hrb (hr of B), mgr (branch manager of MAIN),
-- cs (cashier of MAIN), sk (storekeeper of MAIN), acc (accountant), ext (external accountant); the months: cm (this month), pm (the last
-- one), m30 (the latest past month of 30 days); the fiscal years back to the earliest month a test uses
create or replace function tests.pay_new(p_email text, p_branches int default 2)
returns jsonb language plpgsql as $$
declare
  v_u uuid := tests.create_user(p_email);
  c uuid; m uuid; b uuid; b3 uuid; v_tz text; v_today date; v_cm date; v_m30 date; v_k int := 1; v_min date; v_y int; v_fy uuid;
  r jsonb; v jsonb := '{}'::jsonb; x text;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B', 'فرع ب') returning id into b;
  if p_branches >= 3 then
    insert into public.branches (company_id, code, name_ar) values (c, 'C', 'فرع ج') returning id into b3;
  end if;
  foreach x in array array['hr:hr:', 'hrb:hr:B', 'mgr:branch_manager:MAIN', 'cs:cashier:MAIN', 'sk:storekeeper:MAIN', 'acc:accountant:',
                           'ext:external_accountant:'] loop
    v := v || jsonb_build_object(split_part(x, ':', 1), tests.create_user(split_part(x, ':', 1) || '.' || p_email));
    perform tests.add_member(c, (v ->> split_part(x, ':', 1))::uuid, split_part(x, ':', 2),
                             case when split_part(x, ':', 3) = '' then null else array[split_part(x, ':', 3)] end);
  end loop;
  select timezone into v_tz from public.companies where id = c;
  v_today := (now() at time zone v_tz)::date;
  v_cm := date_trunc('month', v_today)::date;
  loop
    v_m30 := (v_cm - make_interval(months => v_k))::date;
    exit when extract(day from (v_m30 + interval '1 month' - interval '1 day'))::int = 30;
    v_k := v_k + 1;
  end loop;
  -- the fiscal years the months need (a run in January reaches into the year before)
  select min(f.start_date) into v_min from public.fiscal_years f where f.company_id = c;
  while v_min > least(v_m30, (v_cm - interval '3 months')::date) loop
    v_y := extract(year from v_min)::int - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (c, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select c, v_fy, (make_date(v_y, 1, 1) + make_interval(months => g.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => g.n + 1))::date - 1)
      from generate_series(0, 11) as g(n);
    v_min := make_date(v_y, 1, 1);
  end loop;
  return v || jsonb_build_object('user', v_u, 'company', c, 'main', m, 'b', b, 'c3', b3, 'today', v_today, 'cm', v_cm,
    'pm', (v_cm - interval '1 month')::date, 'm30', v_m30,
    'box', (select id from public.cash_accounts where company_id = c and branch_id = m and currency = 'SDG' limit 1),
    'unpaid', (select id from public.leave_types where company_id = c and code = 'UNPAID'));
end $$;

-- an employee (as hr) with a basic salary effective from his hire date; returns his id
create or replace function tests.pay_emp(r jsonb, p_name text, p_branch text, p_basic numeric, p_hired date default '2020-01-01',
                                         p_currency text default 'SDG')
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.pay_k(r, 'hr'));
  v := (public.employee_upsert(tests.pay_k(r, 'company'), jsonb_build_object('full_name', p_name, 'branch_id', r ->> p_branch,
                                                                            'hired_on', p_hired)) ->> 'id')::uuid;
  perform public.employee_salary_set(tests.pay_k(r, 'company'), v, jsonb_build_object('effective_from', p_hired, 'basic', p_basic, 'currency', p_currency));
  perform tests.as_postgres();
  return v;
end $$;

-- the line of an employee in a run (the stored row, as postgres)
create or replace function tests.pay_line(p_run uuid, p_emp uuid)
returns jsonb language plpgsql as $$
begin
  return (select to_jsonb(l) from public.payroll_lines l where l.run_id = p_run and l.employee_id = p_emp);
end $$;

-- an advance (as hr) of one employee, paid from the main box, whose installments are then moved (as postgres) to start at p_month
create or replace function tests.pay_adv(r jsonb, p_emp uuid, p_amount numeric, p_n int, p_month date)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.pay_k(r, 'hr'));
  v := (public.advance_create(tests.pay_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', p_emp,
          'amount', p_amount, 'installments', p_n, 'start_month', to_char((r ->> 'cm')::date, 'YYYY-MM'), 'cash_account_id', r ->> 'box')) ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.employee_advances set start_month = p_month where id = v;
  update public.advance_installments set month = (p_month + make_interval(months => seq - 1))::date where advance_id = v;
  return v;
end $$;

-- the 1151 balance of an employee
create or replace function tests.pay_1151(p_company uuid, p_emp uuid)
returns numeric language sql as $$
  select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = 'employee_advances' and l.party_type = 'employee' and l.party_id = p_emp
$$;

-- the invariants proved after each scenario
create or replace function tests.pay_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from public.payroll_runs r
                   where r.company_id = p_company and r.status in ('approved', 'paid')
                     and (select count(*) from public.journal_entries e where e.company_id = p_company and e.source_type = 'payroll_run'
                                                                          and e.source_id = r.id) <> (case when r.entry_id is null then 0 else 1 end)), 0,
                 p_label || 'one entry per approved run (none for a draft or cancelled one)');
  return next is((select count(*)::int from public.journal_entries e where e.company_id = p_company and e.source_type = 'payroll_run'
                     and not exists (select 1 from public.payroll_runs r where r.company_id = p_company and r.id = e.source_id
                                       and r.entry_id = e.id and r.status in ('approved', 'paid'))), 0,
                 p_label || 'every payroll entry is the entry of an approved run');
  return next is((select count(*)::int from public.journal_entries e
                   where e.company_id = p_company
                     and (select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.company_id = p_company and l.entry_id = e.id) <> 0), 0,
                 p_label || 'every entry balances');
  return next is((select count(*)::int from public.journal_lines l
                    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.company_id = p_company and e.source_type = 'payroll_run'
                     and (l.party_id is not null) <> (a.system_key is not distinct from 'employee_advances')), 0,
                 p_label || 'payroll entries: an employee party on the 1151 lines only, and on every one of them');
  return next is((select count(*)::int from (select l.entry_id, l.branch_id, l.account_id, l.party_id from public.journal_lines l
                    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                   where l.company_id = p_company and e.source_type = 'payroll_run'
                   group by 1, 2, 3, 4 having count(*) > 1) x), 0,
                 p_label || 'payroll entries: one line per (branch, account) (per employee on 1151)');
  return next is((select count(*)::int from public.employees e
                   where e.company_id = p_company
                     and tests.pay_1151(p_company, e.id)
                         <> coalesce((select sum(i.amount) from public.advance_installments i
                                        join public.employee_advances a on a.company_id = i.company_id and a.id = i.advance_id
                                       where i.company_id = p_company and a.employee_id = e.id and a.status = 'active' and i.status = 'scheduled'), 0)), 0,
                 p_label || '1151 per employee = the scheduled installments of his active advances');
  return next is((select coalesce(sum(l.credit - l.debit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.company_id = p_company and a.system_key = 'salaries_payable'),
                 (select coalesce(sum(pl.net - pl.paid_amount), 0) from public.payroll_lines pl
                    join public.payroll_runs r on r.company_id = pl.company_id and r.id = pl.run_id
                   where pl.company_id = p_company and r.status in ('approved', 'paid')),
                 p_label || '2121 = approved net - paid');
  return next is((select count(*)::int from public.branches b
                   where b.company_id = p_company
                     and (select coalesce(sum(l.credit - l.debit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                           where l.company_id = p_company and a.system_key = 'salaries_payable' and l.branch_id = b.id)
                         <> (select coalesce(sum(pl.net - pl.paid_amount), 0) from public.payroll_lines pl
                               join public.payroll_runs r on r.company_id = pl.company_id and r.id = pl.run_id
                              where pl.company_id = p_company and pl.branch_id = b.id and r.status in ('approved', 'paid'))), 0,
                 p_label || '2121 per branch = the approved net - paid of the lines of that branch');
  return next is((select count(*)::int from public.payroll_lines pl where pl.company_id = p_company
                     and (pl.paid_amount < least(pl.net, 0) or pl.paid_amount > greatest(pl.net, 0)
                          or pl.paid_amount <> coalesce((select sum(x.amount) from public.payroll_payment_lines x
                                                           join public.payroll_payments p on p.company_id = x.company_id and p.id = x.payment_id
                                                          where x.company_id = p_company and x.line_id = pl.id and p.status = 'posted'), 0)
                                        - coalesce((select sum(a.amount) from public.employee_advances a
                                                     where a.company_id = p_company and a.payroll_line_id = pl.id and a.status <> 'cancelled'), 0))), 0,
                 p_label || 'paid_amount = the posted payments of the line (absorbed deltas included) - the advances it converted, between 0 and the net');
  return next is((select count(*)::int from public.vouchers v
                   where v.company_id = p_company and v.status <> 'draft'
                     and (select count(*) from public.journal_entries e where e.company_id = p_company and e.source_type = 'voucher'
                                                                          and e.source_id = v.id and e.id = v.journal_entry_id) <> 1), 0,
                 p_label || 'every posted voucher has exactly one voucher entry');
  return next is((select count(*)::int from public.employee_advances a
                   where a.company_id = p_company
                     and a.amount <> (select sum(i.amount) from public.advance_installments i
                                       where i.company_id = p_company and i.advance_id = a.id and i.status <> 'postponed')), 0,
                 p_label || 'every advance: its scheduled + deducted installments sum to its amount');
end $$;

-- ------------------------------------------------------------------ pay_01 50 employees in 3 branches
create or replace function tests.test_pay_01_fifty_employees_three_branches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay01@x.test', 3);
  c uuid := tests.pay_k(r, 'company');
  v jsonb; v_run uuid; i int; e uuid; t0 timestamptz; v_ms numeric; v_e uuid;
  v_hous uuid; v_sie uuid; v_sir uuid; v_tax uuid;
begin
  perform tests.as_user(tests.pay_k(r, 'hr'));
  select id into v_hous from public.pay_components where company_id = c and code = 'HOUSING';
  select id into v_sie from public.pay_components where company_id = c and code = 'SI_EMPLOYEE';
  select id into v_sir from public.pay_components where company_id = c and code = 'SI_EMPLOYER';
  select id into v_tax from public.pay_components where company_id = c and code = 'INCOME_TAX';
  perform public.pay_component_upsert(c, jsonb_build_object('id', v_hous, 'name_ar', 'بدل سكن', 'kind', 'allowance', 'calc', 'percent_of_basic', 'rate', 10));
  perform public.pay_component_upsert(c, jsonb_build_object('id', v_sie, 'name_ar', 'تأمينات - موظف', 'kind', 'deduction', 'calc', 'percent_of_basic', 'rate', 8));
  perform public.pay_component_upsert(c, jsonb_build_object('id', v_sir, 'name_ar', 'تأمينات - صاحب العمل', 'kind', 'employer_contribution', 'calc', 'percent_of_basic', 'rate', 17));
  perform public.pay_component_upsert(c, jsonb_build_object('id', v_tax, 'name_ar', 'ضريبة', 'kind', 'deduction', 'calc', 'fixed', 'rate', 1500));
  perform tests.as_postgres();
  for i in 1..50 loop
    e := tests.pay_emp(r, 'موظف ' || i, case i % 3 when 0 then 'main' when 1 then 'b' else 'c3' end, 100000 + i * 1000);
    perform tests.as_user(tests.pay_k(r, 'hr'));
    perform public.employee_component_set(c, e, jsonb_build_object('component_id', v_hous, 'effective_from', '2020-01-01'));
    perform public.employee_component_set(c, e, jsonb_build_object('component_id', v_sie, 'effective_from', '2020-01-01'));
    perform public.employee_component_set(c, e, jsonb_build_object('component_id', v_sir, 'effective_from', '2020-01-01'));
    perform public.employee_component_set(c, e, jsonb_build_object('component_id', v_tax, 'effective_from', '2020-01-01'));
    perform tests.as_postgres();
  end loop;

  perform tests.as_user(tests.pay_k(r, 'hr'));
  t0 := clock_timestamp();
  v := public.payroll_run_create(c, (r ->> 'pm')::date, null);
  v_run := (v ->> 'id')::uuid;
  perform tests.as_user(tests.pay_k(r, 'acc'));
  v := public.payroll_run_approve(c, v_run);
  v_ms := extract(epoch from clock_timestamp() - t0) * 1000;
  perform tests.as_postgres();
  return next ok(v_ms < 5000, format('pay_01: 50 employees in 3 branches created and approved in %s ms (< 5000)', round(v_ms)));
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run), 50, 'pay_01: 50 lines');
  return next is((select count(distinct branch_id)::int from public.payroll_lines where run_id = v_run), 3, 'pay_01: in 3 branches');
  v_e := (v ->> 'entry_id')::uuid;
  return next is((select status from public.payroll_runs where id = v_run), 'approved', 'pay_01: approved');
  return next is((select count(distinct l.branch_id)::int from public.journal_lines l join public.accounts a on a.id = l.account_id
                   where l.entry_id = v_e and a.code = '5211'), 3, 'pay_01: 5211 distributed on the 3 branches');
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.id = l.account_id
                   where l.entry_id = v_e and a.code = '1155'), 0, 'pay_01: every branch nets to zero by itself (no 1155 line)');
  return next is((select string_agg(a.code || ':' || to_char(sum_dr, 'FM999999999990.00') || ':' || to_char(sum_cr, 'FM999999999990.00'), ' ' order by a.code collate "C")
                    from (select l.account_id, sum(l.debit) as sum_dr, sum(l.credit) as sum_cr from public.journal_lines l where l.entry_id = v_e group by 1) s
                    join public.accounts a on a.id = s.account_id),
                 (select '2121:0.00:' || to_char(sum(net), 'FM999999999990.00')
                         || ' 2125:0.00:' || to_char(round(sum(basic) * 0.25, 2), 'FM999999999990.00')
                         || ' 2133:0.00:' || to_char(sum(1500), 'FM999999999990.00')
                         || ' 5211:' || to_char(sum(basic), 'FM999999999990.00') || ':0.00'
                         || ' 5212:' || to_char(round(sum(basic) * 0.10, 2), 'FM999999999990.00') || ':0.00'
                         || ' 5213:' || to_char(round(sum(basic) * 0.17, 2), 'FM999999999990.00') || ':0.00'
                    from public.payroll_lines where run_id = v_run),
                 'pay_01: the entry by account: 5211 basic, 5212 allowances, 5213 employer share / 2121 net, 2125 both insurance shares, 2133 tax');
  return next is((select sum(basic + allowances - deductions) from public.payroll_lines where run_id = v_run),
                 (select sum(net) from public.payroll_lines where run_id = v_run), 'pay_01: net = basic + allowances - deductions');
  return query select * from tests.pay_ties(c, 'pay_01: ');
end $$;

-- ------------------------------------------------------------------ pay_02 proration (owner decision 25 November)
create or replace function tests.test_pay_02_proration()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay02@x.test');
  c uuid := tests.pay_k(r, 'company');
  m date := (r ->> 'm30')::date;
  e1 uuid; e2 uuid; e3 uuid; v jsonb; v_run uuid;
begin
  e1 := tests.pay_emp(r, 'معين يوم 16', 'main', 300000, m + 15);
  e2 := tests.pay_emp(r, 'منته يوم 10', 'main', 300000);
  e3 := tests.pay_emp(r, 'كامل الشهر', 'main', 300000);
  perform tests.pay_emp(r, 'معين بعد الشهر', 'main', 300000, (m + interval '1 month')::date);
  perform tests.as_user(tests.pay_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', e2, 'ended_on', m + 9));
  perform tests.as_postgres();
  perform tests.pay_emp(r, 'منته قبل الشهر', 'main', 300000, '2020-01-01');
  perform tests.as_user(tests.pay_k(r, 'hr'));
  perform public.employee_upsert(c, jsonb_build_object('id', (select id from public.employees where company_id = c and full_name = 'منته قبل الشهر'),
                                                       'ended_on', m - 1));
  v := public.payroll_run_create(c, m, null);
  v_run := (v ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run), 3,
                 'pay_02: everyone active on a day of the month, nobody else (hired after it, ended before it)');
  return next is((tests.pay_line(v_run, e1) ->> 'days_served')::int || ':' || (tests.pay_line(v_run, e1) ->> 'basic')::numeric, '15:150000.00',
                 'pay_02: hired on day 16 of a 30-day month at 300,000 => 15 days, 150,000');
  return next is((tests.pay_line(v_run, e2) ->> 'days_served')::int || ':' || (tests.pay_line(v_run, e2) ->> 'basic')::numeric, '10:100000.00',
                 'pay_02: ended on day 10 => 10 days, 100,000');
  return next is((tests.pay_line(v_run, e3) ->> 'basic')::numeric, 300000.00, 'pay_02: a whole month => the whole basic');
  return next is((select net from public.payroll_lines where run_id = v_run and employee_id = e1), 150000.00, 'pay_02: net 150,000');
  return next is(v ->> 'status', 'draft', 'pay_02: the run is a draft');
  return next is((v -> 'totals' ->> 'net')::numeric, 550000.00, 'pay_02: the result totals the lines');
  perform tests.as_user(tests.pay_k(r, 'hr'));
  return next is(tests.pay_err(format('select public.payroll_run_create(%L, %L, null)', c, (r ->> 'cm')::date + interval '1 month')) -> 'detail' -> 'errors' -> 0,
                 '{"field": "month", "code": "future"}'::jsonb, 'pay_02: a month after this one = month/future');
  perform tests.as_postgres();
  return query select * from tests.pay_ties(c, 'pay_02: ');
end $$;

-- ------------------------------------------------------------------ pay_03 an installment bigger than the net
create or replace function tests.test_pay_03_installment_over_net()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay03@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e uuid; a uuid; v jsonb; v_run uuid;
begin
  e := tests.pay_emp(r, 'صافي 60', 'main', 60000);
  a := tests.pay_adv(r, e, 100000, 1, pm);
  v := tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm));
  v_run := (v ->> 'id')::uuid;
  return next is((tests.pay_line(v_run, e) ->> 'advances')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'net')::numeric, '60000.00:0.00',
                 'pay_03: the draft deducts 60,000 of the 100,000 installment (capped by the net)');
  v := tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((select string_agg(seq || ':' || to_char(month, 'YYYY-MM') || ':' || amount || ':' || status, ' ' order by seq)
                    from public.advance_installments where advance_id = a),
                 '1:' || to_char(pm, 'YYYY-MM') || ':60000.00:deducted 2:' || to_char(pm + interval '1 month', 'YYYY-MM') || ':40000.00:scheduled',
                 'pay_03: 60,000 deducted, an extra installment of 40,000 after the last one');
  return next is((select payroll_line_id from public.advance_installments where advance_id = a and seq = 1), (tests.pay_line(v_run, e) ->> 'id')::uuid,
                 'pay_03: the deducted installment names its payroll line');
  return next is(tests.pay_1151(c, e), 40000.00, 'pay_03: the employee still owes 40,000 on 1151');
  return next is((select status from public.employee_advances where id = a), 'active', 'pay_03: the advance stays active');
  return next is((select l.credit from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (v ->> 'entry_id')::uuid and x.code = '1151'), 60000.00, 'pay_03: Cr 1151 60,000 with the employee');
  -- the advance's voucher cannot be cancelled once an installment is deducted (Task 7 K)
  return next is(tests.pay_ase(r, 'user', format('public.voucher_cancel(%L, %L, %L)', c, (select voucher_id from public.employee_advances where id = a), 'خطأ')) ->> 'code',
                 'IN_USE', 'pay_03: the advance voucher cannot be cancelled after a deduction');
  return query select * from tests.pay_ties(c, 'pay_03: ');
end $$;

-- ------------------------------------------------------------------ pay_04 an advance over three months
create or replace function tests.test_pay_04_advance_three_months()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay04@x.test');
  c uuid := tests.pay_k(r, 'company');
  m0 date := ((r ->> 'pm')::date - interval '2 months')::date;
  e uuid; a uuid; v jsonb; v_run uuid; k int;
begin
  e := tests.pay_emp(r, 'سلفة ثلاثة', 'main', 500000);
  a := tests.pay_adv(r, e, 300000, 3, m0);
  return next is(tests.pay_1151(c, e), 300000.00, 'pay_04: 1151 starts at 300,000');
  for k in 0..2 loop
    v := tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, (m0 + make_interval(months => k))::date));
    v_run := (v ->> 'id')::uuid;
    perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
    return next is((tests.pay_line(v_run, e) ->> 'advances')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'net')::numeric, '100000.00:400000.00',
                   format('pay_04: month %s deducts 100,000 (net 400,000)', k + 1));
    return next is(tests.pay_1151(c, e), 300000.00 - 100000 * (k + 1), format('pay_04: 1151 after month %s', k + 1));
  end loop;
  return next is((select status from public.employee_advances where id = a), 'settled', 'pay_04: the advance is settled');
  return next is((select count(*)::int from public.advance_installments where advance_id = a and status = 'deducted'), 3, 'pay_04: three installments deducted');
  return query select * from tests.pay_ties(c, 'pay_04: ');
end $$;

-- ------------------------------------------------------------------ pay_05 double approve
create or replace function tests.test_pay_05_double_approve()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay05@x.test');
  c uuid := tests.pay_k(r, 'company');
  v jsonb; v_run uuid;
begin
  perform tests.pay_emp(r, 'أ', 'main', 100000);
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'pm')) ->> 'id')::uuid;
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_approve(%L, %L)', c, v_run)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'pay_05: hr prepares but does not post (hr.payroll.post)');
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  v := tests.pay_ase(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is(v ->> 'code', 'DOCUMENT_NOT_DRAFT', 'pay_05: a second approve = DOCUMENT_NOT_DRAFT');
  return next is(v -> 'detail' ->> 'status', 'approved', '... with the status');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'payroll_run' and source_id = v_run), 1,
                 'pay_05: one entry');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_recalculate(%L, %L)', c, v_run)) ->> 'code', 'DOCUMENT_NOT_DRAFT',
                 'pay_05: an approved run is not recalculated');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_cancel(%L, %L, %L)', c, v_run, 'خطأ')) ->> 'code', 'DOCUMENT_NOT_DRAFT',
                 'pay_05: an approved run is not cancelled (it is corrected)');
  return query select * from tests.pay_ties(c, 'pay_05: ');
end $$;

-- ------------------------------------------------------------------ pay_06 duplicate runs
create or replace function tests.test_pay_06_duplicate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay06@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  v jsonb; v_all uuid; v_main uuid; v_b uuid;
begin
  perform tests.pay_emp(r, 'أ', 'main', 100000);
  perform tests.pay_emp(r, 'ب', 'b', 100000);
  v_all := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  v := tests.pay_ase(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm));
  return next is(v ->> 'code', 'DUPLICATE', 'pay_06: a second run of the month = DUPLICATE');
  return next is(v -> 'detail' ->> 'run_id', v_all::text, '... naming the run');
  v := tests.pay_ase(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'main'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'run_id'), 'DUPLICATE:' || v_all, 'pay_06: a branch run under an all-branches run = DUPLICATE');
  perform tests.pay_as(r, 'hr', format('public.payroll_run_cancel(%L, %L, %L)', c, v_all, 'مكرر'));
  return next is((select status || ':' || cancel_reason from public.payroll_runs where id = v_all), 'cancelled:مكرر', 'pay_06: the draft is cancelled with its reason');
  v_main := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'main')) ->> 'id')::uuid;
  return next is((select count(*)::int from public.payroll_lines where run_id = v_main), 1, 'pay_06: after the cancel, a run of MAIN (its one employee)');
  v_b := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'b')) ->> 'id')::uuid;
  return next ok(v_b is not null, 'pay_06: a run of B beside it');
  v := tests.pay_ase(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'main'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'run_id'), 'DUPLICATE:' || v_main, 'pay_06: a second run of MAIN = DUPLICATE');
  v := tests.pay_ase(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm));
  return next is(v ->> 'code', 'DUPLICATE', 'pay_06: an all-branches run over branch runs = DUPLICATE');
  return next is(tests.pay_ase(r, 'hrb', format('public.payroll_run_create(%L, %L, %L)', c, (r ->> 'm30')::date - interval '1 month', r ->> 'main')) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'pay_06: hr of B cannot run MAIN');
  return next is(tests.pay_ase(r, 'hrb', format('public.payroll_run_cancel(%L, %L, %L)', c, v_main, 'x')) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'pay_06: hr of B cannot cancel the run of MAIN');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_cancel(%L, %L, %L)', c, v_main, ' ')) -> 'detail' -> 'errors' -> 0 ->> 'field',
                 'reason', 'pay_06: a cancel needs a reason');
  return query select * from tests.pay_ties(c, 'pay_06: ');
end $$;

-- ------------------------------------------------------------------ pay_07 recalculate after attendance, the attendance lock (carry 2)
create or replace function tests.test_pay_07_recalculate_attendance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay07@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e uuid; e2 uuid; v jsonb; v_run uuid; v_adj uuid;
begin
  e := tests.pay_emp(r, 'حضور', 'main', 240000);   -- a day = 8,000, an hour = 1,000
  e2 := tests.pay_emp(r, 'آخر', 'main', 240000);
  update public.hr_settings set late_rule = '{"grace_minutes": 10, "unit": "minute"}' where company_id = c;
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  v := tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_run, e) ->> 'id')::uuid,
                                    jsonb_build_object('kind', 'bonus', 'amount', 5000, 'reason', 'حافز')));
  v_adj := (v ->> 'adjustment_id')::uuid;
  return next is((tests.pay_line(v_run, e) ->> 'net')::numeric, 245000.00, 'pay_07: 240,000 + a bonus of 5,000');
  -- attendance of the month in a DRAFT run is accepted (carry 2)
  perform tests.pay_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e, 'day', pm + 2, 'status', 'absent'),
    jsonb_build_object('employee_id', e, 'day', pm + 3, 'status', 'absent'),
    jsonb_build_object('employee_id', e, 'day', pm + 4, 'status', 'leave', 'leave_type_id', r ->> 'unpaid'),
    jsonb_build_object('employee_id', e, 'day', pm + 5, 'status', 'present', 'late_minutes', 70),
    jsonb_build_object('employee_id', e, 'day', pm + 6, 'status', 'present', 'late_minutes', 5),
    jsonb_build_object('employee_id', e, 'day', pm + 7, 'status', 'present', 'overtime_hours', 2))));
  return next is((tests.pay_line(v_run, e) ->> 'absence')::numeric, 0.00, 'pay_07: the draft does not move by itself');
  v := tests.pay_as(r, 'hr', format('public.payroll_run_recalculate(%L, %L)', c, v_run));
  return next is((tests.pay_line(v_run, e) ->> 'absence')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'late')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'overtime')::numeric,
                 '24000.00:1000.00:3000.00',
                 'pay_07: 2 absent days + 1 unpaid leave day = 24,000; 60 late minutes beyond the grace = 1,000; 2 overtime hours x 1.5 = 3,000');
  return next is((tests.pay_line(v_run, e) ->> 'adjustments')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'net')::numeric, '5000.00:223000.00',
                 'pay_07: the manual bonus is kept: 240,000 - 24,000 - 1,000 + 3,000 + 5,000 = 223,000');
  return next is((select count(*)::int from public.payroll_adjustments where id = v_adj), 1, 'pay_07: the adjustment row is the same');
  return next is((tests.pay_line(v_run, e2) ->> 'net')::numeric, 240000.00, 'pay_07: the other employee is untouched');
  -- the approved run locks the month's attendance; another month is free
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((select l.debit from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (select entry_id from public.payroll_runs where id = v_run) and x.code = '5211'),
                 463000.00, 'pay_07: 5211 = basic - absence - lateness + overtime + adjustments of both');
  v := tests.pay_ase(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e, 'day', pm + 10, 'status', 'absent'))));
  return next is(v -> 'detail' -> 'errors' -> 0, jsonb_build_object('row', 1, 'field', 'day', 'code', 'payroll_approved'),
                 'pay_07: a day of an approved run = day/payroll_approved (carry 2, static check)');
  return next is(tests.pay_ase(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e, 'day', pm - 3, 'status', 'absent')))), null,
                 'pay_07: a day of a month without a run is recorded');
  -- a cancelled run does not lock: B's employee in a cancelled run of the month before
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, (pm - interval '1 month')::date)) ->> 'id')::uuid;
  perform tests.pay_as(r, 'hr', format('public.payroll_run_cancel(%L, %L, %L)', c, v_run, 'إعادة'));
  return next is(tests.pay_ase(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e2, 'day', pm - 5, 'status', 'absent')))), null,
                 'pay_07: a day of a cancelled run is recorded');
  return query select * from tests.pay_ties(c, 'pay_07: ');
end $$;

-- ------------------------------------------------------------------ pay_08 an employee who moved between branches
create or replace function tests.test_pay_08_branch_transfer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay08@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e uuid; e_stay uuid; v jsonb; v_run uuid; v_e uuid;
begin
  e := tests.pay_emp(r, 'منقول', 'main', 100000);
  e_stay := tests.pay_emp(r, 'باق', 'main', 200000);
  -- moved to B now (after the last month): his last day of that month was in MAIN
  perform tests.pay_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e, 'branch_id', r ->> 'b')));
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'main')) ->> 'id')::uuid;
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run), 2, 'pay_08: moved after the month: in the MAIN run');
  return next is((tests.pay_line(v_run, e) ->> 'branch_id')::uuid, tests.pay_k(r, 'main'), 'pay_08: ... on MAIN');
  perform tests.pay_as(r, 'hr', format('public.payroll_run_cancel(%L, %L, %L)', c, v_run, 'إعادة'));
  -- the move happened in the middle of the month (the audit row of the change is dated there)
  update audit.log set occurred_at = ((pm + 14)::timestamp + time '10:00') at time zone 'Africa/Khartoum'
   where company_id = c and table_name = 'employees' and record_id = e and action = 'update';
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'main')) ->> 'id')::uuid;
  return next is((select string_agg(employee_id::text, ',') from public.payroll_lines where run_id = v_run), e_stay::text,
                 'pay_08: moved in the middle of the month: not in the MAIN run');
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, pm, r ->> 'b')) ->> 'id')::uuid;
  return next is((tests.pay_line(v_run, e) ->> 'branch_id')::uuid, tests.pay_k(r, 'b'), 'pay_08: ... but in the B run, on B');
  v_e := (tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run)) ->> 'entry_id')::uuid;
  return next is((select string_agg(distinct l.branch_id::text, ',') from public.journal_lines l where l.entry_id = v_e), r ->> 'b',
                 'pay_08: his entry is on B only');
  return query select * from tests.pay_ties(c, 'pay_08: ');
end $$;

-- ------------------------------------------------------------------ pay_09 a USD salary at the approval-day rate (q4)
create or replace function tests.test_pay_09_usd_salary()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay09@x.test');
  c uuid := tests.pay_k(r, 'company');
  e uuid; v jsonb; v_run uuid;
begin
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', 2500, now() - interval '1 day');
  e := tests.pay_emp(r, 'بالدولار', 'main', 100, '2020-01-01', 'USD');
  v := tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'pm'));
  v_run := (v ->> 'id')::uuid;
  return next is((tests.pay_line(v_run, e) ->> 'basic')::numeric || ':' || (v ->> 'exchange_rate')::numeric::int, '250000.00:2500',
                 'pay_09: the draft estimates at today''s rate (2,500)');
  return next is((tests.pay_line(v_run, e) ->> 'salary_currency')::text || ':' || (tests.pay_line(v_run, e) ->> 'salary_basic')::numeric, 'USD:100.00',
                 'pay_09: the line keeps the USD basic');
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', 2600, now());
  v := tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((tests.pay_line(v_run, e) ->> 'basic')::numeric || ':' || (select exchange_rate from public.payroll_runs where id = v_run), '260000.00:2600.00000000',
                 'pay_09: the approval fixes the approval-day rate (2,600)');
  return next is((select l.debit || ':' || l.currency from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (v ->> 'entry_id')::uuid and x.code = '5211'), '260000.0000:SDG', 'pay_09: 5211 260,000 SDG');
  return query select * from tests.pay_ties(c, 'pay_09: ');
end $$;

-- ------------------------------------------------------------------ pay_10 partial pay, then the rest, then a repeat
create or replace function tests.test_pay_10_pay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay10@x.test');
  c uuid := tests.pay_k(r, 'company');
  e1 uuid; e2 uuid; e3 uuid; v jsonb; v_run uuid; v_v1 uuid; v_v2 uuid;
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 100000);
  e2 := tests.pay_emp(r, 'ب', 'b', 200000);
  e3 := tests.pay_emp(r, 'ج', 'main', 50000);
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'pm')) ->> 'id')::uuid;
  v := tests.pay_ase(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  return next is(v -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_approved', 'pay_10: a draft is not paid');
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box')) ->> 'code',
                 'INSUFFICIENT_PERMISSION', 'pay_10: pay needs hr.payroll.post');
  -- partial: e1 alone
  v := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[e1]));
  v_v1 := (v ->> 'voucher_id')::uuid;
  return next is((v ->> 'amount')::numeric || ':' || (v ->> 'status'), '100000.00:approved', 'pay_10: e1 paid 100,000, the run is still approved');
  return next is((select type || ':' || amount || ':' || coalesce(party_type, '-') || ':' || status from public.vouchers where id = v_v1),
                 'payment:100000.0000:-:posted', 'pay_10: one payment voucher, no employee party');
  return next is((select count(*)::int from public.journal_lines where entry_id = (select journal_entry_id from public.vouchers where id = v_v1)
                     and party_id is not null), 0, 'pay_10: the pay entry names no employee');
  v := tests.pay_ase(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[e1]));
  return next is(v -> 'detail' -> 'errors' -> 0, jsonb_build_object('field', 'employee_id', 'code', 'already_paid', 'employee_id', e1),
                 'pay_10: e1 again = employee_id/already_paid');
  return next is(tests.pay_ase(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[gen_random_uuid()]))
                   -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_found', 'pay_10: an employee not in the run = not_found');
  -- the rest from the MAIN box: e2 is in B => 1155 lines by the engine
  v := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  v_v2 := (v ->> 'voucher_id')::uuid;
  return next is((v ->> 'amount')::numeric || ':' || (v ->> 'status'), '250000.00:paid', 'pay_10: the rest (250,000) paid, the run is paid');
  return next is((select string_agg(x.code || ':' || l.debit || ':' || l.credit, ' ' order by x.code collate "C", l.debit)
                    from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (select journal_entry_id from public.vouchers where id = v_v2)),
                 '1111:0.0000:250000.0000 1155:0.0000:200000.0000 1155:200000.0000:0.0000 2121:50000.0000:0.0000 2121:200000.0000:0.0000',
                 'pay_10: Dr 2121 per branch / Cr the box, 1155 between the branches');
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run and paid_amount = net), 3, 'pay_10: every line is paid');
  v := tests.pay_ase(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  return next is(v -> 'detail' -> 'errors' -> 0 ->> 'code', 'already_paid', 'pay_10: a paid run again = already_paid');
  return query select * from tests.pay_ties(c, 'pay_10 paid: ');
  -- cancelling a pay voucher gives its amount back to the run
  perform tests.pay_as(r, 'user', format('public.voucher_cancel(%L, %L, %L)', c, v_v1, 'صرف خاطئ'));
  return next is((select status from public.payroll_runs where id = v_run) || ':' || (tests.pay_line(v_run, e1) ->> 'paid_amount')::numeric, 'approved:0.00',
                 'pay_10: the cancelled voucher: the run is approved again, e1 is unpaid');
  return query select * from tests.pay_ties(c, 'pay_10 cancelled: ');
  v := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[e1]));
  return next is(v ->> 'status', 'paid', 'pay_10: e1 paid again, the run is paid');
  return query select * from tests.pay_ties(c, 'pay_10 repaid: ');
end $$;

-- ------------------------------------------------------------------ pay_11 end of service as a manual adjustment
create or replace function tests.test_pay_11_end_of_service()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay11@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e uuid; v jsonb; v_run uuid; v_line uuid; v_adj uuid;
begin
  e := tests.pay_emp(r, 'نهاية خدمة', 'main', 300000);
  perform tests.pay_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e, 'ended_on',
    (pm + interval '1 month' - interval '1 day')::date)));
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  v_line := (tests.pay_line(v_run, e) ->> 'id')::uuid;
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
                   jsonb_build_object('kind', 'end_of_service', 'amount', 500000))) -> 'detail' -> 'errors' -> 0 ->> 'field', 'reason',
                 'pay_11: an adjustment needs a reason');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
                   jsonb_build_object('kind', 'gift', 'amount', 5, 'reason', 'x'))) -> 'detail' -> 'errors' -> 0 ->> 'field', 'kind',
                 'pay_11: an unknown kind is refused');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
                   jsonb_build_object('kind', 'bonus', 'amount', -5, 'reason', 'x'))) -> 'detail' -> 'errors' -> 0,
                 '{"field": "amount", "code": "invalid"}'::jsonb, 'pay_11: a regular run takes positive amounts only');
  return next is(tests.pay_ase(r, 'mgr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
                   jsonb_build_object('kind', 'bonus', 'amount', 5, 'reason', 'x'))) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'pay_11: the branch manager does not adjust');
  v := tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
         jsonb_build_object('kind', 'end_of_service', 'amount', 500000, 'reason', 'مكافأة نهاية الخدمة')));
  v_adj := (v ->> 'adjustment_id')::uuid;
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
         jsonb_build_object('kind', 'penalty', 'amount', 20000, 'reason', 'جزاء')));
  return next is((tests.pay_line(v_run, e) ->> 'adjustments')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'net')::numeric, '480000.00:780000.00',
                 'pay_11: + 500,000 end of service - 20,000 penalty');
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
         jsonb_build_object('id', v_adj, 'kind', 'end_of_service', 'amount', 450000, 'reason', 'مكافأة نهاية الخدمة بعد المراجعة')));
  return next is((tests.pay_line(v_run, e) ->> 'net')::numeric, 730000.00, 'pay_11: an adjustment is edited by its id');
  v := tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((select l.debit from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (v ->> 'entry_id')::uuid and x.code = '5211'), 730000.00, 'pay_11: 5211 carries the basic and the adjustments');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, v_line,
                   jsonb_build_object('kind', 'bonus', 'amount', 5, 'reason', 'x'))) ->> 'code', 'DOCUMENT_NOT_DRAFT',
                 'pay_11: an approved run is not adjusted');
  return query select * from tests.pay_ties(c, 'pay_11: ');
end $$;

-- ------------------------------------------------------------------ pay_12 an employee ending in the month with an advance
create or replace function tests.test_pay_12_ended_with_advance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay12@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e uuid; a uuid; v_run uuid;
begin
  e := tests.pay_emp(r, 'منته بسلفة', 'main', 120000);
  a := tests.pay_adv(r, e, 300000, 3, pm);
  perform tests.pay_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e, 'ended_on',
    (pm + interval '1 month' - interval '1 day')::date)));
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  return next is((tests.pay_line(v_run, e) ->> 'advances')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'net')::numeric, '120000.00:0.00',
                 'pay_12: all three installments fall due in his last month, capped by his net (120,000)');
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((select sum(amount) from public.advance_installments where advance_id = a and status = 'deducted'), 120000.00,
                 'pay_12: 120,000 deducted');
  return next is(tests.pay_1151(c, e), 180000.00, 'pay_12: 180,000 stays owed on 1151 by the ended employee');
  return next is((select sum(amount) from public.advance_installments where advance_id = a and status = 'scheduled'), 180000.00,
                 'pay_12: ... as scheduled installments');
  return query select * from tests.pay_ties(c, 'pay_12: ');
end $$;

-- ------------------------------------------------------------------ pay_13 a correction run (controller ruling, carry 1)
create or replace function tests.test_pay_13_correction()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay13@x.test');
  c uuid := tests.pay_k(r, 'company');
  e1 uuid; e2 uuid; e3 uuid; v jsonb; v_run uuid; v_cor uuid;
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 100000);
  e2 := tests.pay_emp(r, 'ب', 'b', 200000);
  e3 := tests.pay_emp(r, 'ج', 'b', 3000);
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'pm')) ->> 'id')::uuid;
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_correct(%L, %L, %L)', c, v_run, 'تصحيح')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'not_approved', 'pay_13: a draft is not corrected (it is recalculated)');
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  v := tests.pay_as(r, 'hr', format('public.payroll_run_correct(%L, %L, %L)', c, v_run, 'تصحيح خطأ في المسير'));
  v_cor := (v ->> 'id')::uuid;
  return next is((select kind || ':' || status || ':' || corrects_run_id || ':' || month from public.payroll_runs where id = v_cor),
                 'correction:draft:' || v_run || ':' || (r ->> 'pm'), 'pay_13: a draft correction run of the same month');
  return next is((select count(*)::int || ':' || sum(net) from public.payroll_lines where run_id = v_cor), '3:0.00', 'pay_13: one zero line per employee');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_correct(%L, %L, %L)', c, v_run, 'مرة أخرى')) ->> 'code', 'DUPLICATE',
                 'pay_13: one open correction at a time');
  return next is(tests.pay_ase(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'pm')) ->> 'code', 'DUPLICATE',
                 'pay_13: the month still has its regular run');
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_cor, e1) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'bonus', 'amount', 10000, 'reason', 'حافز منسي')));
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_cor, e2) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'other', 'amount', -5000, 'reason', 'زيادة في الصرف')));
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_cor, e3) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'other', 'amount', -5000, 'reason', 'زيادة في الصرف')));
  v := tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_cor));
  return next is((select string_agg(x.code || ':' || b.code || ':' || l.debit || ':' || l.credit, ' ' order by x.code collate "C", b.code collate "C")
                    from public.journal_lines l join public.accounts x on x.id = l.account_id join public.branches b on b.id = l.branch_id
                   where l.entry_id = (v ->> 'entry_id')::uuid),
                 '2121:B:10000.0000:0.0000 2121:MAIN:0.0000:10000.0000 5211:B:0.0000:10000.0000 5211:MAIN:10000.0000:0.0000',
                 'pay_13: the correction posts the deltas only, by branch');
  return next is(tests.pay_ase(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', (r ->> 'pm')::date + 1, 'status', 'absent')))) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'payroll_approved', 'pay_13: the month stays locked');
  v := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_cor, r ->> 'box'));
  return next is((v ->> 'amount')::numeric || ':' || (v ->> 'status'), '10000.00:paid', 'pay_13: only the positive delta is paid; the run is paid');
  return query select * from tests.pay_ties(c, 'pay_13 correction: ');
  -- fix round 1 (I3): the regular run's pay absorbs the approved negative deltas
  v := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[e3]));
  return next is((v ->> 'amount')::numeric || ':' || (v ->> 'offset')::numeric || ':' || coalesce(v ->> 'voucher_id', '-'), '0.00:3000.00:-',
                 'pay_13: e3 (net 3,000, delta -5,000): nothing in cash, no voucher, 3,000 absorbed');
  return next is((tests.pay_line(v_run, e3) ->> 'paid_amount') || ':' || (tests.pay_line(v_cor, e3) ->> 'paid_amount'), '3000.00:-5000.00',
                 'pay_13: e3''s regular line settled: 3,000 of his delta absorbed, the 2,000 beyond it became an advance at the correction''s approve (I3b)');
  return next is((select amount || ':' || coalesce(voucher_id::text, '-') from public.employee_advances where employee_id = e3), '2000.00:-',
                 'pay_13: e3''s advance of 2,000 has no voucher');
  v := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  return next is((v ->> 'amount')::numeric || ':' || (v ->> 'offset')::numeric || ':' || (v ->> 'status'), '295000.00:5000.00:paid',
                 'pay_13: e1 100,000 + e2 200,000 - his delta 5,000 = 295,000 in cash; the run is paid');
  return next is((select amount from public.vouchers where id = (v ->> 'voucher_id')::uuid), 295000.0000, 'pay_13: the voucher pays 295,000');
  return next is(tests.pay_line(v_cor, e2) ->> 'paid_amount', '-5000.00', 'pay_13: e2''s delta is absorbed');
  return next is(tests.pay_ase(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'already_paid', 'pay_13: a second pay = already_paid');
  return next is((tests.pay_line(v_cor, e2) ->> 'paid_amount') || ':' || (tests.pay_line(v_cor, e3) ->> 'paid_amount'), '-5000.00:-5000.00',
                 'pay_13: never absorbed twice');
  return query select * from tests.pay_ties(c, 'pay_13 netted: ');
end $$;

-- ------------------------------------------------------------------ pay_14 postpone rule (carry 3) and isolation
create or replace function tests.test_pay_14_postpone_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay14@x.test');
  o jsonb := tests.pay_new('pay14o@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e1 uuid; e2 uuid; a uuid; v jsonb; v_run uuid; v_i uuid;
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 100000);
  e2 := tests.pay_emp(r, 'ب', 'b', 200000);
  a := tests.pay_adv(r, e1, 300000, 3, (pm - interval '1 month')::date);
  -- a draft run: the installment of its month may still be postponed
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  v_i := (select id from public.advance_installments where advance_id = a and seq = 2);
  return next is(tests.pay_ase(r, 'hr', format('public.advance_installment_postpone(%L, %L, %L)', c, v_i, 'ظرف')), null,
                 'pay_14: an installment of a month in a DRAFT run may be postponed');
  -- the first installment (the month before, no run): swept into this month's run
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((tests.pay_line(v_run, e1) ->> 'advances')::numeric, 100000.00, 'pay_14: an earlier installment never deducted falls due in the next run');
  -- fix round 1: an installment of an approved month that the run did not deduct (its net was 0) may still be postponed
  v_i := (select id from public.advance_installments where advance_id = a and status = 'scheduled' order by seq limit 1);
  update public.advance_installments set month = pm where id = v_i;
  return next is(tests.pay_ase(r, 'hr', format('public.advance_installment_postpone(%L, %L, %L)', c, v_i, 'ظرف')), null,
                 'pay_14: an installment of an approved month never deducted (net 0) may be postponed');
  return next is((select status from public.advance_installments where id = v_i), 'postponed', '... it is postponed');
  v_i := (select id from public.advance_installments where advance_id = a and status = 'deducted' limit 1);
  return next is(tests.pay_ase(r, 'hr', format('public.advance_installment_postpone(%L, %L, %L)', c, v_i, 'ظرف')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'not_scheduled', 'pay_14: a deducted installment cannot be postponed');
  -- isolation: another company sees nothing and cannot act; hr of B reads B's line only
  return next is(tests.pay_ase(o, 'hr', format('public.payroll_run_recalculate(%L, %L)', c, v_run)) ->> 'code', 'NOT_A_MEMBER',
                 'pay_14: another company''s hr cannot call');
  perform tests.as_user(tests.pay_k(o, 'hr'));
  return next is((select count(*)::int from public.payroll_runs) + (select count(*)::int from public.payroll_lines)
                 + (select count(*)::int from public.payroll_adjustments) + (select count(*)::int from public.payroll_payments)
                 + (select count(*)::int from public.payroll_payment_lines), 0, 'pay_14: another company reads no payroll row');
  -- fix round 1: a pay from the MAIN box of B's line (e1's net is 0): the pay record is MAIN's, its line is B's
  perform tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  perform tests.as_user(tests.pay_k(r, 'hrb'));
  return next is((select string_agg(employee_id::text, ',') from public.payroll_lines), e2::text, 'pay_14: hr of B reads B''s line only');
  return next is((select count(*)::int from public.payroll_runs where id = v_run), 1, 'pay_14: ... and the all-branches run');
  return next is((select count(*)::int from public.payroll_payments) || ':' || (select count(*)::int from public.payroll_payment_lines), '0:1',
                 'pay_14: hr of B reads B''s pay line, not the pay record of the MAIN box');
  perform tests.as_user(tests.pay_k(r, 'hr'));
  return next is((select count(*)::int from public.payroll_payments) || ':' || (select count(*)::int from public.payroll_payment_lines), '1:1',
                 'pay_14: hr of all branches reads both');
  perform tests.as_postgres();
  return query select * from tests.pay_ties(c, 'pay_14: ');
end $$;

-- ------------------------------------------------------------------ pay_15 (fix round 1) late_rule unit 'hour'
create or replace function tests.test_pay_15_late_hour()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay15@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e uuid; v_run uuid;
begin
  e := tests.pay_emp(r, 'متأخر', 'main', 240000);   -- an hour = 1,000
  update public.hr_settings set late_rule = '{"grace_minutes": 10, "unit": "hour"}' where company_id = c;
  perform tests.pay_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e, 'day', pm + 1, 'status', 'present', 'late_minutes', 70),
    jsonb_build_object('employee_id', e, 'day', pm + 2, 'status', 'present', 'late_minutes', 75),
    jsonb_build_object('employee_id', e, 'day', pm + 3, 'status', 'present', 'late_minutes', 10))));
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  return next is((tests.pay_line(v_run, e) ->> 'late')::numeric || ':' || (tests.pay_line(v_run, e) ->> 'net')::numeric, '3000.00:237000.00',
                 'pay_15: unit hour: 60 min = 1 hour, 65 min = 2 started hours, within the grace = 0 => 3 hours x 1,000');
  return query select * from tests.pay_ties(c, 'pay_15: ');
end $$;

-- ------------------------------------------------------------------ pay_16 (fix round 1, I2) approve refuses a changed line set
create or replace function tests.test_pay_16_approve_changed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay16@x.test');
  c uuid := tests.pay_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  e1 uuid; e2 uuid; e3 uuid; v jsonb; v_run uuid;
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 100000);
  e2 := tests.pay_emp(r, 'ب', 'main', 100000);
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm)) ->> 'id')::uuid;
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_run, e2) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'bonus', 'amount', 5000, 'reason', 'حافز')));
  -- after the draft: a new hire in the month, and e2's service ends before the month (his line and its bonus would go)
  e3 := tests.pay_emp(r, 'جديد', 'main', 90000, pm + 9);
  perform tests.pay_as(r, 'hr', format('public.employee_upsert(%L, %L)', c, jsonb_build_object('id', e2, 'ended_on', pm - 1)));
  v := tests.pay_ase(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is(v -> 'detail' -> 'errors' -> 0, jsonb_build_object('field', 'run_id', 'code', 'changed', 'added', jsonb_build_array(e3),
                                                                       'removed', jsonb_build_array(e2), 'adjustments_dropped', 1),
                 'pay_16: the approve refuses run_id/changed, naming the employee added, the one removed and the adjustment dropped');
  return next is((select status from public.payroll_runs where id = v_run) || ':' || (select count(*)::int from public.payroll_lines where run_id = v_run)
                 || ':' || (select count(*)::int from public.payroll_adjustments), 'draft:2:1', 'pay_16: nothing changed (the draft is as prepared)');
  perform tests.pay_as(r, 'hr', format('public.payroll_run_recalculate(%L, %L)', c, v_run));
  v := tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((v ->> 'status') || ':' || (select count(*)::int from public.payroll_lines where run_id = v_run), 'approved:2',
                 'pay_16: after a recalculation the approve goes through (e1 and the new hire)');
  -- amounts moving in place do not block: attendance after the draft
  e1 := tests.pay_emp(r, 'د', 'b', 300000);
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, (pm - interval '1 month')::date)) ->> 'id')::uuid;
  perform tests.pay_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', e1, 'day', (pm - interval '1 month')::date + 3, 'status', 'absent'))));
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  return next is((tests.pay_line(v_run, e1) ->> 'absence')::numeric, 10000.00, 'pay_16: an amount recomputed in place (attendance) does not block');
  return query select * from tests.pay_ties(c, 'pay_16: ');
end $$;

-- ------------------------------------------------------------------ pay_17 (fix round 1, I3b) an overpayment after the full pay becomes an advance
create or replace function tests.test_pay_17_overpayment_advance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pay17@x.test');
  c uuid := tests.pay_k(r, 'company');
  m0 date := ((r ->> 'pm')::date - interval '1 month')::date;
  e1 uuid; e2 uuid; e3 uuid; v jsonb; v_run uuid; v_cor uuid; v_next uuid; a1 uuid; a2 uuid; a3 uuid;
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 100000);
  e2 := tests.pay_emp(r, 'ب', 'b', 200000);
  e3 := tests.pay_emp(r, 'ج', 'main', 3000);   -- fix round 2 (N3): his next net (3,000) covers only part of his 5,000 advance
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, m0)) ->> 'id')::uuid;
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  perform tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  -- both were overpaid by 5,000; the regular run is already paid in full
  v_cor := (tests.pay_as(r, 'hr', format('public.payroll_run_correct(%L, %L, %L)', c, v_run, 'زيادة في الصرف')) ->> 'id')::uuid;
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_cor, e1) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'other', 'amount', -5000, 'reason', 'زيادة في الصرف')));
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_cor, e2) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'other', 'amount', -5000, 'reason', 'زيادة في الصرف')));
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_cor, e3) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'other', 'amount', -5000, 'reason', 'زيادة في الصرف')));
  v := tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_cor));
  return next is(jsonb_array_length(v -> 'advances'), 3, 'pay_17: the approve of the correction converts the three deltas into advances');
  select id into a3 from public.employee_advances where company_id = c and employee_id = e3;
  select id into a1 from public.employee_advances where company_id = c and employee_id = e1;
  select id into a2 from public.employee_advances where company_id = c and employee_id = e2;
  return next is((select amount || ':' || coalesce(voucher_id::text, '-') || ':' || status || ':' || to_char(start_month, 'YYYY-MM')
                    from public.employee_advances where id = a1),
                 '5000.00:-:active:' || to_char(m0 + interval '1 month', 'YYYY-MM'), 'pay_17: an advance of 5,000, no voucher, due the next month');
  return next is((select string_agg(x.code || ':' || l.debit || ':' || l.credit || ':' || coalesce(l.party_id::text, '-'), ' ' order by x.code collate "C")
                    from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (select entry_id from public.employee_advances where id = a1)),
                 '1151:5000.0000:0.0000:' || e1 || ' 2121:0.0000:5000.0000:-', 'pay_17: its entry Dr 1151 (the employee) / Cr 2121, no box');
  return next is(tests.pay_1151(c, e1), 5000.00, 'pay_17: e1 owes 5,000 on 1151');
  return next is(tests.pay_line(v_cor, e1) ->> 'paid_amount', '-5000.00', 'pay_17: the delta counts as absorbed (not netted again)');
  return query select * from tests.pay_ties(c, 'pay_17 converted: ');
  -- the next run deducts e1's advance
  v_next := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, %L)', c, r ->> 'pm', r ->> 'main')) ->> 'id')::uuid;
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_next));
  return next is((tests.pay_line(v_next, e1) ->> 'advances') || ':' || (tests.pay_line(v_next, e1) ->> 'net'), '5000.00:95000.00',
                 'pay_17: the next run deducts the 5,000');
  return next is((select status from public.employee_advances where id = a1) || ':' || tests.pay_1151(c, e1), 'settled:0.0000',
                 'pay_17: the advance is settled, 1151 back to 0');
  -- fix round 2 (N3): e3's advance is partly deducted (3,000 of 5,000): advance_cancel is refused; hr of another branch is refused first
  return next is((tests.pay_line(v_next, e3) ->> 'advances') || ':' || (select status from public.employee_advances where id = a3) || ':' || tests.pay_1151(c, e3),
                 '3000.00:active:2000.0000', 'pay_17: e3''s advance partly deducted (3,000), 2,000 still owed');
  return next is(tests.pay_ase(r, 'hrb', format('public.advance_cancel(%L, %L, %L)', c, a3, 'x')) ->> 'code', 'BRANCH_OUT_OF_SCOPE',
                 'pay_17: hr of another branch cannot cancel an advance of MAIN');
  v := tests.pay_ase(r, 'hr', format('public.advance_cancel(%L, %L, %L)', c, a3, 'تسوية يدوية'));
  return next is((v ->> 'code') || ':' || (v -> 'detail' ->> 'reason'), 'IN_USE:has_deductions',
                 'pay_17: a partly deducted converted advance cannot be cancelled (IN_USE has_deductions)');
  return next is(tests.pay_ase(r, 'hr', format('public.advance_cancel(%L, %L, %L)', c, a1, 'x')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'not_active', 'pay_17: a settled advance is not cancelled');
  -- e2's advance is cancelled: its 1151 balance is reversed and the delta is open on 2121 again
  return next is(tests.pay_ase(r, 'hr', format('public.advance_cancel(%L, %L, %L)', c, a2, ' ')) -> 'detail' -> 'errors' -> 0 ->> 'field',
                 'reason', 'pay_17: a cancel needs a reason');
  return next is(tests.pay_ase(r, 'mgr', format('public.advance_cancel(%L, %L, %L)', c, a2, 'x')) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'pay_17: the branch manager does not cancel');
  v := tests.pay_as(r, 'hr', format('public.advance_cancel(%L, %L, %L)', c, a2, 'تسوية يدوية'));
  return next is((select status from public.employee_advances where id = a2) || ':' || tests.pay_1151(c, e2) || ':' || (tests.pay_line(v_cor, e2) ->> 'paid_amount'),
                 'cancelled:0.0000:0.00', 'pay_17: cancelled: 1151 reversed, the correction line open again');
  return next is((select status from public.journal_entries where id = (select entry_id from public.employee_advances where id = a2)), 'reversed',
                 'pay_17: its entry is reversed');
  return query select * from tests.pay_ties(c, 'pay_17 cancelled: ');
  -- an advance paid by a voucher is cancelled by voucher_cancel, not here
  a1 := tests.pay_adv(r, e1, 1000, 1, (r ->> 'cm')::date);
  return next is(tests.pay_ase(r, 'hr', format('public.advance_cancel(%L, %L, %L)', c, a1, 'x')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'has_voucher', 'pay_17: an advance with a voucher = advance_id/has_voucher (voucher_cancel)');
end $$;

-- ------------------------------------------------------------------ pay_privacy: roles x paths (Review Focus 4, PRD 06 §7)
-- MAIN holds e1 (basic 300,000) and e3 (basic 200,000), B holds e2 (250,000); a run of THIS month approved and paid (so the dashboard's
-- month shows it). p_role: a member key; p_sees: whether the role reads pay (hr.payroll.view).
create or replace function tests.pay_privacy(p_tag text, p_role text, p_sees boolean, p_override boolean default false)
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pay_new('pp' || p_tag || '@x.test');
  c uuid := tests.pay_k(r, 'company');
  e1 uuid; e2 uuid; e3 uuid; a uuid; v_run uuid; v jsonb; v_txt text; v_5211 uuid; v_err jsonb; l text := 'pay_privacy_' || p_tag || ' ' || p_role || ': ';
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 300000);
  e2 := tests.pay_emp(r, 'ب', 'b', 250000);
  e3 := tests.pay_emp(r, 'ج', 'main', 200000);
  a := tests.pay_adv(r, e1, 30000, 1, (r ->> 'cm')::date);
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'cm')) ->> 'id')::uuid;
  perform tests.pay_as(r, 'hr', format('public.payroll_line_adjust(%L, %L, %L)', c, (tests.pay_line(v_run, e3) ->> 'id')::uuid,
                                       jsonb_build_object('kind', 'bonus', 'amount', 7000, 'reason', 'حافز')));
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  perform tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box'));
  if p_override then
    insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'external_accountant', 'hr.payroll.view', false);
  end if;
  select id into v_5211 from public.accounts where company_id = c and code = '5211';

  perform tests.as_user(tests.pay_k(r, p_role));
  -- 1. the tables
  return next is((select count(*)::int from public.payroll_lines) > 0, p_sees, l || 'payroll_lines');
  return next is((select count(*)::int from public.payroll_adjustments) > 0, p_sees, l || 'payroll_adjustments');
  return next is((select count(*)::int from public.payroll_payment_lines) > 0, p_sees, l || 'payroll_payment_lines');
  return next is((select count(*)::int from public.employee_salary) > 0, p_sees, l || 'employee_salary');
  -- 2. the entry lines: no employee party except 1151 (installments), whoever reads them
  return next is((select count(*)::int from public.journal_lines jl join public.accounts x on x.id = jl.account_id
                   where jl.party_type = 'employee' and x.code <> '1151'), 0, l || 'no entry line names an employee except 1151');
  return next is((select count(*)::int from public.journal_lines jl
                   where jl.entry_id = (select entry_id from public.payroll_runs where id = v_run)
                     and (jl.debit in (300000, 200000, 207000, 270000) or jl.credit in (300000, 200000, 207000, 270000))), 0,
                 l || 'no line of the payroll entry carries one employee''s pay (MAIN has two employees; B''s one line is its branch total)');
  -- 3. report_general_ledger 5211: the branch totals at most
  v_err := tests.pay_err(format('select public.report_general_ledger(%L, %L)', c, jsonb_build_object('account_id', v_5211,
             'from', r ->> 'cm', 'to', ((r ->> 'cm')::date + interval '1 month' - interval '1 day')::date)));
  if v_err is null then
    v := public.report_general_ledger(c, jsonb_build_object('account_id', v_5211, 'from', r ->> 'cm',
                                                            'to', ((r ->> 'cm')::date + interval '1 month' - interval '1 day')::date));
    return next ok(jsonb_array_length(v -> 'rows') > 0
                   and not exists (select 1 from jsonb_array_elements(v -> 'rows') x
                                    where (x ->> 'debit')::numeric not in (507000, 250000) or x ->> 'party_id' is not null),
                   l || 'report_general_ledger 5211 shows branch totals only (507,000 MAIN, 250,000 B), no party');
  else
    return next is(v_err ->> 'code', 'INSUFFICIENT_PERMISSION', l || 'report_general_ledger is refused');
  end if;
  -- 4. the dashboard: no individual figure
  v_err := tests.pay_err(format('select public.report_owner_dashboard(%L, %L)', c, '{}'));
  if v_err is null then
    v_txt := public.report_owner_dashboard(c, '{}'::jsonb)::text;
    return next ok(v_txt !~ '(^|[^0-9.])(300000|200000|207000|270000)(\.0+)?([^0-9.]|$)', l || 'the dashboard carries no individual pay');
  else
    return next ok(v_err ->> 'code' is not null, l || 'the dashboard is refused');
  end if;
  -- 5. audit_log_list: the payroll rows only with hr.payroll.view
  v_err := tests.pay_err(format('select public.audit_log_list(%L, %L)', c, '{"limit": 200}'));
  if v_err is null then
    v := public.audit_log_list(c, '{"limit": 200}'::jsonb);
    return next is((select count(*)::int from jsonb_array_elements(v -> 'items') x
                     where x ->> 'table_name' in ('payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines',
                                                  'employee_salary', 'pay_components')) > 0, p_sees, l || 'audit_log_list payroll rows');
    v := public.audit_log_list(c, '{"table_name": "payroll_lines"}'::jsonb);
    return next is(jsonb_array_length(v -> 'items') > 0, p_sees, l || 'audit_log_list payroll_lines, asked by table');
  else
    return next is(v_err ->> 'code', 'INSUFFICIENT_PERMISSION', l || 'audit_log_list is refused');
  end if;
  -- 6. the payroll RPCs
  v_err := tests.pay_err(format('select public.payroll_run_recalculate(%L, %L)', c, v_run));
  return next ok(v_err ->> 'code' in ('INSUFFICIENT_PERMISSION', 'DOCUMENT_NOT_DRAFT'), l || 'payroll_run_recalculate answers no figures');
  if not p_sees then
    return next is(tests.pay_err(format('select public.payroll_run_create(%L, %L, null)', c, r ->> 'pm')) ->> 'code', 'INSUFFICIENT_PERMISSION',
                   l || 'payroll_run_create is refused');
    return next is(tests.pay_err(format('select public.payroll_run_correct(%L, %L, %L)', c, v_run, 'x')) ->> 'code', 'INSUFFICIENT_PERMISSION',
                   l || 'payroll_run_correct is refused');
  end if;
  perform tests.as_postgres();
  return query select * from tests.pay_ties(c, l);
end $$;

create or replace function tests.test_pay_privacy_01_branch_manager()
returns setof text language plpgsql as $$ begin return query select * from tests.pay_privacy('01', 'mgr', false); end $$;
create or replace function tests.test_pay_privacy_02_cashier()
returns setof text language plpgsql as $$ begin return query select * from tests.pay_privacy('02', 'cs', false); end $$;
create or replace function tests.test_pay_privacy_03_storekeeper()
returns setof text language plpgsql as $$ begin return query select * from tests.pay_privacy('03', 'sk', false); end $$;
create or replace function tests.test_pay_privacy_04_hr()
returns setof text language plpgsql as $$ begin return query select * from tests.pay_privacy('04', 'hr', true); end $$;
create or replace function tests.test_pay_privacy_05_accountant()
returns setof text language plpgsql as $$ begin return query select * from tests.pay_privacy('05', 'acc', true); end $$;
create or replace function tests.test_pay_privacy_06_external_accountant_withdrawn()
returns setof text language plpgsql as $$ begin return query select * from tests.pay_privacy('06', 'ext', false, true); end $$;
