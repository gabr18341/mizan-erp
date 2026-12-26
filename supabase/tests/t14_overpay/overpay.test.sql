-- T014-3 (migration 20270128000001): paying a supplier more than he is owed needs an explicit yes, asked for by the database.
--   ovp_01 refused with the debt and the surplus by both ways; nothing is written and the request id is not used up
--   ovp_02 what is owed: openings, credit notes, returns and advances, named invoices, the payment's date, an earned discount, the payer's branches
--   ovp_03 the yes: exact, too small by now, more than needed, garbled; an advance on account needs none; where the money goes
--   ovp_04 the request id: a repeat with and without the yes is the same payment
--   ovp_05 currencies: a dollar box, pounds for a dollar supplier (the yes does not open it), dollars for a pound supplier
--   ovp_06 a voucher: refused directly whatever is sent, its yes in the args of cash_checked_post, together with the box below zero
--   ovp_07 a member who may not know the debt is asked every time and told no figure
--   ovp_08 a payment within the debt is what it was
--   ovp_09 a payer who sees one branch: what another branch's box has settled is not owed again (the company-wide net)
--   ovp_10 pounds for a dollar supplier: a named invoice is worth no more than the net dollars owed
--   ovp_11 whatever the debt is, a member who may not know it reads the same everywhere he can read his payment
-- Helpers: purchases_payments/payments.test.sql (tests.ppay_*), cash_negative/helpers.test.sql (tests.ccp, tests.ccp_yes).

-- the one error of a refused payment, or the whole answer
create or replace function tests.ovp_e(p jsonb)
returns jsonb language sql immutable as $$ select case when jsonb_array_length(p #> '{detail,errors}') = 1 then p #> '{detail,errors,0}' else p end $$;
create or replace function tests.ovp_ask(p_owed numeric, p_surplus numeric, p_cur text default 'SDG')
returns jsonb language sql immutable as $$
  select jsonb_build_object('field', 'amount', 'code', 'exceeds_owed', 'currency', p_cur, 'owed', p_owed, 'surplus', p_surplus) $$;
create or replace function tests.ovp_pl(r jsonb, p_sup uuid, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$ select jsonb_build_object('supplier_id', p_sup, 'cash_account_id', r ->> 'box', 'amount', p_amount) || p_extra $$;
-- a draft voucher that pays a supplier (the accounting way), as a user
create or replace function tests.ovp_draft(r jsonb, p_user text, p_sup uuid, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return (public.voucher_save_draft(tests.tr_k(r, 'company'), jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier',
            'party_id', p_sup, 'amount', p_amount) || p_extra) ->> 'id')::uuid;
end $$;
create or replace function tests.ovp_verr(r jsonb, p_user text, p_voucher uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.ovp_e(tests.inv_err(format('select public.voucher_post(%L, %L)', r ->> 'company', p_voucher)));
end $$;

create or replace function tests.test_ovp_01_refused()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp01@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); q uuid := gen_random_uuid(); d uuid; n int; j int;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  perform tests.as_postgres();
  select count(*) into n from public.vouchers where company_id = c; select count(*) into j from public.journal_entries where company_id = c;
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 9000, jsonb_build_object('request_id', q)))), tests.ovp_ask(1000, 8000), '9,000 on a debt of 1,000: refused, 8,000 too much');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 1000.01))), tests.ovp_ask(1000, 0.01), 'one hundredth too much');
  perform tests.as_postgres();
  return next is(((select count(*)::int from public.vouchers where company_id = c), (select count(*)::int from public.journal_entries where company_id = c), tests.ppay_bal(c, s)), (n, j, 1000::numeric), 'nothing was written');
  d := tests.ovp_draft(r, 'acc_u', s, 9000);
  return next is(tests.ovp_verr(r, 'acc_u', d), tests.ovp_ask(1000, 8000), 'a voucher is refused with the same words');
  perform tests.as_postgres();
  return next is((select status from public.vouchers where id = d), 'draft', '... and stays a draft');
  return next is(tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 1000, jsonb_build_object('request_id', q))) ->> 'unallocated', '0.0000', 'the refused request id pays the right amount');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 5))), tests.ovp_ask(0, 5), 'nothing owed any more: every pound is a surplus');
  return query select * from tests.ppay_ties(c, 'ovp_01: ');
