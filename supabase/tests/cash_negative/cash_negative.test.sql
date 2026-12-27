-- Migration 20270122000009 (T8-1): public.cash_checked_post, the warning before a cash box or a bank account goes below zero.
--   ccp_01 an expense from an empty box: refused with the figures, nothing left behind; confirmed: posted, one audit row; at zero: not asked
--   ccp_02 every action: refused below zero and undone whole, posted once confirmed, the same entry the function itself makes; a bank, a USD box
--   ccp_03 the confirmation fits what was shown: a lower balance asks again, a higher one does not; another account; a yes without figures
--   ccp_04 who may not see the balance: told, no figures; his yes needs none; a cost in the box's lines hides them too
--   ccp_05 the request id is not used up by a refusal, and a repeat of what was posted is `replayed`, never asked and never posted twice
--   ccp_06 the call: unknown action, keys, types; the inner function's own refusals pass as they are; rights, MFA, another company
--   ccp_07 money that comes in is not asked; an earlier date is judged by what is left now; an entry over two boxes names both
--   ccp_08 the functions inside are as they were: called by themselves they post below zero
--   ccp_09 the audit row of a payroll payment is not for who may not read that payment
--   ccp_10 the day: money dated ahead does not cover today; a payment dated ahead counts what is in by then; one dated back, today's balance
--   ccp_12 «today» is the company's day, in a time zone where it is not the server's (UTC) day at the hour of the test
--   ccp_11 an approval passes through, of a sale and of a return: the question does not use it up, and the yes posts with the same one
-- Two at once: scripts/db-concurrency.sh. ccp_02b, 04 and 09 (payroll, advances) are in cash_negative_hr.
-- Helpers: helpers.test.sql (ccp_*), sales (sinv_*), sales_returns (sret_*), accounting (jv_*, rp_*).

create or replace function tests.test_ccp_01_an_expense()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ccp01@x.test'); c uuid := (r ->> 'company')::uuid; d uuid; v jsonb; s text; n int; e uuid; v_name text;
begin
  select name into v_name from public.cash_accounts where id = (r ->> 'box')::uuid;
  d := tests.ccp_draft(r, 'box', 75.5);
  s := tests.ccp_state(c);
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d));
  return next is(v, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object(
    'field', 'cash_account_id', 'code', 'balance_negative', 'cash_account_id', r -> 'box', 'name', v_name, 'kind', 'cash', 'currency', 'SDG',
    'balance_before', 0, 'amount', 75.5, 'balance_after', -75.5)))), 'ccp_01: an empty box: refused with what is in it, the amount and what is left');
  return next is(tests.ccp_state(c), s, 'ccp_01: ... nothing is left behind: no entry, number or audit row');
  return next is((select status || coalesce(number, '-') from public.vouchers where id = d), 'draft-', 'ccp_01: ... and the draft is a draft');
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d), tests.ccp_yes(v));
  return next is(v ->> 'status', 'posted', 'ccp_01: confirmed: posted');
  e := (v ->> 'journal_entry_id')::uuid;
  return next is(tests.ccp_bal((r ->> 'box')::uuid), -75.5, 'ccp_01: ... and the box is below zero');
  return next is((select jsonb_agg(jsonb_build_object('u', user_id, 't', table_name, 'r', record_id, 'd', new_data)) from audit.log where company_id = c and action = 'negative_cash_confirmed'),
    jsonb_build_array(jsonb_build_object('u', r -> 'user', 't', 'journal_entries', 'r', e, 'd', jsonb_build_object('action', 'voucher_post', 'cash_account_id', r -> 'box',
      'cash_account_name', v_name, 'currency', 'SDG', 'balance_before', 0, 'amount', 75.5, 'balance_after', -75.5, 'source_type', 'voucher', 'source_id', d))),
    'ccp_01: ... one audit row: who, which box, before, amount, after, the document');
  -- below zero already: asked again
  d := tests.ccp_draft(r, 'box', 1);
  return next is(tests.ccp_figs(tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d))), '[-75.5, 1, -76.5]'::jsonb, 'ccp_01: a box below zero already: asked again');
  -- exactly to zero, and above: not asked, no audit row
  perform tests.ccp_fund(r, 'box', 100);
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 4.5)));
  return next is(v ->> 'status', 'posted', 'ccp_01: above zero: posted without a question');
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 20)));
  return next is(v ->> 'status', 'posted', 'ccp_01: exactly to zero: posted without a question');
  return next is(tests.ccp_bal((r ->> 'box')::uuid), 0::numeric, 'ccp_01: ... (it is at zero)');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'negative_cash_confirmed'), 1, 'ccp_01: ... and no other audit row');
