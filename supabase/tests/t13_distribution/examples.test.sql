-- T013 PR 4a: the worked examples of the brief (§11), balances from the ledger.
--   dsx_01 note #000404, edited, and part arrived      dsx_02 late, after part was sold; 5: cancelled after the goods moved      dsx_03 one expense over two shipments
--   dsx_04 edited after new stock      dsx_06 over the year's end      dsx_07 one cost on two accounts, and a refund      dsx_08 two branches; a voucher; an entry with a tax line
-- A 100 at 50, B 50 at 200 on one invoice: {r, v, a, b, cost of sales before}
create or replace function tests.dsx_new(p_email text) returns jsonb language plpgsql as $$
declare r jsonb := tests.dst_co(p_email); a uuid; b uuid; v uuid;
begin
  a := tests.stk_item(tests.tr_k(r, 'company'), tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'EXA'); b := tests.stk_item(tests.tr_k(r, 'company'), tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'EXB');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 100, 50), tests.pin_l(b, 50, 200)), jsonb_build_object('invoice_date', tests.dd_today() - 12));
  return r || jsonb_build_object('inv', v, 'ea', a, 'eb', b, 'c0', tests.dst_bal(r, '5111'));
end $$;
-- value and average of an item
create or replace function tests.dsx_i(r jsonb, k text) returns text language sql stable as $$ select trim_scale(stock_value_base) || ' ' || trim_scale(avg_cost_base) from public.item_costs where item_id = tests.tr_k(r, k) $$;
-- 1144, 5111 since the start, and the accounts of the expenses
create or replace function tests.dsx_f(r jsonb) returns text language sql stable as $$ select tests.clm_bal(r, 'purchases_in_transit') || ' ' || trim_scale(tests.dst_bal(r, '5111') - (r ->> 'c0')::numeric) || ' | ' || (select string_agg(a.code || ':' || tests.dst_bal(r, a.code), ' ' order by a.code) from public.accounts a
  where a.company_id = tests.tr_k(r, 'company') and a.import_basis is not null and exists (select 1 from public.journal_lines l where l.account_id = a.id)) $$;
create or replace function tests.dsx_404(r jsonb, p_clear text) returns jsonb language sql as $$ select jsonb_build_array(jsonb_build_array(r -> 'e1', null, 'quantity'), jsonb_build_array(r -> 'e2', null, 'quantity'), jsonb_build_array(r -> 'e3', null, p_clear), jsonb_build_array(r -> 'e4', null, 'quantity')) $$;
create or replace function tests.dsx_exp(r jsonb) returns jsonb language sql as $$ select r || jsonb_build_object('e1', tests.dst_exp(r, '5121', 2852.25), 'e2', tests.dst_exp(r, '5125', 12968.34), 'e3', tests.dst_exp(r, '5123', 639.40), 'e4', tests.dst_exp(r, '5126', 16.32)) $$;