end $$;

create or replace function tests.test_ovp_02_owed()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp02@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); s2 uuid := tests.ppay_sup(r, 'مورد ب'); i jsonb; i2 jsonb; ib jsonb; p jsonb; td date := (r ->> 'today')::date;
begin
  perform tests.dd_cover(c, td - 60);
  i := tests.ppay_inv(r, s, 10, 100);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main', 'lines', '[{"amount": 700}]'::jsonb));
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 5000))), tests.ovp_ask(1700, 3300), 'an invoice of 1,000 and an opening of 700');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', i ->> 'id', 'amount', 300), gen_random_uuid());
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 5000))), tests.ovp_ask(1400, 3600), '... less a credit note of 300');
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 200, '{"allocations": []}'));
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 5000))), tests.ovp_ask(1200, 3800), '... less an advance of 200');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 1150, '{"discount_earned": 60}'))), tests.ovp_ask(1200, 10), 'an earned discount settles too: 1,150 + 60 on 1,200');
  -- named invoices: the rest pays his other debts
  i2 := tests.ppay_inv(r, s, 5, 100);
  p := tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 1000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i2 ->> 'id', 'amount', 500)))));
  return next is((p ->> 'unallocated', tests.ppay_bal(c, s)), ('500.0000'::text, 700::numeric), 'one invoice named, more owed than paid: not asked');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 701))), tests.ovp_ask(700, 1), '... and 700 is what is left');
  -- a payment dated before the invoice: judged by today's debt
  return next ok(tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 700, jsonb_build_object('payment_date', td - 5))) ? 'number', 'dated five days back: not asked');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 1, jsonb_build_object('payment_date', td - 5)))), tests.ovp_ask(0, 1), '... and nothing is left then');
  -- branches: B's invoice paid from the main box is not paid again by who sees B alone
  ib := tests.ppay_inv(r, s2, 10, 100, '{}', 'wb');
  return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s2, 1100, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(1000, 100), 'B sees its own debt');
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s2, 1000));
  return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s2, 1000, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(0, 1000), 'paid from the main box: B is asked before it pays it twice');
  perform tests.ppay_inv(r, s2, 4, 100);
  return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s2, 400, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(0, 400), 'a debt of the main branch is not told to B');
  return query select * from tests.ppay_ties(c, 'ovp_02: ');
end $$;

