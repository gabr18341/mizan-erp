-- T7-A1 (migration 20270122000001): the seller as issued, a payroll run and its payslips (ssn_05). Helpers: seller_snapshot/helpers.test.sql
-- (tests.ssn_*), hr_reports/hr_reports.test.sql (tests.hrr_*).

-- ------------------------------------------------------------------ ssn_05 a payroll run
create or replace function tests.test_ssn_05_payroll_run()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hrr_new('ssn05@x.test'); c uuid := tests.hrr_k(r, 'company'); e1 uuid; v_run uuid; s jsonb; t text; v jsonb; e jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  e1 := tests.hrr_emp(r, 'موظف القسيمة', 'main', 100000);
  v_run := tests.hrr_run(r, (r ->> 'm0')::date, null, false);
  return next is(tests.ssn_snap('payroll_runs', v_run), null, 'a draft payroll run holds no seller snapshot');
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  perform tests.hrr_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  s := tests.ssn_snap('payroll_runs', v_run);
  return next is(s, tests.ssn_want(c), 'the approval stamps the run with the company''s profile of that day');
  return next is(s ->> 'tax_number', '30022', '... its tax number');
  t := tests.ssn_share(r, 'hr', 'payslip', tests.hrr_line(v_run, e1));
  v := tests.ssn_view(t);
  return next is(v -> 'company', s - 'v', 'the payslip of its line shows the run''s seller');
  perform tests.ssn_fill(r, tests.ssn_profile('33'));
  return next is(tests.ssn_view(t) -> 'company', s - 'v', '... and keeps it after a profile change');
  return next is(tests.ssn_keys(tests.ssn_view(t) -> 'company'), 'address,city,commercial_registration,country,email,legal_name,name,name_en,phone,tax_number',
                 '... the ten keys, no version key');
  e := tests.ssn_set('payroll_runs', v_run, '{"v":1,"name":"x"}');
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'an approved run''s seller snapshot never changes');
  return next is(e -> 'detail' ->> 'reason', 'seller_snapshot_immutable', '... reason seller_snapshot_immutable');
  -- paid: kept
  perform tests.as_postgres();
  update public.payroll_runs set status = 'paid' where id = v_run;
  return next is(tests.ssn_snap('payroll_runs', v_run), s, 'a paid run keeps its stamp');
end $$;