create or replace function tests.test_dsx_01_note_404()
returns setof text language plpgsql as $$
declare r jsonb := tests.dsx_exp(tests.dsx_new('dsx01@x.test')); v uuid := tests.tr_k(r, 'inv'); n uuid; d jsonb; d2 jsonb; q jsonb;
begin
  n := tests.lat_note(r, v, '[[1, 100], [2, 50]]');
  d := tests.dst_post(r, tests.dst_pl(v, tests.dsx_404(r, 'value'), jsonb_build_object('receipt_note_id', n, 'notes', 'الشحنة الأولى')));
  return next is(tests.dst_e((d ->> 'id')::uuid), '1141:16476.31:0.00,5121:0.00:2852.25,5123:0.00:639.40,5125:0.00:12968.34,5126:0.00:16.32', 'one entry: goods up, the four accounts down');
  return next is((tests.dsx_i(r, 'ea'), tests.dsx_i(r, 'eb')), ('15771.07 157.7107'::text, '15705.24 314.1048'::text), 'the goods');
  return next is(tests.dsx_f(r), '0 0 | 5121:0 5123:0 5125:0 5126:0', 'the four accounts are empty');
  return next is((d ->> 'amount', d ->> 'inventory', d ->> 'transit', d ->> 'cogs', d ->> 'loss', d -> 'warnings', d ->> 'status'), ('16476.31'::text, '16476.31'::text, '0.00'::text, '0.00'::text, '0.00'::text, '[]'::jsonb, 'posted'::text), 'the answer');
  return next is((select jsonb_agg(x -> 'amount') from jsonb_array_elements(d -> 'lines') x), '[10771.07, 5705.24]'::jsonb, '... and its lines');
  return next ok(d ->> 'number' like 'EXD-MAIN-%' or d ->> 'number' like 'EXD-%-000001', 'its number: ' || (d ->> 'number'));
  return next is(tests.dst_broken(r), null, 'the invariants');
  d2 := tests.dst_post(r, tests.dst_pl(v, tests.dsx_404(r, 'quantity'), jsonb_build_object('replaces', jsonb_build_object('distribution_id', d -> 'id', 'reason', 'التخليص بالكمية'))));
  return next is(tests.dst_e((d2 ->> 'id')::uuid), '1141:16476.31:0.00,5121:0.00:2852.25,5123:0.00:639.40,5125:0.00:12968.34,5126:0.00:16.32', 'edited, clearance by quantity: the same entry');
  return next is((tests.dsx_i(r, 'ea'), tests.dsx_i(r, 'eb'), tests.dsx_f(r)), ('15984.21 159.8421'::text, '15492.1 309.842'::text, '0 0 | 5121:0 5123:0 5125:0 5126:0'::text), '... other shares; what the first put is gone');
  return next is((select jsonb_build_array(o.status, o.adjust_entry_id is null, e.status, m.source_type, x.replaces_id = o.id) from private.expense_distributions o join private.expense_distributions x on x.id = (d2 ->> 'id')::uuid join public.journal_entries e on e.id = o.journal_entry_id
     join public.journal_entries m on m.id = o.reversal_entry_id where o.id = (d ->> 'id')::uuid), '["cancelled", true, "reversed", "reversal", true]'::jsonb, 'the first: cancelled by its mirror alone, named by the second');
  return next is(tests.dst_broken(r), null, 'the invariants');
  q := tests.dst_read(r, jsonb_build_object('invoice_id', v));
  return next is((select jsonb_agg(jsonb_build_array(x ->> 'status', x #>> '{replaces,number}', x #>> '{replaced_by,number}', jsonb_array_length(x -> 'sources'))) from jsonb_array_elements(q -> 'rows') x),
    jsonb_build_array(jsonb_build_array('posted', d ->> 'number', null, 4), jsonb_build_array('cancelled', null, d2 ->> 'number', 4)), 'both are read, the last first');
end $$;

create or replace function tests.test_dsx_01b_part_arrived()
returns setof text language plpgsql as $$
declare r jsonb := tests.dsx_exp(tests.dsx_new('dsx01b@x.test')); v uuid := tests.tr_k(r, 'inv'); d uuid;
begin
  perform tests.lat_note(r, v, '[[1, 60], [2, 50]]'); perform tests.lat_sell(r, 'ea', 25); perform tests.lat_sell(r, 'eb', 10);
  d := tests.dst_new(r, v, tests.dsx_404(r, 'value'));
  return next is(tests.dst_e(d), '1144:4308.43:0.00,1141:8334.06:0.00,5111:3833.82:0.00,5121:0.00:2852.25,5123:0.00:639.40,5125:0.00:12968.34,5126:0.00:16.32', 'on the way, in stock, sold');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_dsx_02_late_then_cancelled()
returns setof text language plpgsql as $$
declare r jsonb := tests.dsx_new('dsx02@x.test'); v uuid := tests.tr_k(r, 'inv'); d uuid; n uuid;
begin
  perform tests.lat_note(r, v, '[[1, 60], [2, 50]]'); perform tests.lat_sell(r, 'ea', 25); perform tests.lat_sell(r, 'eb', 50);
  return next is((tests.clm_bal(r, 'purchases_in_transit'), tests.dst_bal(r, '5111') - (r ->> 'c0')::numeric, tests.dsx_i(r, 'ea')), (2000::numeric, 11250::numeric, '1750 50'::text), 'before');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 1000), null, 'value')));
  return next is(tests.dst_e(d), '1144:133.33:0.00,1141:116.67:0.00,5111:750.00:0.00,5121:0.00:1000.00', 'customs by value');
  return next is((select avg_cost_base from public.item_costs where item_id = tests.tr_k(r, 'ea')), 53.3334285714, 'the average');
  n := tests.lat_note(r, v, '[[1, 40]]');
  return next is((select tests.clm_entry(journal_entry_id) from public.receipt_notes where id = n), '1141:2133.33:0.00,1144:0.00:2133.33', 'the last 40 bring their share');
  return next is((tests.dsx_i(r, 'ea'), tests.dsx_f(r)), ('4000 53.3333333333'::text, '0 12000 | 5121:0'::text), 'after them');
  perform tests.dst_cancel(r, d);
  return next is((select tests.clm_entry(reversal_entry_id) || ' + ' || tests.clm_entry(adjust_entry_id) from private.expense_distributions where id = d),
    '1144:0.00:133.33,1141:0.00:116.67,5111:0.00:750.00,5121:1000.00:0.00 + 1144:133.33:0.00,1141:0.00:133.33', '5: cancelled after the goods moved: the mirror, and where the share is now');
  return next is((tests.dsx_i(r, 'ea'), tests.dsx_f(r)), ('3750 50'::text, '0 11250 | 5121:1000'::text), '... as if it had never been');
  return next is((select (x ->> 'remaining')::numeric from jsonb_array_elements(tests.dst_rep(r) -> 'rows') x), 1000::numeric, '... and the expense is «not distributed» again');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_dsx_03_two_shipments()