create or replace function tests.test_ovp_03_the_yes()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp03@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); s2 uuid := tests.ppay_sup(r, 'مورد ب'); s3 uuid; p jsonb; x text;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 9000, '{"confirm_surplus": 7999.99}'))), tests.ovp_ask(1000, 8000), 'a yes to less than the surplus of now: asked again');
  foreach x in array array['true', '"8000"', '-1', '0.001', '[]'] loop
    return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 9000, jsonb_build_object('confirm_surplus', x::jsonb)))), '{"field":"confirm_surplus","code":"invalid"}', 'not a yes: ' || x);
  end loop;
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 9000, '{"confirm_surplus": null}'))), tests.ovp_ask(1000, 8000), 'null: as if not sent');
  p := tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 9000, '{"confirm_surplus": 8000}'));
  return next is((p ->> 'unallocated', tests.ppay_bal(c, s)), ('8000.0000'::text, -8000::numeric), 'a yes to 8,000: posted, 8,000 on his account');
  return next is(tests.ppay_lines(c, (p ->> 'id')::uuid), '2111:D:9000.00 1111:C:9000.00', 'the same entry as before: nothing on 1153');
  return next is((select l.new_data - 'entry_id' from audit.log l where l.record_id = (p ->> 'id')::uuid and l.action = 'post'),
    '{"type": "payment", "amount": 9000, "currency": "SDG", "exchange_rate": 1, "fx_diff_base": 0, "discount_amount": 0, "surplus_confirmed": true}'::jsonb, 'the log says that he confirmed it, not how much it was');
  perform tests.ppay_inv(r, s, 90, 100);
  return next is(tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 1500, '{"confirm_surplus": 8000}')) ->> 'number' is not null, true, 'a yes to more than the surplus covers it (9,000 bought, 8,000 in advance, 1,500 paid)');
  -- up to its figure: owed 1,000, paid 1,200.50
  s3 := tests.ppay_sup(r, 'مورد ج'); perform tests.ppay_inv(r, s3, 10, 100);
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s3, 1200.50, '{"confirm_surplus": 200.49}'))), tests.ovp_ask(1000, 200.50), 'a hundredth less than the surplus of 200.50: asked again');
  p := tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s3, 1200.50, '{"confirm_surplus": 200.51}'));
  return next is((p ->> 'unallocated', tests.ppay_bal(c, s3)), ('200.5000'::text, -200.50::numeric), 'a hundredth more: accepted, and 200.50 is what stays on his account');
  -- an advance on his account
  p := tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s2, 400, '{"allocations": []}'));
  return next is((p ->> 'unallocated', tests.ppay_bal(c, s2)), ('400.0000'::text, -400::numeric), 'allocations []: the yes itself');
  return next is(current_setting('mizan.supplier_surplus', true), '', 'the yes does not outlive its payment');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s2, 1))), tests.ovp_ask(0, 1), '... the next one is asked');
  return query select * from tests.ppay_ties(c, 'ovp_03: ');
end $$;

create or replace function tests.test_ovp_04_request_id()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp04@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); b jsonb; p jsonb; x jsonb;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  b := tests.ovp_pl(r, s, 9000, jsonb_build_object('request_id', gen_random_uuid()));
  p := tests.ppay_pay(r, 'acc_u', b || '{"confirm_surplus": 8000}');
  foreach x in array array['{}', '{"confirm_surplus": 8000}', '{"confirm_surplus": 1}']::jsonb[] loop
    return next is((tests.ppay_pay(r, 'acc_u', b || x)) - 'warnings', (p - 'warnings') || '{"replayed": true}', 'sent again with ' || x::text || ': the same payment');
  end loop;
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', b || '{"amount": 9001, "confirm_surplus": 8001}')), '{"field":"request_id","code":"conflict"}', 'another amount under the id: conflict');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.vouchers where company_id = c and party_id = s), 1, 'one payment');
end $$;

create or replace function tests.test_ovp_05_currencies()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp05@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'دولار', 'USD'); sp uuid := tests.ppay_sup(r, 'جنيه'); i jsonb; e jsonb; d uuid;
begin
  i := tests.ppay_inv(r, s, 1, 100);   -- 100 USD; the rate is 2,650
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 150, jsonb_build_object('cash_account_id', r ->> 'usdbox')))), tests.ovp_ask(100, 50, 'USD'), 'a dollar box: the figures are dollars');
  e := tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 300000, '{"confirm_surplus": 300000}')));
  return next is((e ->> 'code', (e ->> 'expected')::numeric), ('not_fully_allocated'::text, 265000::numeric), 'pounds for a dollar supplier: the yes does not open that rule');
  -- the voucher way: pounds settle only the dollar invoices they name
  d := tests.ovp_draft(r, 'acc_u', s, 270000, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 100))));
  return next is(tests.ovp_verr(r, 'acc_u', d), tests.ovp_ask(265000, 5000, 'USD') || '{"currency":"SDG"}', 'a voucher in pounds: 100 USD are 265,000 pounds, 5,000 too many');
  -- dollars for a pound supplier
  perform tests.ppay_inv(r, sp, 10, 1000);
  d := tests.ovp_draft(r, 'acc_u', sp, 4, jsonb_build_object('cash_account_id', r ->> 'usdbox'));
  return next is(tests.ovp_verr(r, 'acc_u', d), tests.ovp_ask(10000, 600), 'a voucher of 4 USD (10,600 pounds) on a debt of 10,000 pounds');
  return next is(tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 150, jsonb_build_object('cash_account_id', r ->> 'usdbox', 'confirm_surplus', 50))) ->> 'unallocated', '50.0000', '50 dollars in advance, after a yes');
