-- T007b Task 16: the payroll cycle end to end, against written figures (it replaces the owner's manual trial, tasks/T007-manual-trial.md
-- parts 3, 4, 5.1 and 6.3/6.5). Tests only: every figure below is what the RPCs produce, and each one carries the line that derives it from the
-- inputs and names the function that computes it. Where the owner's trial expected something else, the comment says so (marked «owner:»).
--
-- The fixed inputs (the brief). The company of tests.pay_new (hr_payroll.test.sql): branches MAIN (= B1) and B (= B2), the SDG box of MAIN,
-- members hr (all branches), hrb (hr of B), mgr (branch manager of MAIN), acc (accountant). Month M = the previous month (pm): always a whole
-- past month, so its two absent days are recorded on any day of the run.
--   E1 in MAIN on 300,000; E2 in B on 450,000 (both hired long before M, so M is a whole month of service).
--   An advance to E1 of 90,000 in 3 installments, from the box. advance_create only takes a start month from the current month on, so the
--   fixture moves its installments to start in M (tests.pay_adv, as hr_payroll does), which is what a merchant gets when he runs this month.
--   E2 absent on M + 2 and M + 3.
--   The run of M for all branches (payroll_run_create, by hr), approved (payroll_run_approve, by the accountant), E1 and E2 paid from the MAIN
--   box in two vouchers (payroll_run_pay), then E2's voucher cancelled (voucher_cancel, by the owner).
--   fcy_07 runs the owner's own inputs (E1 300,000 with an advance of 60,000 in 3 and two absent days; E2 200,000 in B) to set his figures
--   next to the code's.
--
--   fcy_01 E1's net after the first installment
--   fcy_02 E2's absence by the code's rule (hr_settings.absence_divisor)
--   fcy_03 the run's entry: one line per (branch, account), an employee only on 1151
--   fcy_04 pay both, cancel E2's voucher: the run is approved again, 2121 carries E2's net
--   fcy_05 report_payroll_summary = the figures above
--   fcy_06 who sees which line: the branch manager of B1 sees no line of E2 (no payroll line at all); the hr of B sees E2's line only
--   fcy_07 the owner's manual trial (parts 3, 4, 6.3, 6.5) with his inputs
-- Uses tests.pay_new / pay_emp / pay_adv / pay_as / pay_ase / pay_line / pay_1151 / pay_ties / pay_k (hr_payroll/hr_payroll.test.sql).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the scenario up to a step: 1 the run created (draft), 2 + approved, 3 + E1 and E2 paid in two vouchers, 4 + E2's voucher cancelled.
-- p_inputs: the salaries, the advance and the absent employee (the brief's by default; fcy_07 passes the owner's).
create or replace function tests.fcy_cycle(p_email text, p_upto int,
                                           p_inputs jsonb default '{"e1": 300000, "e2": 450000, "adv": 90000, "absent": "e2"}'::jsonb)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.pay_new(p_email); c uuid := tests.pay_k(r, 'company'); pm date := (r ->> 'pm')::date;
  e1 uuid; e2 uuid; v_abs uuid; a uuid; v jsonb; v_run uuid; p1 jsonb; p2 jsonb;
begin
  e1 := tests.pay_emp(r, 'موظف أ', 'main', (p_inputs ->> 'e1')::numeric);
  e2 := tests.pay_emp(r, 'موظف ب', 'b', (p_inputs ->> 'e2')::numeric);
  a := tests.pay_adv(r, e1, (p_inputs ->> 'adv')::numeric, 3, pm);
  v_abs := case when p_inputs ->> 'absent' = 'e1' then e1 else e2 end;
  perform tests.pay_as(r, 'hr', format('public.attendance_record(%L, %L)', c, jsonb_build_array(
    jsonb_build_object('employee_id', v_abs, 'day', pm + 2, 'status', 'absent'),
    jsonb_build_object('employee_id', v_abs, 'day', pm + 3, 'status', 'absent'))));
  v := tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, pm));
  v_run := (v ->> 'id')::uuid;
  r := r || jsonb_build_object('e1', e1, 'e2', e2, 'adv', a, 'run', v_run, 'created', v);
  if p_upto >= 2 then
    r := r || jsonb_build_object('approved', tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run)));
  end if;
  if p_upto >= 3 then
    p1 := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[e1]));
    p2 := tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, %L)', c, v_run, r ->> 'box', array[e2]));
    r := r || jsonb_build_object('pay1', p1, 'pay2', p2);
  end if;
  if p_upto >= 4 then
    perform tests.pay_as(r, 'user', format('public.voucher_cancel(%L, %L, %L)', c, p2 ->> 'voucher_id', 'صُرف بالخطأ'));
  end if;
  perform tests.as_postgres();
  return r;