returns setof text language plpgsql as $$
declare r jsonb := tests.dsx_new('dsx03@x.test'); v uuid := tests.tr_k(r, 'inv'); w uuid; e uuid := tests.dst_exp(r, '5121', 2852.25); d uuid; d2 uuid; f text; en uuid; want jsonb;
begin
  w := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'eb'), 10, 20)));
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 1000, 'value')));
  f := tests.dst_print(r);
  return next is(tests.dst_err(r, tests.dst_pl(w, jsonb_build_array(jsonb_build_array(e, 1852.26, 'value')))) #> '{detail,errors}', '[{"field": "sources", "line": 1, "code": "exceeds_remaining", "remaining": 1852.25}]'::jsonb, 'a piastre more than what is left');
  return next is(tests.dst_print(r), f, 'nothing written');
  d2 := tests.dst_new(r, w, jsonb_build_array(jsonb_build_array(e, null, 'value')));
  return next is(tests.dst_bal(r, '5121'), 0::numeric, 'all that is left: the account is empty');
  select entry_id into en from public.journal_lines where id = e;
  f := tests.dst_print(r);
  return next is(tests.dst_err(r, tests.dst_pl(w, jsonb_build_array(jsonb_build_array(e, null, 'value')))) #> '{detail,errors,0}', '{"field": "sources", "line": 1, "code": "exceeds_remaining", "remaining": 0}'::jsonb, 'nothing left to give');
  want := jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'distributed', 'numbers', (select jsonb_agg(number order by created_at desc) from private.expense_distributions where id in (d, d2))))));
  return next is(tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''خطأ'')', r ->> 'company', en)), want, 'its journal is held by both');
  return next is(tests.dst_print(r), f, 'nothing written');
  perform tests.dst_cancel(r, d); want := jsonb_set(want, '{detail,errors,0,numbers}', (select jsonb_agg(number) from private.expense_distributions where id = d2));
  return next is(tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''خطأ'')', r ->> 'company', en)), want, '... by either');
  perform tests.dst_cancel(r, d2);
  return next is(tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''خطأ'')', r ->> 'company', en)), null, '... and free after both');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_dsx_04_edited_after_new_stock()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsx04@x.test'); h jsonb; e uuid; d uuid; d2 uuid; s jsonb;