end $$;

create or replace function tests.test_ovp_06_voucher()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp06@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); d uuid; a jsonb; v jsonb; x text;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  d := tests.ovp_draft(r, 'acc_u', s, 9000);
  a := jsonb_build_object('voucher_id', d);
  return next is(tests.ovp_e(tests.ccp(r, 'acc_u', 'voucher_post', a)), tests.ovp_ask(1000, 8000), 'through cash_checked_post: the same refusal, before the box is looked at');
  foreach x in array array['true', '"8000"', '-1'] loop
    return next is(tests.ovp_e(tests.ccp(r, 'acc_u', 'voucher_post', a || jsonb_build_object('confirm_surplus', x::jsonb))), '{"field":"confirm_surplus","code":"invalid"}', 'not a yes: ' || x);
  end loop;
  return next is(tests.ovp_e(tests.ccp(r, 'acc_u', 'voucher_cancel', a || '{"reason":"x","confirm_surplus":1}')), '{"field":"confirm_surplus","code":"unknown"}', 'it belongs to voucher_post alone');
  -- both questions: the surplus first, then the box
  v := tests.ccp(r, 'acc_u', 'voucher_post', a || '{"confirm_surplus": 8000}');
  return next is(tests.ovp_e(v) ->> 'code', 'balance_negative', 'yes to the surplus: the box is asked about next');
  return next is(tests.ovp_verr(r, 'acc_u', d), tests.ovp_ask(1000, 8000), 'a direct voucher_post after it is still refused');
  v := tests.ccp(r, 'acc_u', 'voucher_post', a || '{"confirm_surplus": 8000}', tests.ccp_yes(v));
  return next is((v ->> 'status', tests.ppay_bal(c, s)), ('posted'::text, -8000::numeric), 'both: posted, 8,000 on his account');
  return next is(tests.ovp_verr(r, 'acc_u', tests.ovp_draft(r, 'acc_u', s, 1)), tests.ovp_ask(0, 1), 'the yes does not outlive its voucher');
  -- a payment that names no supplier is not asked
  d := tests.ovp_draft(r, 'acc_u', null, 5, jsonb_build_object('party_type', null, 'party_id', null, 'counter_account_id', (select id from public.accounts where company_id = c and code = '4213')));
  perform public.voucher_post(c, d);
  return next is((select status from public.vouchers where id = d), 'posted', 'a voucher to an account: as before');
  return query select * from tests.ppay_ties(c, 'ovp_06: ');
end $$;

create or replace function tests.test_ovp_07_no_figures()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp07@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); d uuid; v_perm text; q jsonb := '{"field":"amount","code":"surplus_unconfirmed"}'; amt numeric;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  foreach v_perm in array array['inventory.cost.view', 'purchases.payment.post'] loop
    perform tests.as_postgres();
    delete from public.company_role_overrides where company_id = c;
    insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', v_perm, false);
    foreach amt in array array[1, 100, 100000] loop
      return next is(tests.ovp_verr(r, 'acc_u', tests.ovp_draft(r, 'acc_u', s, amt)), q, format('without %s: %s is asked about, no figure', v_perm, amt));
    end loop;
    d := tests.ovp_draft(r, 'acc_u', s, 100);
    return next is(tests.ovp_e(tests.ccp(r, 'acc_u', 'voucher_post', jsonb_build_object('voucher_id', d))), q, '... through cash_checked_post too');
  end loop;
  perform tests.as_postgres();
  -- any yes will do: a refusal that depended on it would tell the debt (the box is asked about after it, or it is posted)
  return next ok((tests.ovp_e(tests.ccp(r, 'acc_u', 'voucher_post', jsonb_build_object('voucher_id', tests.ovp_draft(r, 'acc_u', s, 100000), 'confirm_surplus', 0))) ->> 'code') is distinct from 'surplus_unconfirmed', 'a yes of 0 to 100,000 is taken as a yes');
