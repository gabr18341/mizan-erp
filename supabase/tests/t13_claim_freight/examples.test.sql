-- T013 PR 5a: the worked examples of the brief (5a, §3), balances from the ledger.
--   frx_01 example 2 of the spec, whole, with its proof      frx_02 2c: all of it lost under CIF, accepted, refunded      frx_03 he accepts 109.30 of 109.89; every cancel
--   frx_04 only freight to ask for      frx_05 after a price credit      frx_06 the widest cents      frx_07 a receipt undone after a late cost; beside a claim and a credit
create or replace function tests.test_frx_01_example_2()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('frx01@x.test'); s jsonb := r -> 's'; a jsonb; p jsonb; q record; k2 uuid := tests.tr_k(r, 'k2'); o numeric;
begin
  for q in select * from (values ('freight', '5122:1530000.00:0.00,2111:0.00:1530000.00:USD 600.00', 'the freight''s bill at 2,550'), ('distributed', '1144:2680000.00:0.00,5121:0.00:900000.00,5122:0.00:1530000.00,5125:0.00:250000.00', 'distributed'), ('f1', '10180000 | 600000 30000 | - | 0', '...'),
      ('n1', '1141:6108000.00:0.00,1144:0.00:6108000.00', 'A 60, B 30 arrive'), ('f2', '4072000 | 2707200 33840 | 4000800 133360 | 0', '...'), ('f3', '4072000 | 1015200 33840 | 2667200 133360 | 3025600', 'sold A 50, B 10'),
      ('late', '1144:120000.00:0.00,1141:110000.00:0.00,5111:70000.00:0.00,5123:0.00:300000.00', 'the late clearance'), ('f4', '4192000 | 1045200 34840 | 2747200 137360 | 3095600', '...'),
      ('n2', '1141:3736680.00:0.00,1144:0.00:3736680.00', 'A 35, B 18 arrive'), ('f5', '455320 | 2309400 35529.231 | 5219680 137360 | 3095600', '...'),
      ('c1', '1156:125000.00:0.00,1141:38042.11:0.00,5111:17557.89:0.00,1144:0.00:180600.00', 'claim 1, without its freight'), ('f6', '274720 | 2347442.11 36114.494 | 5219680 137360 | 3113157.89', '...'),
      ('c2', '1156:274725.00:0.00,1144:0.00:274720.00,5515:0.00:5.00', 'claim 2, with it: nothing to the goods kept, nothing to the losses'), ('f7', '0 | 2347442.11 36114.494 | 5219680 137360 | 3113157.89', '...')) z(k, want, say) loop
    return next is(s ->> q.k, q.want, q.say);
  end loop;
  return next is(tests.frt_row(k2), '80.00 + 29.89 = 274725.00 | 109.89 29.89 274725.00 | open t', 'claim 2: 74,720 / 2,500 = 29.89 USD; 109.89 in all');
  return next is((s -> 'a2')::text, jsonb_build_object('number', 'CLM-MAIN-000002', 'status', 'open', 'claim_date', tests.dd_today(), 'currency', 'USD', 'exchange_rate', 2500.00000000, 'amount', 109.89, 'includes_expenses', true, 'freight_amount', 29.89, 'tax_amount', 0.00, 'amount_base', 274725.00,
    'open_amount', 109.89, 'open_tax', 0.00, 'split', '{"claimed": 274725.00, "to_cogs": 0, "to_loss": 0.00, "to_transit": 0, "to_inventory": 0}'::jsonb, 'settlement', null, 'receipt_status', 'done', 'warnings', '[]'::jsonb)::text, 'the answer: the freight named, and nothing of it called a loss');
  return next is((tests.clm_bal(r, 'supplier_claims'), tests.dst_broken(r), tests.late_broken(r)), (399725::numeric, null::text, null::text), 'both open: 399,725; the invariants');
  a := tests.clm_settle(r, tests.clm_spl(tests.tr_k(r, 'k1'), 'rejected')); return next is(tests.clx_s(a), '5113:125000.00:0.00,1156:0.00:125000.00', 'claim 1 refused');
  a := tests.clm_settle(r, tests.clm_spl(k2, 'accepted')); return next is(tests.clx_s(a), '2111:274725.00:0.00:USD 109.89,1156:0.00:274725.00', 'claim 2 accepted');
  return next is((select format('%s %s %s', total, freight_amount, total_base) from public.purchase_returns where claim_settlement_id = (a #>> '{settlement,id}')::uuid), '109.89 29.89 274725.00', '... his credit note, its freight apart');
  return next is(tests.frt_returns(r), 200000::numeric, 'the purchases summary counts the goods'' part as a return');
  perform tests.exp_rate(r, 2600);
  p := tests.exp_pay(r, tests.tr_k(r, 's2'), 2890.11, 'usdbox');
  return next is((select string_agg(x, ',' order by x) from unnest(string_to_array(tests.clm_entry((p ->> 'journal_entry_id')::uuid), ',')) x where x not like '2111%'), '1114:0.00:7514286.00:USD 2890.11,5511:289011.00:0.00', 'he is paid 2,890.11 at 2,600');
  return next is(tests.exp_ledger(r, tests.tr_k(r, 's2')), '0 USD, 0 SDG', '... and nothing is left, in either currency');
  p := tests.exp_pay(r, tests.tr_k(r, 'fc'), 600, 'usdbox');
  return next is((select string_agg(x, ',' order by x) from unnest(string_to_array(tests.clm_entry((p ->> 'journal_entry_id')::uuid), ',')) x where x not like '2111%'), '1114:0.00:1560000.00:USD 600.00,5511:30000.00:0.00', 'the freight, 600 at 2,600');
  return next is(tests.exp_ledger(r, tests.tr_k(r, 'fc')), '0 USD, 0 SDG', '... likewise');
  -- 11,080,000 = 11,080,000
  o := (tests.clm_bal(r, 'inventory') - (r ->> 'st0')::numeric) + (tests.dst_bal(r, '5111') - (r ->> 'c0')::numeric) + (tests.clm_bal(r, 'inventory_loss') - (r ->> 'l0')::numeric) + 274725 + tests.clm_bal(r, 'rounding');
  return next is((tests.clm_bal(r, 'inventory') - (r ->> 'st0')::numeric, tests.dst_bal(r, '5111') - (r ->> 'c0')::numeric, tests.clm_bal(r, 'rounding'), o), (7567122.11, 3113157.89, -5::numeric, 600000 + 7500000 + 1530000 + 250000 + 900000 + 300000::numeric), 'the proof: what came in = the stock, the cost of sales, the loss, what he took back, less the cents');
  return next is((tests.dst_broken(r), tests.late_broken(r)), (null::text, null::text), 'the invariants');
end $$;

create or replace function tests.test_frx_02_all_lost()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frx02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid; b uuid; v uuid; k jsonb; ret uuid; vch jsonb; t0 text; i0 numeric := tests.clm_bal(r, 'tax_input');
begin
  a := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'FRA'); b := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'FRB'); perform tests.as_postgres(); perform tests.exp_rate(r, 2650);
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(a, 100, 10), tests.pin_l(b, 50, 40))); perform tests.frt_exp(r, v, 2680000, 'value'); t0 := tests.clx_rep(r);
  k := tests.clm_post(r, tests.clm_pl(v, '[[1, 100], [2, 50]]', tests.frt_with('{"outcome": "accepted"}')));
  return next is((k ->> 'amount', k ->> 'freight_amount', k ->> 'status', tests.clx_e((k ->> 'id')::uuid)), ('4072.00'::text, '1072.00'::text, 'settled'::text, '1156:10180000.00:0.00,1144:0.00:10180000.00'::text), '4,072 USD on an invoice of 3,000');
  return next is(tests.clx_s(k), '2111:10180000.00:0.00:USD 4072.00,1156:0.00:10180000.00', '... accepted in the same call');
  return next is((tests.exp_ledger(r, tests.tr_k(r, 's2')), tests.clm_room(r, v)), ('-1072 USD, -2680000 SDG'::text, 0::numeric), '1,072 USD are ours with him; the invoice has no room left, and was not asked for the freight''s');
  return next is((tests.frt_returns(r), tests.clx_rep(r), tests.clm_bal(r, 'tax_input')), (7500000::numeric, t0, i0), 'the summary counts 7,500,000; the tax report did not move');
  return next is((tests.frt_4(r), tests.dst_broken(r), tests.late_broken(r)), ('0 0 0 0'::text, null::text, null::text), 'nothing on the way, in claims, lost or rounded; the invariants');
  ret := (k #>> '{settlement,purchase_return_id}')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  vch := public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'usdbox', 'amount', 1072, 'party_type', 'supplier', 'party_id', r ->> 's2', 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', ret, 'amount', 1072))));
  perform public.voucher_post(c, (vch ->> 'id')::uuid); perform tests.as_postgres();
  return next is((select string_agg(a2.code || ' ' || trim_scale(l.debit - l.credit), ', ' order by a2.code) from public.vouchers w join public.journal_lines l on l.entry_id = w.journal_entry_id join public.accounts a2 on a2.id = l.account_id where w.id = (vch ->> 'id')::uuid and a2.code <> '2111'), '1114 2840800, 4211 -160800', 'refunded in cash at 2,650');
  return next is(tests.exp_ledger(r, tests.tr_k(r, 's2')), '0 USD, 0 SDG', '... nothing is left');
  return next is(tests.clm_scerr(r, (k #>> '{settlement,id}')::uuid) #>> '{detail,reason}', 'has_settlements', 'the refund holds his acceptance');
end $$;

create or replace function tests.test_frx_03_in_parts()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('frx03@x.test'); k uuid := tests.tr_k(r, 'k2'); a jsonb; b jsonb; f0 text := tests.frt_4(r) || ' ' || tests.frt_fig(r) || tests.frt_row(k) || tests.exp_ledger(r, tests.tr_k(r, 's2'));
begin
  a := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 109.30));
  return next is((tests.clx_s(a), (select freight_amount from public.purchase_claim_settlements where id = (a #>> '{settlement,id}')::uuid)), ('2111:273250.00:0.00:USD 109.30,1156:0.00:273250.00'::text, 29.73), 'he accepts 109.30, 29.73 of it freight');
  return next is((tests.frt_row(k), tests.dst_broken(r)), ('80.00 + 29.89 = 274725.00 | 0.59 0.16 1475.00 | open t'::text, null::text), '0.59 open, 0.16 of it freight; the invariants');
  b := tests.clm_settle(r, tests.clm_spl(k, 'rejected'));
  return next is((tests.clx_s(b), (select freight_amount from public.purchase_claim_settlements where id = (b #>> '{settlement,id}')::uuid)), ('5113:1475.00:0.00,1156:0.00:1475.00'::text, 0.16), 'the last 0.59 refused: a loss of 1,475');
  return next is((tests.frt_row(k), tests.dst_broken(r)), ('80.00 + 29.89 = 274725.00 | 0.00 0.00 0.00 | settled t'::text, null::text), 'settled');
  perform tests.clm_scancel(r, (b #>> '{settlement,id}')::uuid); return next is(tests.frt_row(k), '80.00 + 29.89 = 274725.00 | 0.59 0.16 1475.00 | open t', 'the refusal taken back');
  perform tests.clm_scancel(r, (a #>> '{settlement,id}')::uuid);
  return next is(tests.frt_4(r) || ' ' || tests.frt_fig(r) || tests.frt_row(k) || tests.exp_ledger(r, tests.tr_k(r, 's2')), f0, '... and the acceptance: every balance as after the claim');
  perform tests.clm_cancel(r, k);
  return next is(tests.frt_4(r), '274720 125000 ' || (r ->> 'l0') || ' 0', 'the claim cancelled: 274,720 on the way again, nothing on 5515');
  perform tests.lat_note(r, tests.tr_k(r, 'inv'), '[[2, 2]]');
  return next is((select trim_scale(avg_cost_base) from public.item_costs where item_id = tests.tr_k(r, 'eb')), 137360::numeric, 'the two units arrive after all, at 137,360');
  return next is((tests.frt_4(r), tests.dst_broken(r), tests.late_broken(r)), ('0 125000 ' || (r ->> 'l0') || ' 0', null::text, null::text), 'nothing is on the way; the invariants');
  -- refused whole: a loss, its freight too; cancelled, nothing is lost
  r := tests.frt_ex1('frx03b@x.test'); k := tests.tr_k(r, 'k2'); a := tests.clm_settle(r, tests.clm_spl(k, 'rejected'));
  return next is((tests.clx_s(a), tests.dst_broken(r)), ('5113:274725.00:0.00,1156:0.00:274725.00'::text, null::text), 'refused whole: a loss, its freight too');
  perform tests.clm_scancel(r, (a #>> '{settlement,id}')::uuid); perform tests.clm_cancel(r, k);
  return next is((tests.frt_4(r), tests.dst_broken(r)), ('274720 125000 ' || (r ->> 'l0') || ' 0', null::text), '... and both cancelled');
end $$;

create or replace function tests.test_frx_04_only_freight()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frx04@x.test'); x uuid := tests.tr_k(r, 'x'); a uuid := tests.tr_k(r, 'a'); v uuid; k jsonb; s jsonb;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10), tests.pin_l(a, 10, 0))); perform tests.frt_exp(r, v, 50000);
  k := tests.clm_post(r, tests.clm_pl(v, '[[2, 4]]', tests.frt_with()));
  return next is((tests.frt_row((k ->> 'id')::uuid), tests.clx_e((k ->> 'id')::uuid)), ('0.00 + 4.00 = 10000.00 | 4.00 4.00 10000.00 | open t'::text, '1156:10000.00:0.00,1144:0.00:10000.00'::text), 'four free units: their freight is an open claim of 4.00 USD');
  return next is(tests.dst_broken(r), null, 'the invariants');
  s := tests.clm_settle(r, tests.clm_spl((k ->> 'id')::uuid, 'accepted'));
  return next is((tests.clx_s(s), (select format('%s %s', total, freight_amount) from public.purchase_returns where claim_settlement_id = (s #>> '{settlement,id}')::uuid)), ('2111:10000.00:0.00:USD 4.00,1156:0.00:10000.00'::text, '4.00 4.00'::text), 'accepted: a credit note of freight alone');
  return next is((tests.frt_returns(r), tests.dst_broken(r)), (0::numeric, null::text), '... no return of goods');
  k := tests.clm_post(r, tests.clm_pl(v, '[[2, 2]]', tests.frt_with('{"outcome": "accepted"}')));
  return next is((k ->> 'status', k #>> '{settlement,amount}'), ('settled'::text, '2.00'::text), 'accepted in one call too');
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10), tests.pin_l(a, 10, 0))); perform tests.frt_exp(r, v, 20);
  k := tests.clm_post(r, tests.clm_pl(v, '[[2, 4]]', tests.frt_with('{"outcome": "accepted"}')));
  return next is((tests.frt_row((k ->> 'id')::uuid), tests.clx_e((k ->> 'id')::uuid), k -> 'settlement'), ('0.00 + 0.00 = 0.00 | 0.00 0.00 0.00 | settled t'::text, '5515:4.00:0.00,1144:0.00:4.00'::text, 'null'::jsonb), '4.00 pounds are 0.00 dollars: settled at once, the cents to 5515, no credit note');
  return next is(k -> 'split', '{"claimed": 0.00, "to_cogs": 0, "to_loss": 0.00, "to_transit": 0, "to_inventory": 0}'::jsonb, '... and called no loss');
  return next is((tests.dst_broken(r), tests.late_broken(r)), (null::text, null::text), 'the invariants');
end $$;

create or replace function tests.test_frx_05_after_a_credit()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frx05@x.test'); v uuid; k jsonb; f text;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 10)), 2500.55); perform tests.frt_exp(r, v, 100000.01);
  perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 7.77));
  f := (select goods_total || ' ' || goods_transit || ' ' || expense_total || ' ' || expense_transit from public.purchase_line_costs where line_id = tests.rcp_line(v, 1));
  return next is(f, '230625.73 230625.73 100000.01 100000.01', 'after a credit of 7.77');
  k := tests.clm_post(r, tests.clm_pl(v, '[[1, 3]]', tests.frt_with()));
  return next is((k ->> 'amount', k ->> 'freight_amount', tests.clx_e((k ->> 'id')::uuid)), ('39.67'::text, '12.00'::text, '1156:99196.82:0.00,1144:0.00:99187.72,5515:0.00:9.10'::text), '39.67 USD, 12.00 of it freight');
  return next is((tests.dst_broken(r), tests.late_broken(r)), (null::text, null::text), 'the invariants');
  perform tests.clm_cancel(r, (k ->> 'id')::uuid);
  return next is((select goods_total || ' ' || goods_transit || ' ' || expense_total || ' ' || expense_transit from public.purchase_line_costs where line_id = tests.rcp_line(v, 1)), f, 'cancelled: the line carries it all again');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_frx_06_the_widest_cents()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frx06@x.test'); v uuid; i int; w text[]; k uuid;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 3, 30.2667))); perform tests.frt_exp(r, v, 1912.45);
  for i in 1 .. 3 loop k := tests.clm_new(r, v, '[[1, 1]]', tests.frt_with()); w[i] := tests.clx_e(k); end loop;
  return next is(w[2], '1156:76275.00:0.00,5515:29.16:0.00,1144:0.00:76304.16', 'the second of three: 29.16 of cents, above 25.04 and right');
  return next is((select sum(goods_amount) from public.purchase_claims where invoice_id = v), 90.80, 'the goods of the three are the invoice');
  return next is((tests.clm_bal(r, 'purchases_in_transit'), tests.dst_broken(r)), (0::numeric, null::text), 'nothing is on the way; the invariants');
end $$;

create or replace function tests.test_frx_07_a_receipt_undone()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frx07@x.test'); h jsonb; n uuid; d uuid;
begin
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["S",0,5],["E",100,"quantity"],["B",0,10,100],["V",0]]'); n := (h #>> '{docs,0,id}')::uuid; d := (h #>> '{docs,2,id}')::uuid;
  return next is((tests.his_fig(h), tests.his_1144(h)), ('500 / 500'::text, 1100::numeric), 'half was sold, a late cost of 100, ten more bought, the receipt undone: 5111 is 500');
  return next is((select tests.clm_entry(adjust_entry_id) from public.receipt_notes where id = n), '1144:100.00:0.00,1141:0.00:50.00,5111:0.00:50.00', 'the entry, as before');
  return next is((select format('%s %s %s', received_amount, inventory_amount, cogs_amount) from public.item_value_shifts where source_id = d), '100.00 50.00 50.00', 'the late cost put 50 on stock and 50 on the cost of sales');
  return next is(tests.frt_trace(n), '10 -50.00 0.00 -50.00 0 f', 'its trace: the 50 that came back off the cost of sales');
  return next is((select (branch_id, company_id, shift_date, created_by, created_at > transaction_timestamp())::text from public.item_value_shifts where source_id = n), (tests.tr_k(r, 'main'), tests.tr_k(r, 'company'), tests.dd_today(), tests.tr_k(r, 'user'), true)::text, '... its branch, its day, who did it');
  return next is((tests.dst_broken(r), tests.late_broken(r)), (null::text, null::text), 'the invariants');
  -- the distribution cancelled afterwards: nothing is left of it
  h := tests.dsh_do(h, '["X", 2]'); return next is((tests.his_fig(h), tests.late_broken(r)), ('500 / 500'::text, null::text), 'the distribution cancelled');
  -- a claim and a price credit beside it: only the claim's freight is late cost
  h := tests.dsh_run(tests.his_new(r, '[[0, 12, 100]]', 0), '[["E",120,"quantity"],["R",1,10],["S",0,5],["C",1,2],["D",250],["B",0,10,100],["V",1]]'); n := (h #>> '{docs,1,id}')::uuid;
  return next is(tests.frt_trace(n), '10 -10.00 0.00 -10.00 0 f', 'a claim''s freight of 10, and a credit''s -125 that is not in it');
  return next is(tests.dst_broken(r), null, 'the invariants');
  -- without a late cost there is no row
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["E",100,"quantity"],["R",1,10],["S",0,5],["B",0,10,100],["V",1]]');
  return next is(tests.frt_trace((h #>> '{docs,1,id}')::uuid), null, 'an expense that was there before the receipt leaves none');
end $$;
