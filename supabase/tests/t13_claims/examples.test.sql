-- T013 PR 3: the worked examples of claims, line by line and to the piastre (pr3-brief 10, design §4.3). The numbers were worked by hand and by script before the run.
--   clx_01 A: 95 of 100 arrive; a claim, a part accepted, the rest refused, the refusal taken back, accepted
--   clx_02 B: a return, a price credit and a claim with tax and discount, down to zero
--   clx_03 C, E, F: a claim cancelled after a sale and a restock; after a sale given up before delivery; with everything in our own truck (ref 64)
--   clx_04 D, G: dollars; a line in two entries
--   clx_05 a settlement's tax and base, line by line: two lines on two tax accounts, accepted in four parts; the tax report beside them
--   clx_06 a claim after a price credit on an invoice whose lines have different taxes; its cancel
--   clx_07 design 7, 8b, 9 and the rows of 6k; a claim worth 0; free goods; nothing kept: a loss
--   clx_08 a claim posted accepted in one call, replayed; the first PRT of a branch; the claim of a paid invoice, refunded in cash, and what that holds (ref 55)
create or replace function tests.clx_5(r jsonb) returns text language sql stable as $$      -- 1141 of item x, 1144, 1156, 5111 since the fixture, what the supplier s1 is owed
  select concat_ws(' ', trim_scale(k.stock_value_base), tests.clm_bal(r, 'purchases_in_transit'), tests.clm_bal(r, 'supplier_claims'), trim_scale(tests.clm_bal(r, 'cogs') - (r ->> 'c0')::numeric),
           (select trim_scale(coalesce(sum(l.credit - l.debit), 0)) from public.journal_lines l where l.company_id = tests.tr_k(r, 'company') and l.party_type = 'supplier' and l.party_id = tests.tr_k(r, 's1')))
    from public.item_costs k where k.item_id = tests.tr_k(r, 'x') $$;
