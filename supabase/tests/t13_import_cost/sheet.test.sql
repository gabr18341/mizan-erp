-- T013 PR 5b: the cost sheet of a shipment, its figures from the worked examples, each beside the ledger (ico_broken).
--   icx_01 example 2 of the spec at each state; the old figure planted      icx_02 all of it lost      icx_03 a local purchase: carriage, a return, a price credit, the freight of lost goods elsewhere
--   icx_04 a distribution cancelled, an edit, another branch's expense, cartons      icx_05 refusals
create or replace function tests.test_icx_01_example_2()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('icx01@x.test'); i uuid := tests.tr_k(r, 'inv'); v jsonb; a jsonb; l text; s jsonb; o numeric;
begin
  v := tests.ico(r, i);
  return next is((v -> 'invoice') - 'id' - 'branch_id', jsonb_build_object('number', (select number from public.purchase_invoices where id = i), 'date', tests.dd_today() - 6, 'currency', 'USD', 'exchange_rate', 2500.00000000, 'total', 3000.00, 'is_import', true, 'incoterm', 'CIF',
    'supplier', (select jsonb_build_object('id', id, 'name', name) from public.suppliers where id = tests.tr_k(r, 's2')), 'receipt_status', 'done'), 'the facts of the invoice');
  return next is((select string_agg(concat_ws(' ', k ->> 'code', trim_scale((k ->> 'amount')::numeric), k ->> 'pct'), ', ' order by o2) from jsonb_array_elements(v -> 'kinds') with ordinality q(k, o2)),
    '5121 900000 12.00, 5122 1530000 20.40, 5123 300000 4.00, 5125 250000 3.33', 'where the cost came from');
  l := tests.ico_line(v, 1) || ' | ' || tests.ico_line(v, 2);
  return next is(l, '2500000 1112000 -125000 3487000 95 36705.2632 | 5000000 1868000 -274720 6593280 48 137360.0000', 'each item: goods, expenses, left by a claim, total, units, one unit');
  return next is((select string_agg(concat_ws(' ', (select code from public.accounts where id = (h ->> 'account_id')::uuid), trim_scale((h ->> 'amount')::numeric)), ', ' order by o2) from jsonb_array_elements(v #> '{lines,0,shares}') with ordinality q(h, o2)),
    '5121 300000, 5122 612000, 5123 100000, 5125 100000', 'the shares of A');
  return next is(tests.ico_sums(v), 'goods 7500000, distributed 2980000, all 10480000, kept 10080280, claims_open 399725, cents -5', 'both claims open');
  return next is(tests.ico_broken(r, i), null, '... the ledger says the same');
  perform tests.clm_settle(r, tests.clm_spl(tests.tr_k(r, 'k1'), 'rejected')); a := tests.clm_settle(r, tests.clm_spl(tests.tr_k(r, 'k2'), 'accepted')); v := tests.ico(r, i);
  return next is(tests.ico_sums(v), 'goods 7500000, distributed 2980000, all 10480000, kept 10080280, claims_accepted 274725, claims_refused 125000, lost 125000, cents -5', 'at the end: open 0, accepted 274,725, a loss of 125,000, all of it refused');
  return next is((tests.ico_broken(r, i), tests.clm_bal(r, 'supplier_claims'), tests.clm_bal(r, 'inventory_loss') - (r ->> 'l0')::numeric), (null::text, 0::numeric, 125000::numeric), '... the ledger: 1156 at 0, 5113 at 125,000');
  return next is(tests.ico_line(v, 1) || ' | ' || tests.ico_line(v, 2), l, 'the cost of a unit does not move with his answer');
  -- planted: what the sheet must never say again
  s := v -> 'sums';
  return next ok(tests.ico_broken(r, i, v || jsonb_build_object('sums', s || '{"claims_open": 399725, "claims_accepted": 0, "claims_refused": 0, "lost": 0}')) ~ 'open: the sheet 399725, the ledger 0', 'the old figure, every claim under one name: red');
  return next ok(tests.ico_broken(r, i, v || jsonb_build_object('sums', s || '{"claims_accepted": 399725, "claims_refused": 0, "lost": 0}')) ~ 'accepted: the sheet 399725', '... refused and accepted in one sum: red');
  return next ok(tests.ico_broken(r, i, v || jsonb_build_object('sums', s || '{"lost": 0}')) ~ 'lost: the sheet 0, the ledger 125000', '... a refusal that is no loss: red');
  perform tests.clm_scancel(r, (a #>> '{settlement,id}')::uuid); select open_amount into o from public.purchase_claims where id = tests.tr_k(r, 'k2');
  perform tests.clm_settle(r, tests.clm_spl(tests.tr_k(r, 'k2'), 'accepted', 60)); perform tests.clm_settle(r, tests.clm_spl(tests.tr_k(r, 'k2'), 'rejected', 30));
  return next is((o, tests.ico_sums(tests.ico(r, i)), tests.ico_broken(r, i)), (109.89, 'goods 7500000, distributed 2980000, all 10480000, kept 10080280, claims_open 49725, claims_accepted 150000, claims_refused 200000, lost 200000, cents -5'::text, null::text), 'taken back, then 60 accepted and 30 refused');
end $$;

create or replace function tests.test_icx_02_all_lost()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('icx02@x.test'); x uuid := tests.tr_k(r, 'x'); b uuid := tests.tr_k(r, 'a'); v uuid; z jsonb;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 100, 10), tests.pin_l(b, 50, 40))); perform tests.frt_exp(r, v, 2680000, 'value');
  return next is((tests.ico_sums(tests.ico(r, v)), tests.ico_broken(r, v)), ('goods 7500000, distributed 2680000, all 10180000, kept 10180000, on_the_way 10180000'::text, null::text), 'nothing has arrived: all of it is ours, and on the way');
  perform tests.clm_post(r, tests.clm_pl(v, '[[1, 100], [2, 50]]', tests.frt_with('{"outcome": "accepted"}'))); z := tests.ico(r, v);
  return next is((tests.ico_sums(z), tests.ico_line(z, 1), tests.ico_line(z, 2), tests.ico_broken(r, v)), ('goods 7500000, distributed 2680000, all 10180000, claims_accepted 10180000'::text, '2500000 893333.33 -3393333.33 0 0 -'::text, '5000000 1786666.67 -6786666.67 0 0 -'::text, null::text), 'all of it lost and accepted: nothing kept, no cost of a unit');
  -- the freight not asked for, nothing left to take it; and an expense after all is lost
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10))); perform tests.frt_exp(r, v, 50000); perform tests.clm_new(r, v, '[[1, 10]]'); perform tests.frt_exp(r, v, 700);
  return next is((tests.ico_sums(tests.ico(r, v)), tests.ico_broken(r, v)), ('goods 250000, distributed 50700, all 300700, claims_open 250000, lost 50700'::text, null::text), 'its freight and a later expense are losses, no part of them refused');