end $$;

-- an account's balance (credit - debit) by system key, all branches or one
create or replace function tests.fcy_cr(p_company uuid, p_key text, p_branch uuid default null)
returns numeric language sql stable as $$
  select coalesce(sum(l.credit - l.debit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = p_key and (p_branch is null or l.branch_id = p_branch) $$;

-- ------------------------------------------------------------------ fcy_01 E1's net after the first installment
create or replace function tests.test_fcy_01_e1_net_first_installment()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy01@example.test', 2); c uuid := tests.pay_k(r, 'company'); e1 uuid := tests.pay_k(r, 'e1');
  l jsonb := tests.pay_line(tests.pay_k(r, 'run'), e1);
begin
  -- advance_create: 90,000 / 3 = 30,000 a month, from M (moved by the fixture)
  return next is((select string_agg(i.seq || ':' || i.amount::numeric(20,2) || ':' || i.status, ' ' order by i.seq) from public.advance_installments i
                   where i.advance_id = tests.pay_k(r, 'adv')),
                 '1:30000.00:deducted 2:30000.00:scheduled 3:30000.00:scheduled', 'fcy_01: 90,000 / 3 = 30,000; the first is deducted in M');
  -- private.payroll_run_compute: a whole month => basic = the salary 300,000; no absence; the installments due in M (30,000) are deducted, capped
  -- by the net before them; net = 300,000 - 0 - 30,000 = 270,000
  return next is(((l ->> 'basic')::numeric, (l ->> 'absence')::numeric, (l ->> 'advances')::numeric, (l ->> 'net')::numeric),
                 (300000::numeric, 0::numeric, 30000::numeric, 270000::numeric), 'fcy_01: E1 300,000 - an installment of 30,000 = net 270,000');
  return next is(l ->> 'branch_id', r ->> 'main', 'fcy_01: E1''s line is in B1 (MAIN), the branch of his last day of service');
  -- 1151 after the approval: 90,000 - 30,000 = 60,000 still owed by E1
  return next is(tests.pay_1151(c, e1), 60000::numeric, 'fcy_01: E1 still owes 60,000 on 1151');
  return query select * from tests.pay_ties(c, 'fcy_01: ');
end $$;

-- ------------------------------------------------------------------ fcy_02 E2's absence by the code's rule
create or replace function tests.test_fcy_02_e2_absence()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy02@example.test', 1); c uuid := tests.pay_k(r, 'company'); e2 uuid := tests.pay_k(r, 'e2');
  l jsonb := tests.pay_line(tests.pay_k(r, 'run'), e2);
begin
  -- the rule (private.payroll_run_compute): a day = basic / hr_settings.absence_divisor, whatever the length of the month; the divisor is the
  -- company's setting, 30 by default (20270120000007 hr_settings; hr_settings_set changes it)
  return next is((select absence_divisor from public.hr_settings where company_id = c), 30, 'fcy_02: the company''s absence divisor is 30');
  -- absence = round(450,000 / 30 x 2, 2) = 30,000 (two absent days, capped by the basic earned); net = 450,000 - 30,000 = 420,000
  return next is(((l ->> 'absent_days')::numeric, (l ->> 'absence')::numeric, (l ->> 'net')::numeric), (2::numeric, 30000::numeric, 420000::numeric),
                 'fcy_02: E2 absent 2 days: 450,000 / 30 x 2 = 30,000; net 420,000');
  return next is(l ->> 'branch_id', r ->> 'b', 'fcy_02: E2''s line is in B2 (B)');
  -- the same rule with another divisor: 26 => round(450,000 / 26 x 2, 2) = 34,615.38 (the month's own length is never used)
  perform tests.pay_as(r, 'user', format('public.hr_settings_set(%L, %L)', c, '{"absence_divisor": 26}'));
  perform tests.pay_as(r, 'hr', format('public.payroll_run_recalculate(%L, %L)', c, r ->> 'run'));
  return next is((tests.pay_line(tests.pay_k(r, 'run'), e2) ->> 'absence')::numeric, 34615.38, 'fcy_02: with a divisor of 26: 450,000 / 26 x 2 = 34,615.38');
  return query select * from tests.pay_ties(c, 'fcy_02: ');
end $$;

-- ------------------------------------------------------------------ fcy_03 the run's entry, grouped per branch and component
create or replace function tests.test_fcy_03_entry_by_branch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy03@example.test', 2); c uuid := tests.pay_k(r, 'company');
begin
  return next is(r -> 'approved' ->> 'status', 'approved', 'fcy_03: the run is approved');
  -- payroll_run_approve: per branch, 5211 (salaries expense) Dr the wages = basic - absence - late + overtime + adjustments
  --   B: 450,000 - 30,000 = 420,000; MAIN: 300,000
  -- per branch 2121 (salaries payable) Cr the net (B 420,000; MAIN 270,000); 1151 (advances) Cr E1's installment 30,000, the only line that
  -- names an employee. No line for the absence: it lowers 5211.
  return next is((select string_agg(b.code || ':' || x.code || ':' || l.debit::numeric(20,2) || ':' || l.credit::numeric(20,2)
                                    || case when l.party_id is not null then ':E1' else '' end, ' ' order by b.code, x.code)
                    from public.journal_lines l join public.accounts x on x.id = l.account_id join public.branches b on b.id = l.branch_id
                   where l.entry_id = (select entry_id from public.payroll_runs where id = tests.pay_k(r, 'run'))),
                 'B:2121:0.00:420000.00 B:5211:420000.00:0.00 MAIN:1151:0.00:30000.00:E1 MAIN:2121:0.00:270000.00 MAIN:5211:300000.00:0.00',
                 'fcy_03: B 5211 420,000 / 2121 420,000; MAIN 5211 300,000 / 2121 270,000 / 1151 30,000 (E1)');
  return next is((select count(*)::int from public.journal_lines where entry_id = (select entry_id from public.payroll_runs where id = tests.pay_k(r, 'run'))
                     and party_id = tests.pay_k(r, 'e2')), 0, 'fcy_03: no line names E2');
  return query select * from tests.pay_ties(c, 'fcy_03: ');
end $$;

-- ------------------------------------------------------------------ fcy_04 pay both, cancel E2's voucher
create or replace function tests.test_fcy_04_pay_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy04@example.test', 3); c uuid := tests.pay_k(r, 'company'); v_run uuid := tests.pay_k(r, 'run');
begin
  -- payroll_run_pay: one voucher per call, the nets: 270,000 (E1), then 420,000 (E2) => the run is paid
  return next is(((r -> 'pay1' ->> 'amount')::numeric, (r -> 'pay2' ->> 'amount')::numeric, r -> 'pay2' ->> 'status'),
                 (270000::numeric, 420000::numeric, 'paid'::text), 'fcy_04: two vouchers, 270,000 and 420,000; the run is paid');
  return next is(tests.fcy_cr(c, 'salaries_payable'), 0::numeric, 'fcy_04: 2121 is cleared');
  perform tests.pay_as(r, 'user', format('public.voucher_cancel(%L, %L, %L)', c, r -> 'pay2' ->> 'voucher_id', 'صُرف بالخطأ'));
  -- private.payroll_payment_voucher_cancel: the cancelled voucher gives E2's amount back to the run
  return next is(((select status from public.payroll_runs where id = v_run), (tests.pay_line(v_run, tests.pay_k(r, 'e2')) ->> 'paid_amount')::numeric,
                  (tests.pay_line(v_run, tests.pay_k(r, 'e1')) ->> 'paid_amount')::numeric),
                 ('approved'::text, 0::numeric, 270000::numeric), 'fcy_04: the run is approved again; E2 unpaid, E1 still paid');
  -- 2121 carries E2's net, in his branch: 420,000 in B, 0 in MAIN
  return next is((tests.fcy_cr(c, 'salaries_payable'), tests.fcy_cr(c, 'salaries_payable', tests.pay_k(r, 'b')),
                  tests.fcy_cr(c, 'salaries_payable', tests.pay_k(r, 'main'))), (420000::numeric, 420000::numeric, 0::numeric),
                 'fcy_04: 2121 = E2''s net 420,000, all of it in B');
  -- the MAIN box: - 90,000 (the advance) - 270,000 (E1); E2's 420,000 came back (it started empty)
  return next is(- tests.fcy_cr(c, 'cash', tests.pay_k(r, 'main')), -360000::numeric, 'fcy_04: the box paid 90,000 + 270,000 = 360,000');
  return query select * from tests.pay_ties(c, 'fcy_04: ');
end $$;

-- ------------------------------------------------------------------ fcy_05 report_payroll_summary
create or replace function tests.test_fcy_05_summary()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy05@example.test', 4); c uuid := tests.pay_k(r, 'company'); pm date := (r ->> 'pm')::date; j jsonb; t jsonb;
begin
  j := tests.pay_as(r, 'acc', format('public.report_payroll_summary(%L, %L)', c,
         jsonb_build_object('from', pm, 'to', (pm + interval '1 month' - interval '1 day')::date)));
  t := j -> 'totals';
  -- the approved lines of M: basic 300,000 + 450,000 = 750,000; absence 30,000 (E2); advances 30,000 (E1); deductions 0 (the pay components'
  -- deductions only); net 270,000 + 420,000 = 690,000; paid 270,000; outstanding 420,000; wages = basic - absence = 720,000 (= 5211)
  return next is(((t ->> 'employees')::int, (t ->> 'basic')::numeric, (t ->> 'absence')::numeric, (t ->> 'advances')::numeric, (t ->> 'deductions')::numeric,
                  (t ->> 'net')::numeric, (t ->> 'paid')::numeric, (t ->> 'outstanding')::numeric, (t ->> 'wages')::numeric),
                 (2, 750000::numeric, 30000::numeric, 30000::numeric, 0::numeric, 690000::numeric, 270000::numeric, 420000::numeric, 720000::numeric),
                 'fcy_05: basic 750,000, absence 30,000, advances 30,000, deductions 0, net 690,000, paid 270,000, outstanding 420,000');
  -- by branch (the default grouping), in branch code order: B then MAIN
  return next is((select string_agg((x ->> 'branch_code') || ':' || (x ->> 'net')::numeric || ':' || (x ->> 'paid')::numeric || ':' || (x ->> 'outstanding')::numeric,
                                    ' ' order by o) from jsonb_array_elements(j -> 'rows') with ordinality q(x, o)),
                 'B:420000.00:0.00:420000.00 MAIN:270000.00:270000.00:0.00', 'fcy_05: B 420,000 outstanding; MAIN 270,000 paid');
  -- the report = the ledger: outstanding = 2121; wages = 5211
  return next is(((t ->> 'outstanding')::numeric, (t ->> 'wages')::numeric), (tests.fcy_cr(c, 'salaries_payable'), - tests.fcy_cr(c, 'salaries_expense')),
                 'fcy_05: outstanding = 2121 and wages = 5211');
  return query select * from tests.pay_ties(c, 'fcy_05: ');
end $$;

-- ------------------------------------------------------------------ fcy_06 who sees which line
create or replace function tests.test_fcy_06_visibility()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy06@example.test', 4); c uuid := tests.pay_k(r, 'company'); v_run uuid := tests.pay_k(r, 'run');
begin
  -- the branch manager of B1 (MAIN): no hr.payroll.view, so payroll_lines' policy shows him no line of E2, nor any other (owner 5.1)
  perform tests.as_user(tests.pay_k(r, 'mgr'));
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run and employee_id = tests.pay_k(r, 'e2')), 0,
                 'fcy_06: the branch manager of B1 sees no line of E2');
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run), 0, '... nor any payroll line');
  perform tests.as_postgres();
  return next is(tests.pay_ase(r, 'mgr', format('public.report_payroll_summary(%L, %L)', c, '{}')) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 '... and the payroll summary refuses him');
  -- the hr of B (hr.payroll.view limited to B) sees E2's line and not E1's
  perform tests.as_user(tests.pay_k(r, 'hrb'));
  return next is((select string_agg(employee_id::text, ',') from public.payroll_lines where run_id = v_run), r ->> 'e2',
                 'fcy_06: the hr of B sees E2''s line only');
  perform tests.as_postgres();
  -- the hr of all branches sees both
  perform tests.as_user(tests.pay_k(r, 'hr'));
  return next is((select count(*)::int from public.payroll_lines where run_id = v_run), 2, 'fcy_06: the hr of all branches sees both lines');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ fcy_07 the owner's manual trial with his own inputs
