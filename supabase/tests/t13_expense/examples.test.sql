-- T013 PR 4b: the worked examples of the brief (§4), balances from the ledger.
--   exa_01 note #000404 from the window      exa_02 a bill with tax      exa_03 in dollars      exa_04 paid from the dollar box      exa_05 a dollar bill paid
--   exa_06 an invoice and a bill in one payment      exa_07 two branches      exa_08 a payer of one branch      (9, 10, 11: t13_expense_due)
create or replace function tests.test_exa_01_note_404()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid; b uuid; v uuid; p jsonb; q jsonb; e3 jsonb; e4 jsonb; d jsonb; f text;
begin
  a := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'EXA'); b := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'EXB');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 100, 50), tests.pin_l(b, 50, 200))); perform tests.lat_note(r, v, '[[1, 100], [2, 50]]');
  -- paid from the bank, which holds nothing: the box's question, then his yes, one voucher
  p := tests.exp_pl(r, '5123', 639.40, tests.exp_box(r, 'bank')); f := tests.exp_print(r);
  q := tests.dst_call(r, 'user', format('select public.cash_checked_post(%L, ''import_expense_post'', %L::jsonb)', c, jsonb_build_object('expense', p)));
  return next is((q #>> '{detail,errors,0,code}', (q #>> '{detail,errors,0,balance_after}')::numeric, tests.exp_print(r) = f), ('balance_negative'::text, -639.40, true), 'a bank that goes below zero asks first, and nothing is written');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e3 := public.cash_checked_post(c, 'import_expense_post', jsonb_build_object('expense', p), jsonb_build_object('confirm_negative_cash', true, 'accounts', jsonb_build_array(jsonb_build_object('cash_account_id', r ->> 'bank', 'balance_after', -639.40)))); perform tests.as_postgres();
  return next is(tests.exp_e(e3), '5123:639.40:0.00,1123:0.00:639.40', 'clearance, from the bank');
  return next ok(e3 #>> '{document,type}' = 'voucher' and e3 #>> '{document,number}' like 'EXP-%' and e3 #>> '{document,status}' = 'posted' and not e3 ? 'owed' and not e3 ? 'due_date', 'an expense voucher: ' || (e3 #>> '{document,number}'));
  e4 := tests.exp_new(r, '5126', 16.32, tests.exp_to(r, tests.tr_k(r, 's1')));
  return next is(tests.exp_e(e4), '5126:16.32:0.00,2111:0.00:16.32', 'transport, owed');
  return next ok(e4 #>> '{document,type}' = 'purchase_expense' and e4 #>> '{document,number}' like 'IEX-%-000001', 'a bill: ' || (e4 #>> '{document,number}'));
  d := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 2852.25), null, 'quantity'), jsonb_build_array(tests.dst_exp(r, '5125', 12968.34), null, 'quantity'), jsonb_build_array(e3 -> 'journal_line_id', null, 'value'), jsonb_build_array(e4 -> 'journal_line_id', null, 'quantity'))));
  return next is(tests.dst_e((d ->> 'id')::uuid), '1141:16476.31:0.00,5121:0.00:2852.25,5123:0.00:639.40,5125:0.00:12968.34,5126:0.00:16.32', 'the distribution');
  return next is((select string_agg(trim_scale(stock_value_base) || ' ' || trim_scale(avg_cost_base), ', ' order by item_id = b) from public.item_costs where item_id in (a, b)), '15771.07 157.7107, 15705.24 314.1048', 'the goods');
  return next is((tests.dst_bal(r, '5121'), tests.dst_bal(r, '5123'), tests.dst_bal(r, '5125'), tests.dst_bal(r, '5126'), tests.exp_ledger(r, tests.tr_k(r, 's1'))), (0::numeric, 0::numeric, 0::numeric, 0::numeric, (select '0 USD, ' || trim_scale(total + 16.32) || ' SDG' from public.purchase_invoices where id = v)), 'the four accounts are empty; the distribution does not touch the supplier');
  return next is(tests.exp_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_exa_02_with_tax()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa02@x.test'); s uuid := tests.exp_sup(r, 'وكيل التخليص'); v uuid := tests.dsr_ship(r, 9); o date := tests.dd_today() - 3; t date := tests.dd_today(); b jsonb; d uuid; x jsonb; f text;
begin
  b := tests.exp_new(r, '5123', 1000, tests.exp_to(r, s), jsonb_build_object('tax_amount', 170, 'expense_date', o, 'description', 'تخليص الحاوية', 'reference', 'AG-77'));
  return next is(tests.exp_e(b), '5123:1000.00:0.00,1154:170.00:0.00,2111:0.00:1170.00', 'the service, its tax, the agent');
  return next is(b - 'document' - 'entry_id' - 'journal_line_id', jsonb_build_object('date', o, 'currency', 'SDG', 'exchange_rate', 1, 'amount', 1000.00, 'tax', 170.00, 'owed', 1170.00, 'due_date', null, 'warnings', '[]'::jsonb), 'the answer');
  return next is((select (e.description, l.memo) from public.journal_entries e join public.journal_lines l on l.entry_id = e.id and l.debit = 1000 where e.id = (b ->> 'entry_id')::uuid), ('فاتورة مصروف ' || (b #>> '{document,number}') || ' - AG-77', 'تخليص الحاوية'::text), 'the text of its entry, as an invoice''s; its words on its own line');
  x := tests.dst_rep(r) #> '{rows,0}';
  return next is((x ->> 'remaining', x ->> 'tax', x ->> 'source_type', x ->> 'source_id', tests.dst_tot(tests.dst_rep(r))), ('1000'::text, '170'::text, 'purchase_expense'::text, b #>> '{document,id}', '1000 0 1000'::text), 'the picker offers it without its tax');
  return next is(tests.exp_tax(r, o, o), '170 1000', 'the tax report of its day');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(b -> 'journal_line_id', null, 'value')));
  return next is((tests.dst_e(d), tests.dst_bal(r, '1154')), ('1141:1000.00:0.00,5123:0.00:1000.00'::text, 170::numeric), 'distributed: its tax stays where it is');
  f := tests.exp_print(r); x := tests.exp_cerr(r, tests.exp_id(b));
  return next is((tests.lat_errs(x), x #>> '{detail,errors,0,numbers,0}', tests.exp_print(r) = f), ('VALIDATION_FAILED lines/distributed'::text, (select number from private.expense_distributions where id = d), true), 'it is not cancelled under its distribution');
  return next is(tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''x'')', r ->> 'company', b ->> 'entry_id')) #>> '{detail,errors,0,code}', 'not_reversible', 'nor its entry by hand');
  perform tests.dst_cancel(r, d); x := tests.exp_cancel(r, tests.exp_id(b));
  return next is((x ->> 'number', x ->> 'status', tests.clm_entry((x ->> 'reversal_entry_id')::uuid)), (b #>> '{document,number}', 'cancelled'::text, '5123:0.00:1000.00,1154:0.00:170.00,2111:1170.00:0.00'::text), 'the distribution cancelled, then the bill: its mirror');
  return next is((tests.exp_tax(r, o, o), tests.exp_tax(r, t, t), tests.exp_tax(r, o, t), tests.exp_ledger(r, s), tests.exp_list(r, s)), ('170 1000'::text, '-170 -1000'::text, '0 0'::text, '0 USD, 0 SDG'::text, ''::text), 'its month does not move; the day of the cancel counts it back; he is owed nothing');
  return next is(tests.lat_errs(tests.exp_err(r, tests.exp_pl(r, '5121', 1000, tests.exp_to(r, s), '{"tax_amount": 170}'))), 'VALIDATION_FAILED tax_amount/not_for_customs', 'customs: no service tax');
  return next is((tests.exp_new(r, '5121', 1000, tests.exp_to(r, s)) ->> 'tax')::numeric, 0::numeric, '... a bill without one is right');
  return next is(tests.exp_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_exa_03_dollars()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa03@x.test'); s uuid := tests.exp_sup(r, 'وكيل دبي', 'USD'); b jsonb;
begin
  perform tests.exp_rate(r, 2500.55, 9);
  b := tests.exp_new(r, '5123', 998.77, tests.exp_to(r, s), jsonb_build_object('tax_amount', 169.79, 'expense_date', tests.dd_today() - 5));
  return next is(tests.exp_e(b), '5123:2497474.33:0.00,1154:424568.38:0.00,2111:0.00:2922042.71:USD 1168.56', 'the cost is what his line leaves after the tax; nothing on the rounding account');
  return next is((b ->> 'exchange_rate', b ->> 'amount', b ->> 'tax', b ->> 'owed'), ('2500.55'::text, '2497474.33'::text, '424568.38'::text, '1168.56'::text), 'the day''s rate, and the figures');
  return next is((select string_agg(coalesce(memo, '-'), ', ' order by line_no) from public.journal_lines where entry_id = (b ->> 'entry_id')::uuid), '998.77 USD, -, -', 'the dollars on the line of the expense alone');
  return next is(tests.exp_tax(r, tests.dd_today() - 5, tests.dd_today()), '424568.38 2497474.33', 'the tax report in pounds');
end $$;

create or replace function tests.test_exa_04_the_dollar_box()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa04@x.test'); c uuid := tests.tr_k(r, 'company'); b jsonb; w uuid; o date := tests.dd_today() - 20;
begin
  perform tests.exp_rate(r, 2500.55, 25);
  b := tests.exp_new(r, '5122', 600, tests.exp_box(r, 'usdbox'), jsonb_build_object('expense_date', o));
  return next is((tests.exp_e(b), b ->> 'exchange_rate', b ->> 'date'), ('5122:1500330.00:0.00:USD 600.00,1114:0.00:1500330.00:USD 600.00'::text, '2500.55'::text, o::text), 'recorded twenty days late: the rate of its day');
  b := tests.exp_new(r, '5122', 600, tests.exp_box(r, 'usdbox'), jsonb_build_object('expense_date', o, 'exchange_rate', 2580.50));
  return next is((tests.exp_e(b), (select trim_scale(exchange_rate) from public.vouchers where id = tests.exp_id(b))), ('5122:1548300.00:0.00:USD 600.00,1114:0.00:1548300.00:USD 600.00'::text, 2580.5), 'his own rate');
  perform tests.as_user(tests.tr_k(r, 'user'));
  w := (public.voucher_save_draft(c, jsonb_build_object('type', 'expense', 'cash_account_id', r ->> 'usdbox', 'amount', 1, 'category_account_id', tests.dst_acc(r, '5122'))) ->> 'id')::uuid; perform public.voucher_post(c, w); perform tests.as_postgres();
  return next is((select trim_scale(exchange_rate) from public.vouchers where id = w), 2650::numeric, 'a plain voucher right after it: today''s rate again');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_exa_05_a_dollar_bill_paid()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa05@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; b jsonb; p jsonb; o date := tests.dd_today() - 5; z uuid;
begin
  perform tests.exp_rate(r, 2550, 9); perform tests.exp_rate(r, 2600);
  s := tests.exp_sup(r, 'شاحن أ', 'USD'); b := tests.exp_new(r, '5122', 600, tests.exp_to(r, s), jsonb_build_object('expense_date', o));
  return next is(tests.exp_e(b), '5122:1530000.00:0.00,2111:0.00:1530000.00:USD 600.00', 'the bill');
  p := tests.exp_pay(r, s, 600, 'usdbox');
  return next is((tests.clm_entry((p ->> 'journal_entry_id')::uuid), tests.exp_named(p), tests.exp_ledger(r, s), tests.exp_list(r, s)),
    ('2111:1560000.00:0.00:USD 600.00,5511:30000.00:0.00,1114:0.00:1560000.00:USD 600.00,2111:0.00:30000.00'::text, (b #>> '{document,number}') || ':600 on account:0', '0 USD, 0 SDG'::text, ''::text), 'from dollars, by itself: the loss of the rate is booked, nothing is left');
  return next is((select (detail, code) from (select tests.exp_cerr(r, tests.exp_id(b)) as x) q cross join lateral (select x ->> 'code' as code, x -> 'detail' as detail) y), ('{"reason": "has_settlements", "document_type": "supplier_credit"}'::jsonb, 'IN_USE'::text), 'a bill paid is not cancelled');
  s := tests.exp_sup(r, 'شاحن ب', 'USD'); perform tests.exp_new(r, '5122', 600, tests.exp_to(r, s), jsonb_build_object('expense_date', o));
  return next is(tests.exp_perr(r, s, 1600000) #> '{detail,errors,0}', '{"field": "amount", "code": "not_fully_allocated", "expected": 1560000.00, "rule": "invoices_only"}'::jsonb, 'from pounds, more than it is: the whole is said');
  return next is(tests.exp_perr(r, s, 1560000, 'box', null, jsonb_build_object('payment_date', o - 1)) #> '{detail,errors,0}', '{"field": "amount", "code": "not_fully_allocated", "expected": 0, "rule": "invoices_only"}'::jsonb, 'dated before the bill: never «an opening balance»');
  p := tests.exp_pay(r, s, 1560000);
  return next is((tests.clm_entry((p ->> 'journal_entry_id')::uuid), tests.exp_ledger(r, s)), ('2111:1560000.00:0.00:USD 600.00,5511:30000.00:0.00,1111:0.00:1560000.00,2111:0.00:30000.00'::text, '0 USD, 0 SDG'::text), 'from pounds: the same');
  s := tests.exp_sup(r, 'شاحن ج', 'USD'); b := tests.exp_new(r, '5122', 600, tests.exp_to(r, s), jsonb_build_object('expense_date', o));
  p := tests.exp_pay(r, s, 780000);
  return next is((tests.exp_ledger(r, s), (p ->> 'fx_diff_base')::numeric), ('300 USD, 765000 SDG'::text, 15000::numeric), 'half of it from pounds');
  return next is(tests.exp_perr(r, s, 1040000, 'box', jsonb_build_array(jsonb_build_array('supplier_credit', tests.exp_ap(b), 400))) #>> '{detail,errors,0,code}', 'exceeds_open', 'more than is left of it is refused');
  return next is(tests.exp_perr(r, s, 100, 'usdbox', jsonb_build_array(jsonb_build_array('supplier_credit', tests.exp_ap(b), 100)), jsonb_build_object('payment_date', o - 1)) #>> '{detail,errors,0,code}', 'before_credit', 'nor before its day');
  p := tests.exp_pay(r, s, 780000, 'box', jsonb_build_array(jsonb_build_array('supplier_credit', tests.exp_ap(b), 300)));
  return next is((tests.exp_ledger(r, s), (p ->> 'fx_diff_base')::numeric, tests.dst_bal(r, '5511'), tests.dst_bal(r, '5122'), tests.dst_bal(r, '5515')), ('0 USD, 0 SDG'::text, 15000::numeric, 90000::numeric, 4590000::numeric, 0::numeric), 'the other half, named by hand; the expense did not move');
  -- an opening balance in dollars keeps its refusal
  s := tests.exp_sup(r, 'شاحن د', 'USD'); perform tests.exp_opening(r, s, 50); select l.id into z from public.journal_lines l where l.party_id = s;
  return next is((tests.exp_perr(r, s, 130000) #>> '{detail,errors,0,code}', tests.exp_perr(r, s, 130000, 'box', jsonb_build_array(jsonb_build_array('supplier_credit', z, 50))) #>> '{detail,errors,0,code}'), ('usd_required_for_opening_balance'::text, 'currency_mismatch'::text), 'an opening balance is still not paid from pounds');
end $$;

create or replace function tests.test_exa_06_an_invoice_and_a_bill()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa06@x.test'); s uuid := tests.exp_sup(r, 'مورد وناقل'); i uuid; b jsonb; p jsonb; num text;
begin
  i := tests.exp_inv(r, s, 1000, 10); select number into num from public.purchase_invoices where id = i;
  b := tests.exp_new(r, '5126', 1000, tests.exp_to(r, s), jsonb_build_object('tax_amount', 170, 'expense_date', tests.dd_today() - 5)); perform tests.exp_debt(r, s, 300);
  p := tests.exp_pay(r, s, 1900);
  return next is((tests.exp_named(p), tests.exp_list(r, s)), (num || ':1000 ' || (b #>> '{document,number}') || ':900 on account:0', '270 300'::text), 'the invoice, then the bill');
  perform tests.exp_vcancel(r, (p ->> 'id')::uuid);
  p := tests.exp_pay(r, s, 2400, 'box', null, '{"discount_earned": 70}');
  return next is((tests.exp_named(p), tests.clm_entry((p ->> 'journal_entry_id')::uuid), tests.exp_list(r, s)), (num || ':1000 ' || (b #>> '{document,number}') || ':1170 on account:300', '2111:2470.00:0.00,1111:0.00:2400.00,4214:0.00:70.00'::text, ''::text), 'with a discount earned: both named, the opening on account');
  return next is(tests.exp_cerr(r, tests.exp_id(b)) ->> 'code', 'IN_USE', 'paid: not cancelled');
  perform tests.exp_vcancel(r, (p ->> 'id')::uuid); perform tests.exp_cancel(r, tests.exp_id(b));
  return next is((tests.exp_list(r, s), tests.exp_ledger(r, s)), ('1000 300'::text, '0 USD, 1300 SDG'::text), 'the payment cancelled, then the bill: 1,300 owed');
end $$;

create or replace function tests.test_exa_07_two_branches()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exa07@x.test'); s uuid := tests.exp_sup(r, 'ناقل الفرع'); v uuid := tests.dsr_ship(r); b jsonb; d uuid;
begin
  b := tests.exp_new(r, '5126', 300, tests.exp_to(r, s, 'b'), '{"tax_amount": 51}');
  return next is((tests.exp_e(b), (select count(distinct branch_id) from public.journal_lines where entry_id = (b ->> 'entry_id')::uuid and branch_id = tests.tr_k(r, 'b'))), ('5126:300.00:0.00,1154:51.00:0.00,2111:0.00:351.00'::text, 1::bigint), 'a bill of branch B');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(b -> 'journal_line_id', null, 'value')));
  return next is((select string_agg(a.code || ':' || trim_scale(l.debit - l.credit) || case when l.branch_id = tests.tr_k(r, 'b') then ' b' else ' main' end, ', ' order by a.code, l.debit) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = (select journal_entry_id from private.expense_distributions where id = d)),
    '1141:300 main, 1155:-300 main, 1155:300 b, 5126:-300 b', 'its distribution over a shipment of MAIN');
  return next is((tests.dst_bal(r, '1154', null, 'b'), tests.dst_bal(r, '1154', null, 'main'), tests.exp_tax(r, tests.dd_today(), tests.dd_today(), 'b'), tests.exp_tax(r, tests.dd_today(), tests.dd_today(), 'main')), (51::numeric, 0::numeric, '51 300'::text, '0 0'::text), 'the tax stays in B');
end $$;

create or replace function tests.test_exa_08_a_payer_of_one_branch()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_boxb(tests.dst_co('exa08@x.test')), 'accm', 'accountant', 'main'); s uuid := tests.exp_sup(r, 'مورد فرعين'); i uuid; b jsonb; p jsonb; num text;
begin
  i := tests.exp_inv(r, s, 1000, 10); select number into num from public.purchase_invoices where id = i;
  b := tests.exp_new(r, '5126', 1000, tests.exp_to(r, s), jsonb_build_object('tax_amount', 170, 'expense_date', tests.dd_today() - 5)); perform tests.exp_debt(r, s, 300);
  perform tests.exp_pay(r, s, 1000, 'boxb', jsonb_build_array(jsonb_build_array('supplier_credit', tests.exp_ap(b), 1000)));
  p := tests.exp_pay(r, s, 1470, 'box', null, '{}', 'accm');
  return next is((tests.exp_named(p), tests.exp_list(r, s), tests.exp_ledger(r, s)), (num || ':1000 ' || (b #>> '{document,number}') || ':170 on account:300', ''::text, '0 USD, 0 SDG'::text), 'branch B had paid 1,000 of it: he names the 170 that are left');
end $$;