end $$;

create or replace function tests.test_ccp_02_every_action()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ccp_new('ccp02@x.test'); c uuid := (r ->> 'company')::uuid; v_id uuid; v jsonb; v_inv uuid; v_line uuid; p jsonb; v_run uuid; o uuid := (r ->> 'user')::uuid; a5 uuid := tests.rp_acc((r ->> 'company')::uuid, '5222');
begin
  -- a bank, a USD box, a transfer's own box
  return query select tests.ccp_twice(r, 'acc_u', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'bank', 300)), '[0, 300, -300]', 'bank');
  return query select tests.ccp_twice(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'usdbox', 75)), '[0, 75, -75]', 'usdbox', 'USD');
  return query select tests.ccp_twice(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'boxb', 40,
    jsonb_build_object('type', 'transfer', 'to_cash_account_id', r ->> 'box', 'category_account_id', null))), '[0, 40, -40]', 'boxb');
  -- a supplier paid
  return query select tests.ccp_twice(r, 'acc_u', 'supplier_payment_post', jsonb_build_object('payment', jsonb_build_object('request_id', gen_random_uuid(),
    'supplier_id', r ->> 's1', 'cash_account_id', r ->> 'boxb', 'amount', 10, 'allocations', '[]'::jsonb)), '[-40, 10, -50]', 'boxb');
  -- a receipt cancelled: its money goes back (box holds 40; the receipt's 60 were spent)
  perform tests.as_user(o);
  v_id := (public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc', 'cash_account_id', r ->> 'box', 'amount', 60, 'currency', 'SDG')) ->> 'id')::uuid;
  perform tests.ccp_direct(r, tests.ccp_draft(r, 'box', 90));
  perform tests.as_postgres();
  return query select tests.ccp_twice(r, 'user', 'voucher_cancel', jsonb_build_object('voucher_id', v_id, 'reason', 'خطأ'), '[10, 60, -50]', 'box', 'SDG', 'reversal_entry_id');
  -- a journal entry on the box, and its reversal the other way
  perform tests.as_user(o);
  v_id := (public.journal_save_draft(c, jsonb_build_object('branch_id', r ->> 'main', 'entry_date', tests.jv_today(), 'lines', jsonb_build_array(
    tests.jv_line(a5, 'debit', 5), tests.jv_line(tests.rp_acc(c, '1111'), 'credit', 5)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return query select tests.ccp_twice(r, 'acc_u', 'journal_post', jsonb_build_object('entry_id', v_id), '[-50, 5, -55]', 'box', 'SDG', 'id');
  perform tests.as_user(o);
  v_id := (public.journal_save_draft(c, jsonb_build_object('branch_id', r ->> 'main', 'entry_date', tests.jv_today(), 'lines', jsonb_build_array(
    tests.jv_line(tests.rp_acc(c, '1111'), 'debit', 15), tests.jv_line(a5, 'credit', 15)))) ->> 'id')::uuid;
  perform public.journal_post(c, v_id);
  perform tests.as_postgres();
  return query select tests.ccp_twice(r, 'acc_u', 'journal_reverse', jsonb_build_object('entry_id', v_id, 'reason', 'خطأ'), '[-40, 15, -55]', 'box', 'SDG', 'id');
  -- a purchase paid at once
  perform tests.as_user(o);
  v_id := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(
    jsonb_build_object('item_id', r ->> 'a', 'qty', 2, 'unit_cost', 10)), 'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'cash_account_id', r ->> 'box', 'amount', 20)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return query select tests.ccp_twice(r, 'acc_u', 'purchase_invoice_post', jsonb_build_object('invoice_id', v_id, 'request_id', gen_random_uuid()), '[-55, 20, -75]', 'box', 'SDG', 'entry_id');
  -- a sale refunded in cash
  v_inv := tests.sret_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 2, 100)), 'cash');
  v_line := tests.sret_lid(v_inv);
  return query select tests.ccp_twice(r, 'user', 'sales_return_post', jsonb_build_object('return', tests.sret_pl(v_inv, jsonb_build_array(tests.sret_l(v_line, 2)),
    jsonb_build_array(tests.sinv_p('cash', 200)))), '[125, 200, -75]', 'box');
  -- dollars taken, pounds given back: 0.04 USD at 2,650 = 106 for 100
  v_inv := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 100)), jsonb_build_array(tests.sinv_p('cash_usd', 0.04))));
  perform tests.as_postgres();
  v := tests.ccp(r, 'user', 'sales_invoice_post', jsonb_build_object('invoice_id', v_inv));
  return next is(v #>> '{detail,errors,0,cash_account_id}', r ->> 'box', 'ccp_02: sales_invoice_post: the change of a dollar payment leaves the pound box');
  return next is((select status from public.sales_invoices where id = v_inv), 'draft', 'ccp_02: ... the invoice is a draft');
  v := tests.ccp(r, 'user', 'sales_invoice_post', jsonb_build_object('invoice_id', v_inv), tests.ccp_yes(v));
  return next is(v ->> 'status', 'posted', 'ccp_02: ... confirmed: posted');
end $$;

create or replace function tests.test_ccp_03_the_confirmation_fits()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('ccp03@x.test'); v jsonb; y jsonb; a jsonb; d uuid;
begin
  perform tests.ccp_fund(r, 'box', 50);
  d := tests.ccp_draft(r, 'box', 80);
  a := jsonb_build_object('voucher_id', d);
  v := tests.ccp(r, 'user', 'voucher_post', a);
  y := tests.ccp_yes(v);
  return next is(tests.ccp_figs(v), '[50, 80, -30]'::jsonb, 'ccp_03: he is shown 50, 80, -30');
  -- another payment meanwhile
  perform tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 10)));
  v := tests.ccp(r, 'user', 'voucher_post', a, y);
  return next is(tests.ccp_figs(v), '[40, 80, -40]'::jsonb, 'ccp_03: another payment came between: his yes was to -30, asked again with the new figures');
  return next is((select status from public.vouchers where id = d), 'draft', 'ccp_03: ... nothing posted');
  foreach y in array array['{"confirm_negative_cash":true}', '{"confirm_negative_cash":true,"accounts":[]}',
      jsonb_build_object('confirm_negative_cash', true, 'accounts', jsonb_build_array(jsonb_build_object('cash_account_id', r -> 'box')))::text,
      jsonb_build_object('confirm_negative_cash', true, 'accounts', jsonb_build_array(jsonb_build_object('cash_account_id', r -> 'bank', 'balance_after', -40)))::text,
      (tests.ccp_yes(v) || '{"confirm_negative_cash":false}')::text]::jsonb[] loop
    return next is(tests.ccp(r, 'user', 'voucher_post', a, y) #>> '{detail,errors,0,code}', 'balance_negative', 'ccp_03: no yes to this figure: asked: ' || left(y::text, 90));
  end loop;
  -- money came in meanwhile: what is left is higher than what he accepted
  perform tests.ccp_fund(r, 'box', 5);
  v := tests.ccp(r, 'user', 'voucher_post', a, tests.ccp_yes(v));
  return next is(v ->> 'status', 'posted', 'ccp_03: more in the box than he was shown: posted');
  return next is((select new_data ->> 'balance_after' from audit.log where action = 'negative_cash_confirmed' and record_id = (v ->> 'journal_entry_id')::uuid)::numeric, -35::numeric, 'ccp_03: ... the audit row says what was left');
end $$;

create or replace function tests.test_ccp_05_request_ids()
returns setof text language plpgsql as $$
declare r jsonb := tests.ccp_new('ccp05@x.test'); c uuid := (r ->> 'company')::uuid; q uuid := gen_random_uuid(); a jsonb; v jsonb; w jsonb; x jsonb; d uuid; dq uuid := gen_random_uuid();
begin
  a := jsonb_build_object('payment', jsonb_build_object('request_id', q, 'supplier_id', r ->> 's1', 'cash_account_id', r ->> 'boxb', 'amount', 10, 'allocations', '[]'::jsonb));
  v := tests.ccp(r, 'acc_u', 'supplier_payment_post', a);
  return next is((select count(*)::int from public.vouchers where company_id = c and client_request_id = q), 0, 'ccp_05: a refusal does not use the request id');
  w := tests.ccp(r, 'acc_u', 'supplier_payment_post', a, tests.ccp_yes(v));
  return next ok(w ->> 'number' is not null and not w ? 'replayed', 'ccp_05: the confirmed call is a first one, not a repeat');
  x := tests.ccp(r, 'acc_u', 'supplier_payment_post', a, tests.ccp_yes(v));
  return next is(jsonb_build_array(x -> 'replayed', x -> 'id'), jsonb_build_array(true, w -> 'id'), 'ccp_05: the same again (a lost answer): replayed');
  x := tests.ccp(r, 'acc_u', 'supplier_payment_post', a);
  return next is(x -> 'replayed', 'true'::jsonb, 'ccp_05: ... and not asked, with no yes at all');
  return next is((select count(*)::int from public.vouchers where company_id = c and client_request_id = q), 1, 'ccp_05: one payment');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'negative_cash_confirmed'), 1, 'ccp_05: one audit row');
  -- a voucher's draft made under a request id
  d := tests.ccp_draft(r, 'boxb', 3, jsonb_build_object('request_id', dq));
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d));
  w := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d), tests.ccp_yes(v));
  x := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d), tests.ccp_yes(v));
  return next is(jsonb_build_array(x -> 'replayed', x -> 'number'), jsonb_build_array(true, w -> 'number'), 'ccp_05: a voucher posted twice: replayed, one number');
  return next is(tests.ccp_bal((r ->> 'boxb')::uuid), -13::numeric, 'ccp_05: the money left once');