begin
  h := tests.his_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["S",0,5]]'); e := tests.dst_exp(r, '5121', 100); s := jsonb_build_array(jsonb_build_array(e, null, 'value'));
  d := tests.dst_new(r, (h ->> 'inv')::uuid, s);
  return next is((tests.dst_e(d), tests.his_fig(h)), ('1141:50.00:0.00,5111:50.00:0.00,5121:0.00:100.00'::text, '550 / 550'::text), 'half of it is sold');
  h := tests.his_do(h, '["B",0,10,100]');
  return next is(tests.his_fig(h), '1550 / 550', '10 more bought elsewhere');
  d2 := tests.dst_new(r, (h ->> 'inv')::uuid, s, jsonb_build_object('replaces', jsonb_build_object('distribution_id', d, 'reason', 'تعديل')));
  return next is((tests.dst_e(d2), tests.his_fig(h)), ('1141:100.00:0.00,5121:0.00:100.00'::text, '1600 / 500'::text), 'edited: by today''s stock');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_dsx_06_over_the_year()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsx06@x.test'); c uuid := tests.tr_k(r, 'company'); y date := tests.dd_pd(); ye date := make_date(extract(year from y)::int, 12, 31); e uuid; v uuid; d uuid; p record;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', y)); perform tests.lat_note(r, v, '[[1, 10]]', jsonb_build_object('note_date', y));
  e := tests.dst_exp(r, '5121', 2852.25, y);
  perform tests.as_user(tests.tr_k(r, 'user'));
  for p in select f.id from public.fiscal_periods f where f.company_id = c and f.end_date <= ye and f.status = 'open' order by f.start_date loop perform public.fiscal_period_close(c, p.id); end loop;
  perform public.fiscal_year_close(c, (select id from public.fiscal_years where company_id = c and end_date = ye)); perform tests.as_postgres();
  return next is((tests.dst_bal(r, '5121'), tests.dst_tot(tests.dst_rep(r)), (tests.dst_rep(r) ->> 'count')::int), (0::numeric, '2852.25 0 2852.25'::text, 1), 'the year is closed: the ledger is empty, the report still shows it');
  return next is(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, null, 'value')), jsonb_build_object('distribution_date', ye))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'period_closed', 'first_open', ye + 1)), 'not in the closed year: its first open day is named');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, null, 'value')));
  return next is((tests.dst_bal(r, '5121'), (select sum(l.debit - l.credit) from public.journal_lines l join public.journal_entries j on j.id = l.entry_id where l.account_id = tests.dst_acc(r, '5121') and l.entry_date <= ye and j.source_type <> 'year_close')::numeric(20,2)), (-2852.25::numeric, 2852.25::numeric(20,2)), 'distributed in the new year: each year holds its own side');
  return next is((tests.dst_tot(tests.dst_rep(r, jsonb_build_object('date_to', ye))), tests.dst_tot(tests.dst_rep(r))), ('2852.25 0 2852.25'::text, '0 0 0'::text), 'as of 31 December it says 2,852.25 for ever; today nothing');
end $$;

create or replace function tests.test_dsx_07_one_cost_on_two_accounts()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsx07@x.test'); v uuid; a uuid; b uuid; g uuid; f text; t date := tests.dd_today(); z jsonb; want jsonb := '[{"field": "sources", "line": 1, "code": "exceeds_balance", "account": "5121", "balance": 0}]';
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', t - 12)); perform tests.lat_note(r, v, '[[1, 10]]', jsonb_build_object('note_date', t - 12));
  a := tests.dst_exp(r, '5121', 100); b := tests.dst_lid(tests.dst_jv(r, '[["5126", 100], ["5121", -100]]'), '5126');
  z := tests.dst_rep(r);
  return next is((tests.dst_tot(z), (select jsonb_object_agg(x ->> 'code', x -> 'available') from jsonb_array_elements(z -> 'rows') x)), ('200 -100 100'::text, '{"5121": 0, "5126": 100}'::jsonb), 'customs that were transport: two debits, one cost');
  f := tests.dst_print(r);
  return next is(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(a, null, 'value'), jsonb_build_array(b, null, 'value')))) #> '{detail,errors}', want, 'both together');
  return next is(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(a, 0.01, 'value')))) #> '{detail,errors}', want, 'a piastre of the first');
  return next is(tests.dst_print(r), f, 'nothing written');
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(b, null, 'value')));
  return next is((tests.dsx_i(r, 'x'), tests.dst_bal(r, '5121'), tests.dst_bal(r, '5126'), tests.dst_tot(tests.dst_rep(r))), ('1100 110'::text, 0::numeric, 0::numeric, '100 -100 0'::text), 'the second: stock 1,100, both accounts empty');
  -- a refund: 200 ten days ago, 30 back four days ago (on a shipment that nothing touched since)
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 10, 100)), jsonb_build_object('invoice_date', t - 12)); perform tests.lat_note(r, v, '[[1, 10]]', jsonb_build_object('note_date', t - 12));
  g := tests.dst_exp(r, '5125', 200, t - 10); perform tests.dst_jv(r, '[["1111", 30], ["5125", -30]]', t - 4);
  return next is((select jsonb_agg(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(g, 170.01, 'value')), jsonb_build_object('distribution_date', t - q.n))) #> '{detail,errors,0,balance}' order by q.n) from unnest(array[0, 3, 7, 10]) q(n)), '[170, 170, 170, 170]'::jsonb, 'a refund: at most 170, on any day, before the refund too');
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(g, 170, 'value')), jsonb_build_object('distribution_date', t - 10));
  return next is((tests.dst_low(r, '5125', t - 10), tests.dst_broken(r)), (0::numeric, null::text), 'the account is below zero on no day; the invariants');
