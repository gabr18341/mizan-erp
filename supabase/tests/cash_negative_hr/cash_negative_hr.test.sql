-- Migration 20270122000009 (T8-1): ccp_02b, ccp_04 and ccp_09 of cash_negative/cash_negative.test.sql, on the payroll fixture (tests.pay_*).

create or replace function tests.test_ccp_02b_payroll_and_advance()
returns setof text language plpgsql as $$
declare r jsonb := tests.pay_new('ccp02b@x.test'); c uuid := (r ->> 'company')::uuid; e uuid; e2 uuid; v_run uuid;
begin
  e := tests.pay_emp(r, 'موظف', 'main', 30000);
  e2 := tests.pay_emp(r, 'موظف آخر', 'b', 20000);
  return query select tests.ccp_twice(r, 'user', 'advance_create', jsonb_build_object('advance', jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', e,
    'amount', 1000, 'installments', 1, 'start_month', to_char(((r ->> 'cm')::date + interval '1 month'), 'YYYY-MM'), 'cash_account_id', r ->> 'box')), '[0, 1000, -1000]', 'box');
  perform tests.as_user((r ->> 'user')::uuid);
  v_run := (public.payroll_run_create(c, (r ->> 'pm')::date, null) ->> 'id')::uuid;
  perform public.payroll_run_approve(c, v_run);
  perform tests.as_postgres();
  return query select tests.ccp_twice(r, 'user', 'payroll_run_pay', jsonb_build_object('run_id', v_run, 'cash_account_id', r ->> 'box', 'employee_ids', jsonb_build_array(e)),
    '[-1000, 30000, -31000]', 'box');
  return query select tests.ccp_twice(r, 'user', 'payroll_run_pay', jsonb_build_object('run_id', v_run, 'cash_account_id', r ->> 'box'), '[-31000, 20000, -51000]', 'box');
  return next is((select status from public.payroll_runs where id = v_run), 'paid', 'ccp_02: the run is paid');
end $$;

create or replace function tests.test_ccp_04_who_may_not_see()
returns setof text language plpgsql as $$
declare r jsonb := tests.pay_new('ccp04@x.test'); c uuid := (r ->> 'company')::uuid; e uuid; v jsonb; a jsonb; f jsonb; s jsonb;
begin
  e := tests.pay_emp(r, 'موظف', 'main', 30000);
  a := jsonb_build_object('advance', jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', e, 'amount', 1000, 'installments', 1,
         'start_month', to_char(((r ->> 'cm')::date + interval '1 month'), 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
  v := tests.ccp(r, 'hr', 'advance_create', a);
  return next is((v #> '{detail,errors,0}') - 'name', jsonb_build_object('field', 'cash_account_id', 'code', 'balance_negative', 'cash_account_id', r -> 'box', 'kind', 'cash', 'currency', 'SDG'),
                 'ccp_04: HR, who reads no balance: told, and no figure');
  return next is(tests.ccp(r, 'hr', 'advance_create', a, '{"confirm_negative_cash":true}') #>> '{detail,errors,0,code}', 'balance_negative', 'ccp_04: ... a yes that names no box: asked');
  v := tests.ccp(r, 'hr', 'advance_create', a, tests.ccp_yes(v));
  return next is(v ->> 'status', 'active', 'ccp_04: ... his yes to that box, without a figure: recorded');
  return next is((select user_id from audit.log where company_id = c and action = 'negative_cash_confirmed'), (r ->> 'hr')::uuid, 'ccp_04: ... under his name');
  -- the box holds a line of an entry that says a cost: its balance is not for who may not see costs
  perform tests.set_claims((r ->> 'user')::uuid);
  perform public.role_override_set(c, 'external_accountant', 'inventory.cost.view', false);
  perform tests.as_postgres();
  a := jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 1));
  return next is(tests.ccp_figs(tests.ccp(r, 'ext', 'voucher_post', a)), '[-1000, 1, -1001]'::jsonb, 'ccp_04: without cost view, a box without costs: the figures');
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.jv_post(c, jsonb_build_array(tests.jv_line(tests.acc_id(c, 'inventory'), 'debit', 7), tests.jv_line(tests.rp_acc(c, '1111'), 'credit', 7)));
  perform tests.as_postgres();
  return next is(tests.ccp_figs(tests.ccp(r, 'ext', 'voucher_post', a)), '[null, null, null]'::jsonb, 'ccp_04: ... once it paid for stock: none, as the cash report leaves those lines out for him');
  return next is(tests.ccp_figs(tests.ccp(r, 'acc', 'voucher_post', a)), '[-1007, 1, -1008]'::jsonb, 'ccp_04: ... and an accountant who sees costs has them');
end $$;

create or replace function tests.test_ccp_09_audit_privacy()
returns setof text language plpgsql as $$
declare r jsonb := tests.pay_new('ccp09@x.test'); c uuid := (r ->> 'company')::uuid; e uuid; v jsonb; a jsonb; n int; m int;
begin
  e := tests.pay_emp(r, 'موظف', 'main', 30000);
  a := jsonb_build_object('advance', jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', e, 'amount', 1000, 'installments', 1,
         'start_month', to_char(((r ->> 'cm')::date + interval '1 month'), 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
  perform tests.ccp(r, 'user', 'advance_create', a, tests.ccp_yes(tests.ccp(r, 'user', 'advance_create', a)));
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
    select c, 'external_accountant', x, false from unnest(array['hr.payroll.view', 'hr.advances.manage']) x;
  n := jsonb_array_length(tests.pay_as(r, 'ext', format($q$public.audit_log_list(%L, '{"action":"negative_cash_confirmed"}') -> 'items'$q$, c)));
  m := jsonb_array_length(tests.pay_as(r, 'user', format($q$public.audit_log_list(%L, '{"action":"negative_cash_confirmed"}') -> 'items'$q$, c)));
  return next is(array[n, m], array[0, 1], 'ccp_09: the owner finds it in the audit log; who may not read an advance does not');
end $$;