end $$;

create or replace function tests.test_ccp_06_the_call()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ccp06@x.test'); d uuid := tests.ccp_draft(r, 'box', 1); a jsonb := jsonb_build_object('voucher_id', d); x text; v jsonb; s text := tests.ccp_state((r ->> 'company')::uuid);
  z uuid := gen_random_uuid();
begin
  foreach x in array array['', 'voucher_save_draft', 'fiscal_year_close', 'private.post_journal', 'voucher_post; drop table x', 'purchase_invoice_cancel'] loop
    return next is(tests.ccp(r, 'user', x, a) #> '{detail,errors}', '[{"field":"action","code":"unknown"}]'::jsonb, 'ccp_06: no such action: ' || x);
  end loop;
  return next is(tests.ccp(r, 'user', null, a) #>> '{detail,errors,0,field}', 'action', 'ccp_06: no action');
  return next is(tests.ccp(r, 'user', 'voucher_post', a || '{"x":1}') #> '{detail,errors}', '[{"field":"x","code":"unknown"}]'::jsonb, 'ccp_06: an unknown key');
  return next is(tests.ccp(r, 'user', 'voucher_post', '{}') #> '{detail,errors}', '[{"field":"voucher_id","code":"required"}]'::jsonb, 'ccp_06: a missing key');
  return next is(tests.ccp(r, 'user', 'voucher_post', null) #> '{detail,errors}', '[{"field":"args","code":"invalid"}]'::jsonb, 'ccp_06: no arguments');
  return next is(tests.ccp(r, 'user', 'voucher_post', '{"voucher_id":"x"}') #> '{detail,errors}', '[{"field":"voucher_id","code":"invalid"}]'::jsonb, 'ccp_06: an id that is none');
  return next is(tests.ccp(r, 'user', 'payroll_run_pay', jsonb_build_object('run_id', z, 'cash_account_id', z, 'employee_ids', '["x"]'::jsonb)) #>> '{detail,errors,0,field}', 'employee_ids', 'ccp_06: a list with one that is none');
  return next is(tests.ccp(r, 'user', 'supplier_payment_post', '{"payment":[]}') #>> '{detail,errors,0,field}', 'payment', 'ccp_06: a payment that is no object');
  foreach x in array array['[]', '{"x":1}', '{"confirm_negative_cash":"yes"}', '{"confirm_negative_cash":true,"accounts":{}}', '{"confirm_negative_cash":true,"accounts":[1]}',
      '{"confirm_negative_cash":true,"accounts":[{"cash_account_id":"x","balance_after":"1"}]}'] loop
    return next is(tests.ccp(r, 'user', 'voucher_post', a, x::jsonb) ->> 'code', 'VALIDATION_FAILED', 'ccp_06: options refused: ' || x);
  end loop;
  return next is(tests.ccp(r, 'user', 'voucher_post', a, null) #>> '{detail,errors,0,code}', 'balance_negative', 'ccp_06: no options: the question');
  -- what the function itself refuses
  return next is(tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', z)) ->> 'code', 'NOT_FOUND', 'ccp_06: its own NOT_FOUND');
  return next is(tests.ccp(r, 'cash_u', 'voucher_post', a) ->> 'code', 'INSUFFICIENT_PERMISSION', 'ccp_06: its own permission');
  return next is(tests.ccp(r, 'bm_u', 'voucher_post', a) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'ccp_06: its own branch');
  return next is(tests.ccp(r || jsonb_build_object('other', tests.create_user('ccp06o@x.test')), 'other', 'voucher_post', a) ->> 'code', 'NOT_A_MEMBER', 'ccp_06: no member');
  return next is(tests.ccp_state((r ->> 'company')::uuid), s, 'ccp_06: nothing of all this left anything');
  insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at) values (gen_random_uuid(), (r ->> 'user')::uuid, 'totp', 'verified', now(), now());
  return next is(tests.ccp(r, 'user', 'voucher_post', a, tests.ccp_yes('{"detail":{"errors":[]}}')) ->> 'code', 'MFA_REQUIRED', 'ccp_06: a second factor not given');
  return next ok(not has_function_privilege('anon', 'public.cash_checked_post(uuid, text, jsonb, jsonb)', 'execute')
                 and has_function_privilege('authenticated', 'public.cash_checked_post(uuid, text, jsonb, jsonb)', 'execute'), 'ccp_06: for a session, not for anon');
end $$;

create or replace function tests.test_ccp_07_direction_date_and_two_boxes()
returns setof text language plpgsql as $$
declare r jsonb := tests.ccp_new('ccp07@x.test'); c uuid := (r ->> 'company')::uuid; o uuid := (r ->> 'user')::uuid; v jsonb; d uuid; a uuid;
begin
  -- a transfer INTO a box below zero asks about the one it leaves, which holds enough: no question
  perform tests.ccp_direct(r, tests.ccp_draft(r, 'boxb', 30));
  perform tests.ccp_fund(r, 'box', 10);
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 10, jsonb_build_object('type', 'transfer', 'to_cash_account_id', r ->> 'boxb', 'category_account_id', null))));
  return next is(v ->> 'status', 'posted', 'ccp_07: money into a box below zero: not asked');
  -- an earlier date: judged by what is left now, whatever was there that day
  perform tests.ccp_fund(r, 'box', 100);
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 60, jsonb_build_object('voucher_date', greatest(tests.jv_today() - 5, date_trunc('year', tests.jv_today())::date)))));
  return next is(v ->> 'status', 'posted', 'ccp_07: dated before the money came, and enough now: not asked');
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 60, jsonb_build_object('voucher_date', greatest(tests.jv_today() - 5, date_trunc('year', tests.jv_today())::date)))));
  return next is(tests.ccp_figs(v), '[40, 60, -20]'::jsonb, 'ccp_07: ... and not enough now: asked');
  -- an entry over two boxes of two branches, one line back in: net, both named
  perform tests.as_user(o);
  d := (public.journal_save_draft(c, jsonb_build_object('branch_id', r ->> 'main', 'entry_date', tests.jv_today(), 'lines', jsonb_build_array(
    tests.jv_line(tests.rp_acc(c, '5222'), 'debit', 100), tests.jv_line(tests.rp_acc(c, '1111'), 'credit', 60), tests.jv_line(tests.rp_acc(c, '1111'), 'debit', 5),
    jsonb_build_object('account_id', (select account_id from public.cash_accounts where id = (r ->> 'boxb')::uuid), 'credit', 45, 'branch_id', r ->> 'b')))) ->> 'id')::uuid;
  perform tests.as_postgres();
  v := tests.ccp(r, 'user', 'journal_post', jsonb_build_object('entry_id', d));
  return next is((select jsonb_object_agg(e ->> 'cash_account_id', jsonb_build_array(e -> 'balance_before', e -> 'amount', e -> 'balance_after')) from jsonb_array_elements(v #> '{detail,errors}') e),
    jsonb_build_object(r ->> 'box', '[40, 55, -15]'::jsonb, r ->> 'boxb', '[-20, 45, -65]'::jsonb), 'ccp_07: an entry over two boxes: both, each its net');
  return next is(tests.ccp(r, 'user', 'journal_post', jsonb_build_object('entry_id', d), jsonb_set(tests.ccp_yes(v), '{accounts}', (tests.ccp_yes(v) -> 'accounts') - 1)) #> '{detail,errors}',
    jsonb_build_array(v #> '{detail,errors,1}'), 'ccp_07: a yes to one of them: asked of the other');
  v := tests.ccp(r, 'user', 'journal_post', jsonb_build_object('entry_id', d), tests.ccp_yes(v));
  return next is((select count(*)::int from audit.log where action = 'negative_cash_confirmed' and record_id = (v ->> 'id')::uuid), 2, 'ccp_07: both: posted, an audit row for each');
  -- a draft cancelled posts nothing
  d := tests.ccp_draft(r, 'box', 5);
  return next is(tests.ccp(r, 'user', 'voucher_cancel', jsonb_build_object('voucher_id', d, 'reason', 'x')) ->> 'status', 'cancelled', 'ccp_07: a draft voucher cancelled: no entry, no question');
end $$;

create or replace function tests.test_ccp_08_the_functions_inside_are_as_they_were()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('ccp08@x.test'); c uuid := (r ->> 'company')::uuid; d1 uuid; d2 uuid; v jsonb; w jsonb;
begin
  d1 := tests.ccp_draft(r, 'usdbox', 12.5); d2 := tests.ccp_draft(r, 'usdbox', 12.5);
  perform tests.as_user((r ->> 'user')::uuid);
  v := public.voucher_post(c, d1);
  perform tests.as_postgres();
  return next is(v ->> 'status', 'posted', 'ccp_08: called by itself (the app now in production): posted below zero, not refused');
  w := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d2));
  w := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d2), tests.ccp_yes(w));
  return next is((select array_agg(k order by k) from jsonb_object_keys(w) k), (select array_agg(k order by k) from jsonb_object_keys(v) k), 'ccp_08: ... the same answer, key for key');
  return next is((select jsonb_agg(to_jsonb(l) - 'id' - 'entry_id' - 'created_at' order by l.line_no) from public.journal_lines l where l.entry_id = (w ->> 'journal_entry_id')::uuid),
                 (select jsonb_agg(to_jsonb(l) - 'id' - 'entry_id' - 'created_at' order by l.line_no) from public.journal_lines l where l.entry_id = (v ->> 'journal_entry_id')::uuid),
                 'ccp_08: ... and the same lines');