end $$;

create or replace function tests.test_dsx_08_branch_voucher_tax()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsx08@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid; e uuid; d uuid; o uuid; en uuid; z jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100))); perform tests.lat_note(r, v, '[[1, 10]]');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 300, null, 'b'), null, 'value')));
  return next is((select string_agg(a.code || ' ' || b.code || ' ' || trim_scale(l.debit - l.credit), ', ' order by b.code desc, a.code) from public.journal_lines l join private.expense_distributions x on x.journal_entry_id = l.entry_id and x.id = d join public.accounts a on a.id = l.account_id join public.branches b on b.id = l.branch_id),
    (select format('1141 %1$s 300, 1155 %1$s -300, 1155 B 300, 5121 B -300', code) from public.branches where id = tests.tr_k(r, 'main')), 'an expense of another branch: each side on its own, tied by 1155');
  return next is((tests.dst_bal(r, '5121', null, 'b'), tests.dst_bal(r, '5121', null, 'main')), (0::numeric, 0::numeric), '... and its account is empty where it was');
  -- a voucher
  perform tests.dst_jv(r, '[["1111", 5000]]'); perform tests.as_user(tests.tr_k(r, 'user'));
  o := tests.vc_post(c, tests.vc_expense((select id from public.cash_accounts where company_id = c and branch_id = tests.tr_k(r, 'main') limit 1), tests.dst_acc(r, '5123'), 50)); perform tests.as_postgres();
  select journal_entry_id into en from public.vouchers where id = o; e := tests.dst_lid(en, '5123');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 20, 'quantity')));
  return next is(tests.dst_call(r, 'user', format('select public.voucher_cancel(%L, %L, ''خطأ'')', c, o)) #>> '{detail,errors,0,code}', 'distributed', 'a voucher of which a part is distributed is held');
  z := tests.dst_read(r, jsonb_build_object('entry_id', en));
  return next is((z -> 'entry', z #>> '{rows,0,entry_amount}', jsonb_array_length(z -> 'rows')), ('{"amount": 50.0000, "distributed": 20.00, "remaining": 30.0000}'::jsonb, '20.00'::text, 1), '... and its page says how much, and where');
  perform tests.dst_cancel(r, d);
  return next is(tests.dst_call(r, 'user', format('select public.voucher_cancel(%L, %L, ''خطأ'')', c, o)), null, '... free again');
  -- 1,000 and its tax of 170 in one entry
  en := tests.dst_jv(r, '[["5123", 1000], ["1154", 170]]');
  return next is((select jsonb_agg(jsonb_build_array(x -> 'amount', x -> 'remaining', x -> 'tax')) from jsonb_array_elements(tests.dst_rep(r) -> 'rows') x), '[[1000, 1000, 170]]'::jsonb, 'a tax in the entry: the line alone is an expense, the tax is said beside it');
  return next is(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(tests.dst_lid(en, '1154'), null, 'value')))) #>> '{detail,errors,0,code}', 'not_import_account', 'the tax line is none');
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_lid(en, '5123'), null, 'value')));
  return next is((tests.dst_bal(r, '5123'), tests.dst_bal(r, '1154'), tests.dst_broken(r)), (0::numeric, 170::numeric, null::text), 'the tax stays deductible; the invariants');
end $$;