create or replace function tests.clx_new(p_email text) returns jsonb language plpgsql as $$
declare r jsonb := tests.his_co(p_email); begin return r || jsonb_build_object('c0', tests.clm_bal(r, 'cogs')); end $$;
create or replace function tests.clx_e(p_claim uuid) returns text language sql stable as $$ select tests.clm_entry(journal_entry_id) from public.purchase_claims where id = p_claim $$;
create or replace function tests.clx_s(p jsonb) returns text language sql stable as $$ select tests.clm_entry(journal_entry_id) from public.purchase_claim_settlements where id = (p #>> '{settlement,id}')::uuid $$;
create or replace function tests.clx_tax(r jsonb, p_name text, p_rate numeric, p_acc uuid default null, p_incl boolean default false)
returns uuid language plpgsql as $$ declare v uuid; begin perform tests.as_user(tests.tr_k(r, 'user'));
  v := (public.tax_upsert(tests.tr_k(r, 'company'), jsonb_build_object('name_ar', p_name, 'rate', p_rate, 'is_inclusive', p_incl) || case when p_acc is null then '{}'::jsonb else jsonb_build_object('account_in', p_acc) end) ->> 'id')::uuid; perform tests.as_postgres(); return v; end $$;
-- the tax report of today: the input tax, and the base taxed above 0
create or replace function tests.clx_rep(r jsonb) returns text language plpgsql as $$
declare v jsonb; begin perform tests.as_user(tests.tr_k(r, 'user')); v := public.report_tax(tests.tr_k(r, 'company'), jsonb_build_object('from', tests.dd_today(), 'to', tests.dd_today())); perform tests.as_postgres();
  return trim_scale((v #>> '{totals,input}')::numeric) || ' on ' || trim_scale((v #>> '{supplies,purchases,standard}')::numeric); end $$;

create or replace function tests.test_clx_01_local_claim()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx01@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; k uuid; p jsonb; s jsonb; q record; st text; sl text;
begin
  perform tests.tr_stock(r, 'w', 'x', 50, 100); perform tests.as_postgres();
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 100, 120)), '{"extra_costs": [{"amount": 1000, "paid_by": "cash"}]}');
  perform tests.lat_note(r, v, '[[1, 95]]'); perform tests.lat_sell(r, 'x', 80);
  return next is(tests.clx_5(r), '7777.59 650 0 9572.41 12000', 'after the sale 65 are left; 5 are awaited');
  perform tests.as_user(tests.tr_k(r, 'user')); st := (public.supplier_statement(c, tests.tr_k(r, 's1')) - 'generated_at')::text; perform tests.as_postgres();
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 5]]', '{"notes": " نقصت ٥ كراتين "}')); k := (p ->> 'id')::uuid;
  return next is(tests.clx_e(k), '1156:600.00:0.00,1141:34.21:0.00,5111:15.79:0.00,1144:0.00:650.00', 'the claim: goods 600; their carriage of 50 goes onto what arrived: 65 of the 95 are here');
  return next is(tests.clx_5(r), '7811.8 0 600 9588.2 12000', '... nothing is on the way, and he is owed as before');
  return next is((select trim_scale(avg_cost_base) from public.item_costs where item_id = x), 120.1815384615, 'the average');
  return next is(concat_ws(' ', p ->> 'number', p ->> 'status', p ->> 'receipt_status', p ->> 'amount', p ->> 'open_amount', p -> 'split', p -> 'warnings', p #>> '{lines,0,reason}'),
                 'CLM-MAIN-000001 open done 600.00 600.00 {"claimed": 600.00, "to_cogs": 15.79, "to_loss": 0.00, "to_transit": 0.00, "to_inventory": 34.21} [] missing', 'the answer: number, state, the split');
  perform tests.as_user(tests.tr_k(r, 'user')); return next is((public.supplier_statement(c, tests.tr_k(r, 's1')) - 'generated_at')::text, st, 'an open claim is no part of his statement'); perform tests.as_postgres();
  return next is((select party_snapshot ->> 'name' || notes from public.purchase_claims where id = k), 'مورد الخرطومنقصت ٥ كراتين', 'the supplier as he was; the note, trimmed');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 400, '{"supplier_ref": "CN-9"}'));
  return next is(tests.clx_s(s), '2111:400.00:0.00,1156:0.00:400.00', 'he accepts 400');
  return next is(concat_ws(' ', s ->> 'number', s ->> 'status', s ->> 'amount', s ->> 'open_amount', s #>> '{settlement,outcome}', s #>> '{settlement,line_no}'), 'CLM-MAIN-000001 open 600.00 200.00 accepted 1', '... 200 are open');
  return next is((select concat_ws(' ', x2.number, x2.kind, x2.status, x2.total, x2.supplier_ref, x2.warehouse_id, x2.freight_amount, x2.party_snapshot ->> 'name') from public.purchase_returns x2 where id = (s #>> '{settlement,purchase_return_id}')::uuid),
                 'PRT-MAIN-000001 claim_credit posted 400.00 CN-9 0.00 مورد الخرطوم', '... by a credit note in the series of the returns, the branch''s first');
  s := tests.clm_settle(r, tests.clm_spl(k, 'rejected'));
  return next is(tests.clx_s(s), '5113:200.00:0.00,1156:0.00:200.00', 'he refuses the rest: a loss');
  return next is((s ->> 'status', tests.clx_5(r)), ('settled'::text, '7811.8 0 0 9588.2 11600'::text), '... the claim is settled, he is owed 11,600');
  -- 5,000 + 13,000 = 7,811.80 + 9,588.20 + 200 + 400
  s := tests.clm_scancel(r, (s #>> '{settlement,id}')::uuid);
  return next is((s ->> 'status', s ->> 'open_amount', s #>> '{settlement,status}', tests.clm_bal(r, 'supplier_claims')), ('open'::text, '200.00'::text, 'cancelled'::text, 200::numeric), 'the refusal taken back: 200 open again');
  return next is((select tests.clm_entry(reversal_entry_id) from public.purchase_claim_settlements where id = (s #>> '{settlement,id}')::uuid), '5113:0.00:200.00,1156:200.00:0.00', '... by the mirror');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted'));
  return next is(tests.clx_s(s), '2111:200.00:0.00,1156:0.00:200.00', 'then he accepts it');
  return next is((s #>> '{settlement,line_no}', tests.clx_5(r)), ('3'::text, '7811.8 0 0 9588.2 11400'::text), 'he is owed 11,400');
  return next is(5000 + 13000::numeric, 7811.80 + 9588.20 + 600, 'what came in = the stock, the cost of sales and what he took back');
  return next is((select string_agg(line_no || outcome || status, ' ' order by line_no) from public.purchase_claim_settlements where claim_id = k), '1acceptedposted 2rejectedcancelled 3acceptedposted', 'the three settlements stay');
  return next is(tests.clm_broken(r), null, 'the invariants');
  return query select * from tests.pin_ties(c, 'claim: ');
end $$;

create or replace function tests.test_clx_02_down_to_zero()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx02@x.test'); x uuid := tests.tr_k(r, 'x'); t uuid; v uuid; p jsonb; k uuid; s jsonb; i0 numeric; k0 numeric := tests.clm_bal(r, 'tax_input');
begin
  t := tests.clx_tax(r, 'ض 17', 17);
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100, jsonb_build_object('discount', '0.1', 'tax_id', t)))); perform tests.lat_note(r, v, '[[1, 6]]');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '540 360 0 0 1053 153 room 1053', 'net 900, tax 153; six arrived');
  p := tests.clm_ret(r, tests.clm_rl(v, '[[1, 2]]'));
  return next is(tests.clm_entry((p ->> 'entry_id')::uuid), '2111:210.60:0.00,1141:0.00:180.00,1154:0.00:30.60', 'two back to him');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '360 360 0 0 842.4 122.4 room 842.4', '... 842.40 owed, and as much room');
  p := tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 70, 'tax_id', t));
  return next is(tests.clm_entry((p ->> 'entry_id')::uuid), '2111:81.90:0.00,1141:0.00:35.00,1144:0.00:35.00,1154:0.00:11.90', 'a credit of 70 and its tax: 4 awaited, 4 held');
  return next is((p -> 'cost_allocation')::text, jsonb_build_array(jsonb_build_object('item_id', x, 'share', 70.00, 'transit', 35.00, 'inventory', 35.00, 'cogs', 0.00))::text, '... said item by item');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '325 325 0 0 760.5 110.5 room 760.5', '... 760.50');
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 4]]')); k := (p ->> 'id')::uuid;
  return next is((p ->> 'amount', p ->> 'tax_amount', tests.clx_e(k)), ('325.00'::text, '55.25'::text, '1156:325.00:0.00,1144:0.00:325.00'::text), 'four that never came: 325, and 55.25 of tax to ask for');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '325 0 325 0 760.5 110.5 room 380.25', '... the room is what is left of the goods we hold');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 200));
  return next is(tests.clx_s(s), '2111:234.00:0.00,1156:0.00:200.00,1154:0.00:34.00', 'he accepts 200: its tax 34.00');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '325 0 125 0 526.5 76.5 room 380.25', '... and the room does not move: the claim was in it already');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 125));
  return next is(tests.clx_s(s), '2111:146.25:0.00,1156:0.00:125.00,1154:0.00:21.25', 'the rest: all the tax that is left, 21.25');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '325 0 0 0 380.25 55.25 room 380.25', '...');
  p := tests.clm_ret(r, tests.clm_rl(v, '[[1, 4]]'));
  return next is(tests.clm_entry((p ->> 'entry_id')::uuid), '2111:380.25:0.00,1141:0.00:325.00,1154:0.00:55.25', 'the last four back');
  return next is(tests.clx_5(r) || ' ' || tests.clm_bal(r, 'tax_input') || ' room ' || tests.clm_room(r, v), '0 0 0 0 0 0 room 0', 'nothing left anywhere');
  return next is(tests.clm_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_clx_03_cancelled()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx03@x.test'); h jsonb; f text; e jsonb; k uuid;
begin
  -- C = design 6d: 10 for 1,000, carriage 100; 8 arrive and are sold; claim 2; 8 bought at 100; the claim cancelled
  h := tests.his_run(tests.his_new(r, '[[0, 10, 100]]', 100), '[["R",1,8],["S",0,8],["C",1,2]]'); k := (h #>> '{docs,2,id}')::uuid;
  return next is(tests.clx_e(k), '1156:200.00:0.00,5111:20.00:0.00,1144:0.00:220.00', 'C: all that arrived is sold: the carriage of the lost two is a cost of sales');
  h := tests.his_run(h, '[["B",0,8,100],["X",2]]');
  return next is((select tests.clm_entry(reversal_entry_id) || ' ' || coalesce(adjust_entry_id::text, '-') from public.purchase_claims where id = k), '1156:0.00:200.00,5111:0.00:20.00,1144:220.00:0.00 -', '... cancelled: from where it is, though 8 others were bought');
  return next is((tests.his_fig(h), tests.his_1144(h)), ('800 / 880'::text, 220::numeric), '... stock 800, cost of sales 880, 220 awaited');
  -- E: 12 at 100, carriage 120; 10 arrive; 5 sold and not delivered; claim 2; the other 5 sold; 2 of the first five given up; the claim cancelled
  h := tests.his_run(tests.his_new(r, '[[0, 12, 100]]', 120), '[["R",1,10],["U",0,5],["C",1,2],["S",0,5],["G",1,2],["X",2]]'); k := (h #>> '{docs,2,id}')::uuid;
  return next is(tests.clx_e(k), '1156:200.00:0.00,1141:10.00:0.00,5111:10.00:0.00,1144:0.00:220.00', 'E: the carriage 10 / 10');
  return next is((select tests.clm_entry(adjust_entry_id) from public.purchase_claims where id = k), '1141:10.00:0.00,5111:0.00:10.00', '... comes back 0 off stock, 20 off the cost of sales');
  return next is((tests.his_fig(h), tests.his_1144(h)), ('220 / 880'::text, 220::numeric), '... as if the claim had never been');
  -- F: all of it in our truck
  h := tests.his_run(tests.his_new(r, '[[0, 12, 100]]', 120), '[["R",1,10],["C",1,2],["T",0,10]]'); k := (h #>> '{docs,1,id}')::uuid;
  f := tests.clm_print(r); e := tests.clm_cerr(r, k);
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'own_transit', 'item_id', h -> 'x' -> 0)), 'F, ref 64: everything we have of it is in our own truck');
  return next is(tests.clm_print(r), f, '... nothing is written');
  h := tests.his_run(h, '[["I",2],["X",1]]');
  return next is((select tests.clm_entry(reversal_entry_id) || ' ' || coalesce(adjust_entry_id::text, '-') from public.purchase_claims where id = k), '1156:0.00:200.00,1141:0.00:20.00,1144:220.00:0.00 -', '... the truck unloaded: 20 off stock');
  return next is((tests.his_fig(h), tests.clm_broken(r)), ('1100 / 0'::text, null::text), '... 10 at 110');
end $$;

create or replace function tests.test_clx_04_dollars()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx04@x.test'); x uuid := tests.tr_k(r, 'x'); y uuid := tests.tr_k(r, 'y'); v uuid; p jsonb; k uuid; s jsonb; i int; w text := ''; b1 uuid; b2 uuid;
begin
  -- 6 units for 10.00 USD (6 x 1.6667 = 10.0002) at 2,500.55
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 6, 1.6667)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55)); perform tests.lat_note(r, v, '[[1, 4]]');
  return next is((select trim_scale(stock_value_base) from public.item_costs where item_id = x), 16670.33, 'D: four of six: 16,670.33');
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]')); k := (p ->> 'id')::uuid;
  return next is((p ->> 'amount', p ->> 'currency', tests.clx_e(k)), ('3.33'::text, 'USD'::text, '1156:8326.83:0.00,5515:8.34:0.00,1144:0.00:8335.17'::text), 'the last two: 3.33 USD = 8,326.83 against 8,335.17 on the way: 8.34 of rounding, bound 25.05');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted'));
  return next is(tests.clx_s(s), '2111:8326.83:0.00:USD 3.33,1156:0.00:8326.83', 'accepted at the invoice''s rate: no exchange difference');
  return next is((select (sum(case when l.credit > 0 then l.amount_currency else - l.amount_currency end)::numeric(20, 2), sum(l.credit - l.debit)::numeric(20, 2))::text from public.journal_lines l where l.party_id = tests.tr_k(r, 's2')), '(6.67,16678.67)', 'he is owed 6.67 USD');
  -- N1a: six claims of one unit of the same purchase add up to it; G: two entries of one line in one claim, and one line in two batches
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 6, 1.6667)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55));
  for i in 1 .. 6 loop w := w || (tests.clm_post(r, tests.clm_pl(v, '[[1, 1]]')) ->> 'amount') || ' '; end loop;
  return next is(w, '1.67 1.66 1.67 1.67 1.66 1.67 ', 'N1a: six claims of one: 10.00 and not 10.02');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 6, 1.6667)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55));
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 1], [1, 1, {"reason": "damaged"}]]'));
  return next is(concat_ws(' ', p #>> '{lines,0,net}', p #>> '{lines,1,net}', p ->> 'amount'), '1.67 1.66 3.33', 'G: one missing and one damaged of a line: 1.67 + 1.66');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(y, 6, 1.6667)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55));
  perform tests.lat_note(r, v, '[[1, 1, {"batch_no": "B1", "expiry_date": "2031-01-31"}], [1, 1, {"batch_no": "B2", "expiry_date": "2031-01-31"}]]');
  select id into b1 from public.batches where item_id = y and batch_no = 'B1'; select id into b2 from public.batches where item_id = y and batch_no = 'B2';
  p := tests.clm_ret(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 1, jsonb_build_object('batch_id', b1)), jsonb_build_array(1, 1, jsonb_build_object('batch_id', b2)))));
  return next is(concat_ws(' ', p #>> '{lines,0,net}', p #>> '{lines,1,net}', p ->> 'total', p #>> '{lines,1,batch_id}' = b2::text), '1.67 1.66 3.33 t', '... and one of each batch, returned: the same');
  -- N1b
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 6, 1.6667)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55)); perform tests.lat_note(r, v, '[[1, 4]]');
  w := tests.clm_ret(r, tests.clm_rl(v, '[[1, 4]]')) ->> 'total'; for i in 1 .. 2 loop w := w || ' ' || (tests.clm_post(r, tests.clm_pl(v, '[[1, 1]]')) ->> 'amount'); end loop;
  return next is((w, tests.clm_broken(r)), ('6.67 1.66 1.67'::text, null::text), 'N1b: a return of 4, claims of 1 and 1');