end $$;

create or replace function tests.test_ccp_10_the_day()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ccp10@x.test'); c uuid := (r ->> 'company')::uuid; td date := tests.jv_today(); v jsonb; d uuid;
begin
  perform tests.ccp_years(c, td - 5, td + 3);
  -- 1,000 comes in in 3 days
  perform tests.set_claims((r ->> 'user')::uuid);
  perform private.post_journal(c, tests.tr_k(r, 'main'), td + 3, 'test', gen_random_uuid(), 'x', jsonb_build_array(
    jsonb_build_object('account_id', tests.rp_acc(c, '1111'), 'debit', 1000, 'currency', 'SDG'), jsonb_build_object('account_id', tests.rp_acc(c, '3111'), 'credit', 1000, 'currency', 'SDG')));
  perform tests.as_postgres();
  d := tests.ccp_draft(r, 'box', 50);
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d));
  return next is(tests.ccp_figs(v), '[0, 50, -50]'::jsonb, 'ccp_10: money that comes in 3 days does not cover a payment of today: asked, with today''s figures');
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 40, jsonb_build_object('voucher_date', td + 2))));
  return next is(tests.ccp_figs(v), '[0, 40, -40]'::jsonb, 'ccp_10: dated in 2 days, before the money is in: asked');
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 40, jsonb_build_object('voucher_date', td + 3))));
  return next is(v ->> 'status', 'posted', 'ccp_10: dated in 3 days, when it is in: not asked');
  -- today's money, and the cash screen
  perform tests.ccp_fund(r, 'box', 30);
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d));
  return next is(tests.ccp_figs(v), '[30, 50, -20]'::jsonb, 'ccp_10: 30 came in today: 30, 50, -20');
  perform tests.as_user((r ->> 'user')::uuid);
  return next is((select (x ->> 'closing')::numeric from jsonb_array_elements(public.report_cash_movement(c, '{}'::jsonb) -> 'rows') x where x ->> 'cash_account_id' = r ->> 'box'),
    30::numeric, 'ccp_10: ... and the cash report of today says 30');
  perform tests.as_postgres();
  d := tests.ccp_draft(r, 'box', 31, jsonb_build_object('voucher_date', greatest(td - 5, date_trunc('year', td)::date)));
  return next is(tests.ccp_figs(tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', d))), '[30, 31, -1]'::jsonb, 'ccp_10: dated back, before the 30 came: judged by what is in today');
end $$;

create or replace function tests.test_ccp_11_approvals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ccp11@x.test'); a uuid := tests.tr_k(r, 'a'); v jsonb; w jsonb; tok jsonb; args jsonb; k record;
begin
  update public.branches set settings = settings || '{"max_discount_pct": 10}'::jsonb where id = (r ->> 'main')::uuid;
  perform tests.sinv_price(r, 'a', 25);
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  perform tests.sinv_role(r, 'sales.return.approve', false);
  -- a sale of 44 with a discount of 12%, paid with 0.02 dollars (53): 9 pounds back out of an empty box; a return without an invoice, 25 in cash
  for k in select * from (values
      ('sales_invoice_post', 'sales.discount.approve', jsonb_build_object('invoice_id', tests.sinv_draft(r, 'mgr_u',
        tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":6}'::jsonb)), jsonb_build_array(tests.sinv_p('cash_usd', 0.02)))))),
      ('sales_return_post', 'sales.return.approve', jsonb_build_object('return', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', r ->> 'w',
        'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', r ->> 'box'))))))) z(act, perm, args) loop
    v := tests.ccp(r, 'mgr_u', k.act, k.args);
    return next is(v ->> 'code', 'APPROVAL_REQUIRED', 'ccp_11: ' || k.act || ': asks for an approval first, as by itself');
    tok := jsonb_build_object('token', tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', k.perm, v #> '{detail,context}'));
    args := k.args || jsonb_build_object('approval', tok);
    v := tests.ccp(r, 'mgr_u', k.act, args);
    return next is(v #>> '{detail,errors,0,code}', 'balance_negative', 'ccp_11: ' || k.act || ': approved: then the question of the box');
    w := tests.ccp(r, 'mgr_u', k.act, args, tests.ccp_yes(v));
    return next ok(w ->> 'number' is not null and not w ? 'code', 'ccp_11: ' || k.act || ': yes, with the same approval: posted');
  end loop;
end $$;

create or replace function tests.test_ccp_12_the_companys_day()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ccp12@x.test'); c uuid := (r ->> 'company')::uuid; utc date := (now() at time zone 'UTC')::date; tz text; td date; v jsonb;
begin
  -- the 14 hours of UTC from 10:00 are tomorrow in Kiritimati (+14); the hours before 11:00 are yesterday in Midway (-11)
  tz := case when extract(hour from now() at time zone 'UTC') >= 10 then 'Pacific/Kiritimati' else 'Pacific/Midway' end;
  update public.companies set timezone = tz where id = c;
  td := (now() at time zone tz)::date;
  return next is(abs(td - utc), 1, 'ccp_12: (it is ' || td || ' in ' || tz || ', and ' || utc || ' on the server)');
  perform tests.ccp_years(c, least(td, utc) - 1, greatest(td, utc) + 1);
  -- 100 comes in on the later of the two days; paid: 60, dated the earlier of them
  perform tests.set_claims((r ->> 'user')::uuid);
  perform private.post_journal(c, tests.tr_k(r, 'main'), greatest(td, utc), 'test', gen_random_uuid(), 'x', jsonb_build_array(
    jsonb_build_object('account_id', tests.rp_acc(c, '1111'), 'debit', 100, 'currency', 'SDG'), jsonb_build_object('account_id', tests.rp_acc(c, '3111'), 'credit', 100, 'currency', 'SDG')));
  perform tests.as_postgres();
  v := tests.ccp(r, 'user', 'voucher_post', jsonb_build_object('voucher_id', tests.ccp_draft(r, 'box', 60, jsonb_build_object('voucher_date', least(td, utc)))));
  if td > utc then
    return next is(v ->> 'status', 'posted', 'ccp_12: the money came in on the company''s today, which the server''s day has not reached: it counts, not asked');
  else
    return next is(tests.ccp_figs(v), '[0, 60, -60]'::jsonb, 'ccp_12: the money comes in on the company''s tomorrow, which is the server''s today: it does not count, asked');
  end if;
end $$;