-- tasks/T007-manual-trial.md: 3.1 E1 («موظف أ») 300,000; 3.2 E2 («موظف ب») 200,000 in a second branch; 3.3 an advance to E1 of 60,000 in 3;
-- 3.5 E1 absent two days; part 4 the run, approved, paid from the box, E2's voucher cancelled (4.8).
create or replace function tests.test_fcy_07_owner_trial()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcy_cycle('fcy07@example.test', 4, '{"e1": 300000, "e2": 200000, "adv": 60000, "absent": "e1"}'::jsonb);
  c uuid := tests.pay_k(r, 'company'); v_run uuid := tests.pay_k(r, 'run'); pm date := (r ->> 'pm')::date; l1 jsonb; t jsonb;
begin
  l1 := tests.pay_line(v_run, tests.pay_k(r, 'e1'));
  -- 3.3: 60,000 / 3 = 20,000 a month (owner: 3 x 20,000)
  return next is((select string_agg(amount::numeric(20,2)::text, ',' order by seq) from public.advance_installments where advance_id = tests.pay_k(r, 'adv')),
                 '20000.00,20000.00,20000.00', 'fcy_07 3.3: three installments of 20,000');
  -- 4.1: two lines
  return next is(jsonb_array_length(r -> 'created' -> 'lines'), 2, 'fcy_07 4.1: two lines');
  -- 4.2: basic 300,000; absence 300,000 / 30 x 2 = 20,000; installment 20,000; net 260,000 (owner: the same four figures)
  return next is(((l1 ->> 'basic')::numeric, (l1 ->> 'absence')::numeric, (l1 ->> 'advances')::numeric, (l1 ->> 'net')::numeric),
                 (300000::numeric, 20000::numeric, 20000::numeric, 260000::numeric), 'fcy_07 4.2: 300,000 - 20,000 - 20,000 = 260,000');
  -- 4.3: E2 200,000 (owner: 200,000)
  return next is((tests.pay_line(v_run, tests.pay_k(r, 'e2')) ->> 'net')::numeric, 200000::numeric, 'fcy_07 4.3: E2 net 200,000');
  -- 4.5: two vouchers, 260,000 + 200,000 = 460,000 (owner: one or two vouchers totalling 460,000)
  return next is((r -> 'pay1' ->> 'amount')::numeric + (r -> 'pay2' ->> 'amount')::numeric, 460000::numeric, 'fcy_07 4.5: paid 460,000 in two vouchers');
  -- 4.7: one installment deducted, 40,000 left (owner: the same)
  return next is((tests.pay_1151(c, tests.pay_k(r, 'e1')),
                  (select count(*)::int from public.advance_installments where advance_id = tests.pay_k(r, 'adv') and status = 'deducted')),
                 (40000::numeric, 1), 'fcy_07 4.7: one installment deducted, 40,000 left');
  -- 4.8: E2's voucher cancelled: E2 is unpaid in the run, the run approved again (owner: «غير مصروف»)
  return next is(((tests.pay_line(v_run, tests.pay_k(r, 'e2')) ->> 'paid_amount')::numeric, (select status from public.payroll_runs where id = v_run)),
                 (0::numeric, 'approved'::text), 'fcy_07 4.8: E2 unpaid, the run approved again');
  -- 6.3 (payroll part): the box paid 60,000 (the advance) + 260,000 (E1) = 320,000; with the 50,000 of freight (fcp_07) 370,000 (owner: 370,000)
  return next is(- tests.fcy_cr(c, 'cash', tests.pay_k(r, 'main')), -320000::numeric, 'fcy_07 6.3: the box paid 60,000 + 260,000 = 320,000');
  -- 6.5: report_payroll_summary: basic 300,000 + 200,000 = 500,000; absence 20,000; advances 20,000; deductions 0; net 460,000; paid 260,000.
  -- owner: «إجمالي 500,000، خصومات 40,000، صافٍ 460,000، مصروف 260,000»: his 40,000 of deductions is the report's absence + advances; its
  -- «deductions» column counts the pay components' deductions only (0 here)
  t := tests.pay_as(r, 'acc', format('public.report_payroll_summary(%L, %L)', c,
         jsonb_build_object('from', pm, 'to', (pm + interval '1 month' - interval '1 day')::date))) -> 'totals';
  return next is(((t ->> 'basic')::numeric, (t ->> 'absence')::numeric, (t ->> 'advances')::numeric, (t ->> 'deductions')::numeric,
                  (t ->> 'net')::numeric, (t ->> 'paid')::numeric),
                 (500000::numeric, 20000::numeric, 20000::numeric, 0::numeric, 460000::numeric, 260000::numeric),
                 'fcy_07 6.5: basic 500,000, absence 20,000 + advances 20,000 (deductions 0), net 460,000, paid 260,000');
  return query select * from tests.pay_ties(c, 'fcy_07: ');
end $$;