end $$;

create or replace function tests.test_ovp_08_within_the_debt()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp08@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد'); p jsonb; d uuid;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  p := tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 400));
  return next is((p ->> 'unallocated', p -> 'warnings', tests.ppay_bal(c, s)), ('0.0000'::text, '[]'::jsonb, 600::numeric), '400 of 1,000: not asked');
  return next is((select l.new_data ? 'surplus_confirmed' from audit.log l where l.record_id = (p ->> 'id')::uuid and l.action = 'post'), false, '... and no yes in the log');
  d := tests.ovp_draft(r, 'acc_u', s, 600);
  perform public.voucher_post(c, d);
  return next is(tests.ppay_bal(c, s), 0::numeric, 'a voucher for the exact rest: not asked');
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 10, '{"allocations": []}'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next ok(public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc', 'cash_account_id', r ->> 'box', 'amount', 50)) ? 'number', 'a customer''s receipt is not judged');
  return query select * from tests.ppay_ties(c, 'ovp_08: ');
end $$;

create or replace function tests.test_ovp_09_other_branches()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp09@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; i jsonb; k int; ln uuid;
begin
  -- B's opening of 700, paid from the main box: on account, then naming the opening's line
  for k in 1 .. 2 loop
    s := tests.ppay_sup(r, 'افتتاحي ' || k);
    perform public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'b', 'lines', '[{"amount": 700}]'::jsonb));
    perform tests.as_postgres();
    select l.id into ln from public.journal_lines l where l.company_id = c and l.party_id = s and l.credit = 700;
    return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s, 701, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(700, 1), k || ': before it is paid, 700 is owed');
    perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 700, case k when 1 then '{}' else jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', ln, 'amount', 700))) end));
    return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s, 700, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(0, 700), k || ': paid from the main box, B is asked before it pays it twice');
    return next is(tests.ovp_verr(r, 'accb_u', tests.ovp_draft(r, 'accb_u', s, 700, jsonb_build_object('cash_account_id', r ->> 'boxb'))), tests.ovp_ask(0, 700), k || ': ... by a voucher too');
    return next is(tests.ppay_bal(c, s), 0::numeric, k || ': nothing is owed and nothing was paid twice');
  end loop;
  -- B's invoice of 1,000, covered by a payment on account from the main box
  s := tests.ppay_sup(r, 'مقدّم'); perform tests.ppay_inv(r, s, 10, 100, '{}', 'wb');
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 1000, '{"allocations": []}'));
  return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s, 1000, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(0, 1000), 'an invoice covered by an advance of the main box');
  -- B's invoice of 1,000 less 300 returned, 400 of it paid from the main box: 300 are owed
  s := tests.ppay_sup(r, 'مرتجع'); i := tests.ppay_inv(r, s, 10, 100, '{}', 'wb');
  perform public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', i ->> 'id', 'amount', 300), gen_random_uuid());
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 400, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 400)))));
  return next is(tests.ovp_e(tests.ppay_err(r, 'accb_u', tests.ovp_pl(r, s, 600, jsonb_build_object('cash_account_id', r ->> 'boxb')))), tests.ovp_ask(300, 300), 'an invoice returned in part and paid in part: 600 is 300 too much');
  return next is((tests.ppay_pay(r, 'accb_u', tests.ovp_pl(r, s, 300, jsonb_build_object('cash_account_id', r ->> 'boxb'))) ->> 'unallocated', tests.ppay_bal(c, s)), ('0.0000'::text, 0::numeric), '... and 300 is paid without a question');
  return query select * from tests.ppay_ties(c, 'ovp_09: ');