end $$;

-- an entry whose lines stand in the order of their accounts' codes, but for the first (two tax accounts come in the order of their ids)
create or replace function tests.clx_byc(e text) returns text language sql immutable as $$ select string_agg(x, ',' order by n > 1, x collate "C") from unnest(string_to_array(e, ',')) with ordinality q(x, n) $$;
create or replace function tests.test_clx_05_settled_in_parts()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx05@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); g uuid; ax uuid; ay uuid; tx uuid; ty uuid; v uuid; k uuid; s jsonb; a numeric; i int := 0; w text[] := '{}'; t uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); select id into g from public.accounts where company_id = c and code = '115';
  ax := (public.account_upsert(c, jsonb_build_object('code', '1158', 'name_ar', 'ضريبة س', 'type', 'asset', 'parent_id', g)) ->> 'id')::uuid; ay := (public.account_upsert(c, jsonb_build_object('code', '1159', 'name_ar', 'ضريبة ص', 'type', 'asset', 'parent_id', g)) ->> 'id')::uuid;
  tx := tests.clx_tax(r, 'س', 17, ax); ty := tests.clx_tax(r, 'ص', 17, ay);
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 1, 100, jsonb_build_object('tax_id', tx)), tests.pin_l(x, 1, 100, jsonb_build_object('tax_id', ty))), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55));
  k := tests.clm_new(r, v, '[[1, 1], [2, 1]]');
  foreach a in array array[50.10, 50.10, 50.10, 49.70] loop
    s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', a)); w := w || tests.clx_byc(tests.clx_s(s));
  end loop;
  return next is(w[1], '2111:146582.24:0.00:USD 58.62,1156:0.00:125277.56,1158:0.00:10652.34,1159:0.00:10652.34', '50.10 and 8.52 of tax');
  return next is(w[2], '2111:146582.24:0.00:USD 58.62,1156:0.00:125277.55,1158:0.00:10652.35,1159:0.00:10652.35,5515:0.01:0.00', 'another');
  return next is(w[3], '2111:146557.24:0.00:USD 58.61,1156:0.00:125277.56,1158:0.00:10652.34,1159:0.00:10627.33,5515:0.00:0.01', 'another: 4.26 and 4.25');
  return next is(w[4], '2111:145406.98:0.00:USD 58.15,1156:0.00:124277.33,1158:0.00:10552.32,1159:0.00:10577.33', 'the last: all that is left');
  return next is((select string_agg(q.code || ' ' || q.b, ' ' order by q.code) from (select z.code, trim_scale(sum(l.debit - l.credit)) as b from public.journal_lines l join public.accounts z on z.id = l.account_id where l.company_id = c and z.code in ('1156', '1158', '1159', '5515') group by z.code) q),
                 '1156 0 1158 0 1159 0 5515 0', 'the parts are the whole, on every account');
  return next is((select string_agg((y ->> 'net') || '+' || (y ->> 'tax') || '=' || (y ->> 'tax_base'), ' ' order by q.line_no, n) from public.purchase_claim_settlements q cross join lateral jsonb_array_elements(q.line_shares) with ordinality z(y, n) where q.claim_id = k),
                 '25.05+4.26=10652.34 25.05+4.26=10652.34 25.05+4.26=10652.35 25.05+4.26=10652.35 25.05+4.26=10652.34 25.05+4.25=10627.33 24.85+4.22=10552.32 24.85+4.23=10577.33', 'each settlement keeps its lines'' shares');
  -- the tax report: A 100 + 17, B 100 without tax; 100 accepted
  return next is(tests.clx_rep(r), '0 on -0.02', 'the report: all of it came back; its base is rounded once for each document, four against one: 2 piastres');
  r := tests.clx_new('clx05b@x.test'); x := tests.tr_k(r, 'x'); t := tests.clx_tax(r, 'ض 17', 17);
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 1, 100, jsonb_build_object('tax_id', t)), tests.pin_l(x, 1, 100))); k := tests.clm_new(r, v, '[[1, 1], [2, 1]]');
  return next is(tests.clx_rep(r), '17 on 100', 'an open claim changes neither the tax nor its base');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 100));
  return next is((tests.clx_rep(r), tests.clx_s(s)), ('8.5 on 50'::text, '2111:108.50:0.00,1156:0.00:100.00,1154:0.00:8.50'::text), 'half accepted: 8.50 on 50');
  perform tests.clm_scancel(r, (s #>> '{settlement,id}')::uuid);
  return next is(tests.clx_rep(r), '17 on 100', 'taken back: as before');
  perform tests.clm_settle(r, tests.clm_spl(k, 'rejected'));
  return next is((tests.clx_rep(r), tests.clm_broken(r)), ('17 on 100'::text, null::text), 'a refusal changes nothing: the tax stays as the invoice set it');
end $$;

create or replace function tests.test_clx_06_after_a_price_credit()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx06@x.test'); x uuid := tests.tr_k(r, 'x'); t uuid := tests.clx_tax(r, 'ض 17', 17); v uuid; k uuid; f text; g text;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100, jsonb_build_object('tax_id', t)), tests.pin_l(x, 10, 100)));
  perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 100));
  f := tests.clx_5(r) || tests.clm_bal(r, 'rounding');
  k := tests.clm_new(r, v, '[[1, 10]]');
  return next is(tests.clx_e(k), '1156:946.08:0.00,5111:3.92:0.00,1144:0.00:950.00', 'the credit is netted by gross value in his money and by net value in stock: 3.92 to the cost of sales, above the bound of 0.06');
  perform tests.clm_cancel(r, k);
  return next is((tests.clx_5(r) || tests.clm_bal(r, 'rounding'), tests.clm_broken(r)), (f, null::text), 'cancelled: all three back to the piastre');
  -- both D2 orders, 10 x 100: credit 100 then claim 2 then return 8; claim 2 then credit 100 then return 8
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); perform tests.lat_note(r, v, '[[1, 8]]');
  perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 100)); g := tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]')) ->> 'amount';
  return next is(g || ' ' || (tests.clm_ret(r, tests.clm_rl(v, '[[1, 8]]')) ->> 'total'), '180.00 720.00', 'the credit first: 100 + 180 + 720');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); perform tests.lat_note(r, v, '[[1, 8]]');
  g := tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]')) ->> 'amount'; perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 100));
  return next is(g || ' ' || (tests.clm_ret(r, tests.clm_rl(v, '[[1, 8]]')) ->> 'total'), '200.00 700.00', 'the claim first: 200 + 100 + 700');
  -- room (design 3.6): 1,000; a claim of 200 accepted; a return of 300: 500, not 300
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); perform tests.lat_note(r, v, '[[1, 8]]');
  perform tests.clm_new(r, v, '[[1, 2]]', '{"outcome": "accepted"}'); perform tests.clm_ret(r, tests.clm_rl(v, '[[1, 3]]'));
  return next is((tests.clm_room(r, v), tests.clm_broken(r)), (500::numeric, null::text), 'the room: 1,000 - 300 - 200; an accepted claim is counted once');