end $$;

create or replace function tests.test_icx_03_a_local_purchase()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('icx03@x.test'); x uuid := tests.tr_k(r, 'x'); b uuid := tests.tr_k(r, 'a'); v uuid; z jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(b, 4, 50)), '{"extra_costs": [{"amount": 120, "paid_by": "supplier"}]}'); perform tests.frt_exp(r, v, 60, 'value'); z := tests.ico(r, v);
  return next is((tests.ico_sums(z), z #> '{invoice,is_import}', z #> '{invoice,incoterm}', tests.ico_broken(r, v)), ('goods 1200, extra 120, distributed 60, all 1380, kept 1380, on_the_way 1380'::text, 'false'::jsonb, 'null'::jsonb, null::text), 'a local one has a sheet too; the invoice''s own costs stand apart');
  perform tests.lat_note(r, v, '[[1, 10]]'); perform tests.clm_new(r, v, '[[2, 4]]'); z := tests.ico(r, v);
  return next is((select string_agg(concat_ws(' ', l ->> 'goods', l ->> 'extra', l ->> 'from_lost', l ->> 'claimed', l ->> 'total'), ' | ' order by o) from jsonb_array_elements(z -> 'lines') with ordinality q(l, o)), '1000.00 100.00 30.00 0 1180.00 | 200.00 20.00 -30.00 -200.00 0.00', 'the whole of an item lost: its costs moved to the other');
  return next is(tests.ico_broken(r, v), null, '...');
  perform tests.clm_ret(r, tests.clm_rl(v, '[[1, 4]]')); z := tests.ico(r, v);
  return next is((z #>> '{lines,0,left}', z #>> '{lines,0,kept}', z #>> '{lines,0,returned}', tests.ico_sums(z), tests.ico_broken(r, v)), ('-472.00'::text, '6'::text, '4'::text, 'goods 1200, extra 120, distributed 60, all 1380, kept 708, claims_open 200, returned 472'::text, null::text), 'four sent back');
  perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 60)); z := tests.ico(r, v);
  return next is((z #>> '{lines,0,credit}', z #>> '{lines,0,unit_cost}', tests.ico_sums(z), tests.ico_broken(r, v)), ('-60.00'::text, '108.0000'::text, 'goods 1200, extra 120, distributed 60, all 1380, kept 648, claims_open 200, credit 60, returned 472'::text, null::text), 'a price credit');
end $$;

create or replace function tests.test_icx_04_what_stands()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('icx04@x.test'), 'accm', 'accountant', 'main'); x uuid := tests.tr_k(r, 'x'); bi uuid := tests.tr_k(r, 'bi'); v uuid; d uuid; z jsonb; n uuid;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 12, 100))); perform tests.frt_exp(r, v, 120); d := tests.frt_exp(r, v, 60);
  return next is(tests.ico_sums(tests.ico(r, v)), 'goods 1200, distributed 180, all 1380, kept 1380, on_the_way 1380', 'two distributions'); perform tests.dst_cancel(r, d);
  return next is((tests.ico_sums(tests.ico(r, v)), tests.ico_broken(r, v)), ('goods 1200, distributed 120, all 1320, kept 1320, on_the_way 1320'::text, null::text), 'one cancelled: it counts no more');
  -- an expense of branch B on a shipment of MAIN, read from MAIN alone
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5122', 70, null, 'b'), null, 'value'))); z := tests.ico(r, v, 'accm');
  return next is((z -> 'kinds' -> 1, z #> '{lines,0,shares,1}', jsonb_array_length(z -> 'kinds'), z -> 'sums'), ('{"pct": 5.83, "amount": 70.00, "hidden": true}'::jsonb, '{"amount": 70.00, "hidden": true}'::jsonb, 2, tests.ico(r, v) -> 'sums'), 'an expense of a branch he cannot reach: its sum and nothing else of it');
  return next ok(strpos(z::text, '5122') = 0 and strpos(z::text, tests.dst_acc(r, '5122')::text) = 0, '... its kind is nowhere in the answer');
  -- two cartons of twelve at 1,200: the cost is of one carton
  n := tests.lat_buy(r, jsonb_build_array(tests.pin_l(bi, 2, 1200, jsonb_build_object('unit_id', r ->> 'carton'))));
  perform tests.frt_exp(r, n, 120); d := tests.clm_new(r, n, jsonb_build_array(jsonb_build_array(1, 6, jsonb_build_object('unit_id', r ->> 'piece'))));
  return next is((tests.ico_line(tests.ico(r, n), 1), tests.ico(r, n) #>> '{lines,0,short}', tests.ico_broken(r, n)), ('2400 120 -600 1920 1.5 1280.0000'::text, '0.5'::text, null::text), 'in the unit of the invoice: a carton and a half kept, 1,280 the carton');
  perform tests.clm_cancel(r, d);
  return next is((tests.ico_line(tests.ico(r, n), 1), tests.ico_sums(tests.ico(r, n)), tests.ico_broken(r, n)), ('2400 120 0 2520 2 1260.0000'::text, 'goods 2400, distributed 120, all 2520, kept 2520, on_the_way 2520'::text, null::text), 'the claim cancelled: as before it');
end $$;

create or replace function tests.test_icx_05_refusals()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('icx05@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid; i uuid; f text; z jsonb;
begin
  i := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 3, 10)))) ->> 'id')::uuid; perform tests.as_postgres(); v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100)));
  return next is(tests.lat_errs(tests.ico_err(r, i)), 'VALIDATION_FAILED invoice_id/not_later', 'goods that came in with their invoice');
  return next is((tests.ico_err(r, gen_random_uuid()) ->> 'code', tests.ico_err(r, null) ->> 'code'), ('NOT_FOUND'::text, 'NOT_FOUND'::text), 'one that is not there');
  f := tests.dst_print(r); perform tests.ico(r, v); perform tests.ixe(r); perform tests.ico_prof(r); perform tests.ico_card(r, x);
  return next is(tests.dst_print(r), f, 'the four reports write nothing');
  perform tests.pin_cancel(r, 'user', v); z := tests.ico_err(r, v);
  return next is(z #> '{detail,errors,0}', '{"field": "invoice_id", "code": "not_posted", "status": "cancelled"}'::jsonb, 'a cancelled purchase');
end $$;