end $$;

create or replace function tests.test_ovp_10_net_dollars()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp10@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; i jsonb; a jsonb; p jsonb;
begin
  -- the rate is 2,650; an invoice of 100 USD with 100 USD in advance: open to be named, and nothing owed
  s := tests.ppay_sup(r, 'دولار أ', 'USD'); i := tests.ppay_inv(r, s, 1, 100);
  a := jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 100)));
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 100, jsonb_build_object('cash_account_id', r ->> 'usdbox', 'allocations', '[]'::jsonb)));
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 265000, a))), tests.ovp_ask(0, 265000), '100 USD named, 100 USD in advance: all of the 265,000 pounds is a surplus');
  return next is(tests.ovp_verr(r, 'acc_u', tests.ovp_draft(r, 'acc_u', s, 265000, a)), tests.ovp_ask(0, 265000), '... by a voucher too');
  return next is(tests.ppay_bal(c, s), 0::numeric, '... and nothing was paid');
  -- an invoice of 100 USD less a credit note of 30: 70 USD, 185,500 pounds
  s := tests.ppay_sup(r, 'دولار ب', 'USD'); i := tests.ppay_inv(r, s, 1, 100);
  perform public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', i ->> 'id', 'amount', 30), gen_random_uuid());
  a := jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 100)));
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 265000, a))), tests.ovp_ask(185500, 79500), '100 USD named on a net debt of 70: 79,500 pounds too much');
  p := tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 265000, a || '{"confirm_surplus": 79500}'));
  return next is((p ->> 'unallocated', tests.ppay_bal(c, s)), ('0.0000'::text, -30::numeric), 'after a yes: posted as named, 30 USD on his account');
  -- the net dollars exactly, and a part of them
  s := tests.ppay_sup(r, 'دولار ج', 'USD'); i := tests.ppay_inv(r, s, 1, 100);
  perform public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', i ->> 'id', 'amount', 30), gen_random_uuid());
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 53000));
  return next is(tests.ppay_bal(c, s), 50::numeric, '20 of the 70 USD: not asked');
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 132500));
  return next is(tests.ppay_bal(c, s), 0::numeric, 'the other 50: not asked');
  -- pounds settle dollars to four decimals, a yes has two: the form rounds it up
  s := tests.ppay_sup(r, 'دولار د', 'USD'); perform tests.ppay_inv(r, s, 1, 100);
  perform tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 99993.25));
  a := jsonb_build_object('cash_account_id', r ->> 'usdbox');
  return next is(tests.ovp_e(tests.ppay_err(r, 'acc_u', tests.ovp_pl(r, s, 100, a || '{"confirm_surplus": 37.73}'))), tests.ovp_ask(62.2667, 37.7333, 'USD'), '99,993.25 pounds settled 37.7333 USD: 37.73 does not cover the surplus');
  return next is(tests.ppay_pay(r, 'acc_u', tests.ovp_pl(r, s, 100, a || '{"confirm_surplus": 37.74}')) ->> 'unallocated', '37.7333', '... 37.74 does');
  return query select * from tests.ppay_ties(c, 'ovp_10: ');
end $$;

-- the general ledger of the suppliers' account, as the user of the moment
create or replace function tests.ovp_gl(r jsonb)
returns jsonb language sql as $$
  select public.report_general_ledger(tests.tr_k(r, 'company'), jsonb_build_object('account_id', (select id from public.accounts where company_id = tests.tr_k(r, 'company') and code = '2111'),
           'from', (r ->> 'today')::date - 30, 'to', r ->> 'today')) $$;