end $$;

create or replace function tests.test_clx_07_more()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx07@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); a uuid := tests.tr_k(r, 'a'); t uuid; v uuid; k uuid; p jsonb; s jsonb; s2 jsonb; q record; h jsonb; b0 text;
begin
  -- design 7: a whole line lost; its 300 of carriage goes to the other line
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(a, 10, 300)), '{"extra_costs": [{"amount": 400, "paid_by": "supplier"}]}'); perform tests.lat_note(r, v, '[[1, 10]]');
  k := tests.clm_new(r, v, '[[2, 10]]');
  return next is((tests.clx_e(k), (select trim_scale(avg_cost_base) from public.item_costs where item_id = x), tests.clm_bal(r, 'purchases_in_transit')), ('1156:3000.00:0.00,1141:300.00:0.00,1144:0.00:3300.00'::text, 140::numeric, 0::numeric), '7: all of B lost: A is 10 at 140');
  perform tests.clm_cancel(r, k); return next is((tests.clm_bal(r, 'purchases_in_transit'), (select trim_scale(avg_cost_base) from public.item_costs where item_id = x)), (3300::numeric, 110::numeric), '... found again: 3,300 awaited, A at 110');
  -- everything lost: the carriage is a loss
  k := (tests.clm_post(r, tests.clm_pl(tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 2, 50)), '{"extra_costs": [{"amount": 30, "paid_by": "supplier"}]}'), '[[1, 2]]')) ->> 'id')::uuid;
  return next is((tests.clx_e(k), (select count(*)::int from public.purchase_cost_spreads where source_id = k)), ('1156:100.00:0.00,5113:30.00:0.00,1144:0.00:130.00'::text, 0), 'nothing kept and nothing awaited: 30 to the losses, and no share to undo');
  perform tests.clm_cancel(r, k); return next is((select tests.clm_entry(reversal_entry_id) || ' ' || coalesce(adjust_entry_id::text, '-') from public.purchase_claims where id = k), '1156:0.00:100.00,5113:0.00:30.00,1144:130.00:0.00 -', '... cancelled: the mirror alone');
  -- some of the line is awaited still: its carriage stays with it
  k := tests.clm_new(r, tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 10, 10)), '{"extra_costs": [{"amount": 50, "paid_by": "supplier"}]}'), '[[1, 4]]');
  return next is(tests.clx_e(k), '1156:40.00:0.00,1144:20.00:0.00,1144:0.00:60.00', '... with 6 still awaited the carriage goes onto them, on 1144');
  -- design 8b: tax and discount, accepted in two parts
  t := tests.clx_tax(r, 'ض 17', 17); v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 10, 100, jsonb_build_object('discount', '0.1', 'tax_id', t)))); perform tests.lat_note(r, v, '[[1, 6]]');
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 4]]')); k := (p ->> 'id')::uuid; s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 200)); s2 := tests.clm_settle(r, tests.clm_spl(k, 'accepted'));
  return next is(concat_ws(' ', p ->> 'amount', p ->> 'tax_amount', tests.clx_s(s), tests.clx_s(s2)), '360.00 61.20 2111:234.00:0.00,1156:0.00:200.00,1154:0.00:34.00 2111:187.20:0.00,1156:0.00:160.00,1154:0.00:27.20', '8b: 200 with 34.00, then 160 with 27.20');
  -- design 9 by a claim: 4 of the 65 in our truck: the same 34.21 and 15.79 as in example A
  h := tests.his_run(tests.his_new(r, '[[0, 100, 120]]', 1000, '[50, 100]'), '[["R",1,95],["S",0,80],["T",0,4],["C",1,5]]');
  return next is(tests.clx_e((h #>> '{docs,3,id}')::uuid), '1156:600.00:0.00,1141:34.21:0.00,5111:15.79:0.00,1144:0.00:650.00', '9: what is in our own truck is still ours');
  -- free goods: worth 0, settled at once; nothing moves, so there is no entry; it may be cancelled
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 5, 0), tests.pin_l(x, 5, 20))); p := tests.clm_post(r, tests.clm_pl(v, '[[1, 5]]', '{"outcome": "accepted"}')); k := (p ->> 'id')::uuid;
  return next is(concat_ws(' ', p ->> 'status', p ->> 'amount', p -> 'entry_id', p -> 'settlement', p ->> 'receipt_status', (select count(*) from public.purchase_claim_settlements where claim_id = k)), 'settled 0.00 null null none 0', 'free goods: settled at once, no entry, no settlement, no credit note');
  return next is(tests.lat_errs(tests.clm_serr(r, tests.clm_spl(k, 'accepted'))), 'VALIDATION_FAILED claim_id/not_open', '... nothing to settle');
  return next is(tests.clm_cancel(r, k) ->> 'status', 'cancelled', '... and it is cancelled');
  -- only free goods are left: carriage of the lost line goes by quantity
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(a, 4, 0), tests.pin_l(x, 5, 20)), '{"extra_costs": [{"amount": 9, "paid_by": "supplier"}]}'); perform tests.lat_note(r, v, '[[1, 4]]'); k := tests.clm_new(r, v, '[[2, 5]]');
  return next is((select trim_scale(received_amount) from public.purchase_cost_spreads where source_id = k), 9::numeric, 'only free goods are kept: the carriage goes onto them');
  -- the rows of the design's 6k
  for q in select * from (values (1, '[["R",1,5],["R",1,5],["C",1,2],["V",0],["S",0,2],["X",2]]'::jsonb, '330 / 220', 770), (2, '[["R",1,10],["S",0,8],["B",0,10,110],["C",1,2],["K",2],["X",3]]', '220 / 880', 220), (3, '[["R",1,10],["C",1,2],["W",0,3],["G",2,3],["X",1]]', '1100 / 0', 220),
             (4, '[["R",1,10],["C",1,2],["S",0,5],["G",2,2],["X",1]]', '770 / 330', 220), (5, '[["R",1,10],["S",0,5],["C",1,2],["G",1,2],["X",2]]', '770 / 330', 220), (6, '[["R",1,10],["U",0,5],["C",1,2],["S",0,5],["G",1,2],["X",2]]', '220 / 880', 220)) z(n, ops, fig, t) order by 1 loop
    h := tests.his_run(tests.his_new(r, '[[0, 12, 100]]', 120), q.ops);
    return next is((tests.his_fig(h), tests.his_1144(h)), (q.fig, q.t::numeric), format('6k row %s: %s', q.n, q.ops));
  end loop;
  -- goods delivered later and brought back undelivered do not move the pool: delivery and its reversal are no sale
  h := tests.his_run(tests.his_new(r, '[[0, 12, 100]]', 120), '[["R",1,10],["U",0,4],["C",1,2]]');
  p := tests.clx_deliver(r, (h #>> '{docs,1,id}')::uuid, 4);
  h := tests.his_run(h, '[["X",2]]');
  return next is((tests.his_fig(h), tests.clm_broken(r)), ('660 / 440'::text, null::text), 'a delivery and its reversal between them: 6 at 110');
end $$;
-- delivers what a customer bought, and takes the delivery note back
create or replace function tests.clx_deliver(r jsonb, p_inv uuid, p_q numeric)
returns jsonb language plpgsql as $$
declare v jsonb; c uuid := tests.tr_k(r, 'company'); l uuid := tests.sret_lid(p_inv);
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.delivery_note_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', p_inv, 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(jsonb_build_object('invoice_line_id', l, 'qty', p_q))));
  perform public.delivery_note_reverse(c, (v ->> 'id')::uuid, 'خطأ', gen_random_uuid()); perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.test_clx_08_accepted_at_once()
returns setof text language plpgsql as $$
declare r jsonb := tests.clx_new('clx08@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; k jsonb; k2 jsonb; b jsonb; f text; s uuid; ret uuid; vch jsonb; box numeric; e jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); perform tests.lat_note(r, v, '[[1, 7]]');
  -- the invoice is paid whole before the goods are known to be lost
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', r ->> 's1', 'cash_account_id', r ->> 'box', 'amount', 1000)); perform tests.as_postgres();
  b := tests.clm_pl(v, '[[1, 3]]', '{"outcome": "accepted", "supplier_ref": "ق 7"}'); k := tests.clm_post(r, b); s := (k #>> '{settlement,id}')::uuid; ret := (k #>> '{settlement,purchase_return_id}')::uuid;
  return next is((select string_agg(e2.source_type || ' ' || tests.clm_entry(e2.id), ' | ' order by e2.number) from public.journal_entries e2 where e2.source_id in ((k ->> 'id')::uuid, ret)), 'purchase_claim 1156:300.00:0.00,1144:0.00:300.00 | purchase_return 2111:300.00:0.00,1156:0.00:300.00', 'claimed and accepted in one call, through 1156 all the same');
  return next is((select (x2.number, x2.request_id = (b ->> 'request_id')::uuid, x2.request_hash = q.request_hash, z.request_hash = q.request_hash)::text from public.purchase_returns x2, public.purchase_claims q, public.purchase_claim_settlements z where x2.id = ret and q.id = (k ->> 'id')::uuid and z.id = s), '(PRT-MAIN-000001,t,t,t)', 'the branch''s first credit note has the prefix PRT; the request id and hash are the claim''s own');
  f := tests.clm_print(r); k2 := tests.clm_post(r, b);
  return next is((k2 - 'replayed', k2 ->> 'replayed', tests.clm_print(r)), (k, 'true'::text, f), 'the same request again: the same answer, nothing written');
  return next is(k ->> 'status', 'settled', 'settled');
  -- he owes us 300: refunded in cash; that voucher holds the settlement
  perform tests.as_user(tests.tr_k(r, 'user'));
  vch := public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box', 'amount', 300, 'party_type', 'supplier', 'party_id', r ->> 's1', 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', ret, 'amount', 300))));
  perform public.voucher_post(c, (vch ->> 'id')::uuid); perform tests.as_postgres();
  select number into f from public.vouchers where id = (vch ->> 'id')::uuid;
  return next is(tests.clm_scerr(r, s), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'has_settlements', 'numbers', jsonb_build_array(f))), 'ref 55: the refund first, by its number');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.voucher_cancel(c, (vch ->> 'id')::uuid, 'سبب'); perform tests.as_postgres();
  k2 := tests.clm_scancel(r, s);
  return next is((k2 ->> 'status', (select status || ' ' || (reversal_entry_id is not null) || ' ' || cancel_reason from public.purchase_returns where id = ret), tests.clm_bal(r, 'supplier_claims')), ('open'::text, 'cancelled true وافق المورد'::text, 300::numeric), '... then the settlement is cancelled, and its credit note with it');
  perform tests.as_user(tests.tr_k(r, 'user'));
  vch := public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box', 'amount', 300, 'party_type', 'supplier', 'party_id', r ->> 's1', 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', ret, 'amount', 300))));
  return next is(tests.lat_errs(tests.inv_err(format('select public.voucher_post(%L, %L)', c, vch ->> 'id'))), 'VALIDATION_FAILED 1.allocations/not_open', 'a cancelled credit note is refunded no more');
  perform tests.as_postgres();
  return next is((select party_snapshot from public.purchase_returns where id = ret), (select party_snapshot from public.purchase_claims where id = (k ->> 'id')::uuid), 'the supplier on it is as he was');
  return next is(tests.lat_broken(r), null, 'the invariants');
end $$;