create or replace function tests.test_ovp_11_nothing_to_read()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('ovp11@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; d uuid; v_seen text[] := '{}'; v_all text; v_debt int; x jsonb;
begin
  perform tests.ccp_fund(r, 'box', 50000);
  perform tests.as_postgres();
  -- cash.vouchers.post and audit.view, without inventory.cost.view
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'inventory.cost.view', false), (c, 'accountant', 'audit.view', true);
  foreach v_debt in array array[1000, 20000] loop      -- 9,000 is 8,000 too much for the one and within the debt of the other
    s := tests.ppay_sup(r, 'مورد'); perform tests.ppay_inv(r, s, v_debt / 100, 100);
    d := tests.ovp_draft(r, 'acc_u', s, 9000);
    v_all := tests.ovp_verr(r, 'acc_u', d)::text;
    x := tests.ccp(r, 'acc_u', 'voucher_post', jsonb_build_object('voucher_id', d, 'confirm_surplus', 0));
    return next is(x ->> 'status', 'posted', format('owed %s: 9,000 posted after his yes', v_debt));
    v_all := v_all || x::text;
    perform tests.as_user(tests.tr_k(r, 'acc_u'));
    x := public.audit_log_list(c, jsonb_build_object('record_id', d));
    return next is((select (e -> 'new_data') - 'entry_id' from jsonb_array_elements(x -> 'items') e where e ->> 'action' = 'post'),
      '{"type": "payment", "amount": 9000, "currency": "SDG", "exchange_rate": 1, "fx_diff_base": 0, "discount_amount": 0, "surplus_confirmed": true}'::jsonb, format('owed %s: the row of the log holds no debt', v_debt));
    v_all := v_all || (x -> 'items')::text
             || (select jsonb_agg(e - 'balance')::text from jsonb_array_elements(tests.ovp_gl(r) -> 'rows') e where e ->> 'party_id' = s::text);
    perform set_config('role', 'authenticated', true);
    v_all := v_all || (select jsonb_agg(to_jsonb(v))::text from public.vouchers v where v.id = d) || (select count(*)::text from public.voucher_allocations a where a.voucher_id = d)
             || (select jsonb_agg(to_jsonb(l) order by l.line_no)::text from public.journal_lines l where l.company_id = c and l.party_id = s)
             || (select jsonb_agg(to_jsonb(e))::text from public.journal_entries e where e.company_id = c and e.source_id = d);
    perform tests.as_postgres();
    -- ids, numbers, codes and instants are of the document, not of the debt
    v_seen := v_seen || regexp_replace(v_all, '[0-9a-f]{8}-[0-9a-f-]{27}|[A-Z]+-MAIN-[0-9]+|S[0-9]{5}|[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.+-]+|"id": [0-9]+', '#', 'g');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  return next is((tests.ovp_gl(r) -> 'totals') - 'opening', '{"debit": 18000, "credit": 0, "closing": -18000}'::jsonb, 'the ledger of the suppliers'' account adds up his two payments and no invoice');
  return next is(v_seen[1], v_seen[2], 'his refusal, the answer, the log, the voucher, its entry and the ledger read the same whatever is owed');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  return next is(tests.inv_err(format('select public.supplier_statement(%L, %L, %L, %L)', c, s, (r ->> 'today')::date - 30, r ->> 'today')) ->> 'code', 'INSUFFICIENT_PERMISSION', 'the statement is closed to him');
  return next is(tests.inv_err(format('select public.report_ap_aging(%L, ''{}'')', c)) ->> 'code', 'INSUFFICIENT_PERMISSION', '... the aging');
  return next is(tests.inv_err(format('select public.report_trial_balance(%L, %L)', c, jsonb_build_object('from', (r ->> 'today')::date - 30, 'to', r ->> 'today'))) ->> 'code', 'INSUFFICIENT_PERMISSION', '... and the trial balance');
end $$;
