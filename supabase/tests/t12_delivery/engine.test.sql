-- T012 files 3 to 5: the engine with reservations, the guards and the reports, on private.reservation_move itself (the documents are in deliveries.test.sql).
--   dle_01 the arithmetic of a sale below zero, delivered, reversed and released (design §3.2): quantities, average, value, frozen parts
--   dle_02 allow_negative_stock = false judges the available; a delivery the physical; a batch both
--   dle_03 the guards: undo of an opening, cancel of a purchase, a price credit note, the item's identity, the stop of a warehouse, a count
--   dle_04 the reports, the alerts and the till
-- Helpers: tests.sinv_* (sales), tr_* / stk_* (inventory), prt_* (purchases_returns).

-- a draft invoice marked 'later': [[item key, qty], ..] from the main warehouse; the ids of its lines in order
create or replace function tests.dle_lines(r jsonb, p_lines jsonb)
returns uuid[] language plpgsql as $$
declare d uuid;
begin
  d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, (select jsonb_agg(tests.sinv_l(tests.tr_k(r, l ->> 0), (l ->> 1)::numeric, 50)) from jsonb_array_elements(p_lines) l)));
  perform tests.as_postgres();
  update public.sales_invoices set delivery_mode = 'later' where id = d;
  return (select array_agg(id order by line_no) from public.sales_invoice_lines where invoice_id = d);
end $$;
create or replace function tests.dle_mv(r jsonb, p_line uuid, p_kind text, p_qty numeric, p_batch uuid default null, p_amount numeric default null)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform set_config('role', 'postgres', true);
  v := private.reservation_move(tests.tr_k(r, 'company'), p_line, p_kind, p_qty, case when p_kind in ('reserve') then 'sales_invoice' else 'dle_test' end,
         (select invoice_id from public.sales_invoice_lines where id = p_line), p_line, now(), p_batch, p_amount);
  perform tests.as_postgres();
  return v;
end $$;
-- «physical/reserved/available average value» of an item in the main warehouse
create or replace function tests.dle_st(r jsonb, p_item uuid)
returns text language plpgsql stable as $$
declare w uuid := tests.tr_k(r, 'w');
begin
  return (select trim_scale((select coalesce(sum(qty), 0) from public.stock_balances where item_id = p_item and warehouse_id = w)) || '/'
              || trim_scale((select coalesce(sum(qty), 0) from public.stock_reserved where item_id = p_item and warehouse_id = w)) || '/'
              || trim_scale(private.stock_available(tests.tr_k(r, 'company'), w, p_item)) || ' ' || trim_scale(ic.avg_cost_base) || ' ' || ic.stock_value_base
            from public.item_costs ic where ic.item_id = p_item);
end $$;

create or replace function tests.test_dle_01_arithmetic()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.sinv_new('dle1@x.test'); x uuid := tests.tr_k(r, 'a'); l uuid; v jsonb; d uuid; s1 jsonb;
begin
  perform tests.stk_neg_off(tests.tr_k(r, 'company'), 'true');
  perform tests.stk_doc(tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), x, -100, null, null, 'sale');
  perform tests.stk_doc(tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), x, 3, 33.3333333333, null, 'purchase_receipt');
  l := (tests.dle_lines(r, '[["a",5]]'))[1];
  v := tests.dle_mv(r, l, 'reserve', 5);
  return next is((v ->> 'cost_amount')::numeric, 166.67, 'five sold, three here: 100.00 + 66.67');
  return next is(v #>> '{warnings,0,code}', 'NEGATIVE_STOCK', 'with the warning');
  return next is((v #>> '{warnings,0,detail,balance}')::numeric, -2::numeric, 'of the available');
  return next is(tests.dle_st(r, x), '3/5/-2 33.3333333333 -66.67', 'the goods are all here');
  perform tests.stk_doc(tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), x, 4, 40, null, 'purchase_receipt');
  return next is(tests.dle_st(r, x), '7/5/2 40 80.00', 'a receipt fills the deficit at its own cost');
  s1 := tests.dle_mv(r, l, 'deliver', 2);
  return next is((s1 ->> 'reserved_value')::numeric, 66.67, '166.67 x 2/5');
  return next is(tests.dle_st(r, x), '5/3/2 40 80.00', 'a delivery leaves the average and the value');
  return next is((tests.dle_mv(r, l, 'deliver', 1) ->> 'reserved_value')::numeric, 33.33, '100.00 x 1/3');
  perform tests.dle_mv(r, l, 'undeliver', 2, null, 66.67);
  return next is(tests.dle_st(r, x), '6/4/2 40 80.00', 'reversed');
  v := tests.dle_mv(r, l, 'release', 2, null, 66.67);
  return next is((v ->> 'reserved_value')::numeric, 66.67, '133.34 x 2/4');
  return next is(tests.dle_st(r, x), '6/2/4 36.6675 146.67', 'released: back into the average');
  return next is((tests.dle_mv(r, l, 'deliver', 2) ->> 'reserved_value')::numeric, 66.67, 'the last part takes the rest');
  return next is((select sold_qty || ' ' || delivered_qty || ' ' || cancelled_qty || ' ' || reserved_qty from public.sales_line_reservations where line_id = l), '5.000000 3.000000 2.000000 0.000000', 'the line');
  return next is((select k.cost_amount || ' ' || k.reserved_value from public.sales_line_reservation_costs k where line_id = l), '166.67 0.00', 'its frozen cost, and nothing left on 1143');
  return next is((select string_agg(m.move_type || ':' || trim_scale(m.qty) || ':' || c.cost_amount, ' ' order by m.created_at) from public.stock_moves m join public.stock_move_costs c on c.move_id = m.id
                    where m.item_id = x and m.move_type like 'delivery%'), 'delivery:-2:-66.67 delivery:-1:-33.33 delivery_reversal:2:66.67 delivery:-2:-66.67', 'the goods moved at the invoice''s cost');
  return next throws_ok(format('select private.reservation_move(%L, %L, ''deliver'', 1, ''dle_test'', gen_random_uuid(), null, now())', tests.tr_k(r, 'company'), l), 'P0001', null, 'no more than is reserved');
  return next throws_ok($q$update public.stock_reservation_moves set qty = qty$q$, 'P0001', 'STOCK_MOVE_IMMUTABLE', 'the ledger never changes');
end $t$;

create or replace function tests.test_dle_02_strict()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.sinv_new('dle2@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); m uuid := tests.tr_k(r, 'main');
  l uuid[]; e jsonb; b1 uuid; b2 uuid;
begin
  perform tests.stk_neg_off(c);
  l := tests.dle_lines(r, '[["a",70],["a",31]]');
  perform tests.dle_mv(r, l[1], 'reserve', 70);
  e := tests.inv_err(format('select private.reservation_move(%L, %L, ''reserve'', 31, ''sales_invoice'', gen_random_uuid(), null, now())', c, l[2]));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'the available is judged');
  return next is((e #>> '{detail,available}') || '/' || (e #>> '{detail,requested}'), '30/31', 'and named');
  foreach e in array array['"sale"'::jsonb, '"transfer_out"', '"manual_issue"', '"write_off"', '"purchase_return"'] loop
    return next is(tests.inv_err(format('select private.apply_stock_move(%L, %L, %L, %L, null, -31, null, %L, ''dle_test'', gen_random_uuid(), null, now())', c, m, w, a, e #>> '{}')) #>> '{detail,available}', '30', (e #>> '{}') || ': what is reserved is not taken');
  end loop;
  return next lives_ok(format('select private.apply_stock_move(%L, %L, %L, %L, null, -31, null, ''count_adjust'', ''dle_test'', gen_random_uuid(), null, now())', c, m, w, a), 'a count states what is there');
  return next is(tests.dle_st(r, a), '69/70/-1 10 -10.00', '... though it is less than is reserved');
  perform tests.dle_mv(r, l[1], 'deliver', 60);
  e := tests.inv_err(format('select private.reservation_move(%L, %L, ''deliver'', 10, ''dle_test'', gen_random_uuid(), null, now())', c, l[1]));
  return next is((e ->> 'code') || (e #>> '{detail,available}'), 'INSUFFICIENT_STOCK9', 'a delivery is judged on the goods');
  -- a tracked item: 10 + 10 in two batches, 12 reserved
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, t, 'DLB1', tests.dd_today() + 30) returning id into b1;
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, t, 'DLB2', tests.dd_today() + 60) returning id into b2;
  perform tests.stk_doc(c, m, w, t, 10, 5, b1, 'purchase_receipt'); perform tests.stk_doc(c, m, w, t, 10, 5, b2, 'purchase_receipt');
  l := tests.dle_lines(r, '[["t",12]]');
  perform tests.dle_mv(r, l[1], 'reserve', 12);
  e := tests.inv_err(format('select private.apply_stock_move(%L, %L, %L, %L, %L, -9, null, ''sale'', ''dle_test'', gen_random_uuid(), null, now())', c, m, w, t, b1));
  return next is(e -> 'detail', jsonb_build_object('item_id', t, 'warehouse_id', w, 'available', 8, 'requested', 9), 'the batch holds it, the warehouse does not');
  e := tests.inv_err(format('select private.assert_available(%L, %L, %L, 20)', c, w, t));
  return next is((e #>> '{detail,available}') || '/' || (e #>> '{detail,requested}'), '8/20', 'a split issue is judged whole');
  return next is(tests.inv_err(format('select private.reservation_move(%L, %L, ''deliver'', 5, ''dle_test'', gen_random_uuid(), null, now())', c, l[1])) #>> '{detail,errors,0,field}', 'batch_id', 'the batch is chosen at the delivery');
  perform tests.dle_mv(r, l[1], 'deliver', 10, b1);
  return next is(tests.dle_st(r, t), '10/2/8 5 40.00', 'taken from the batch');
end $t$;

create or replace function tests.test_dle_03_guards()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.sinv_new('dle3@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); m uuid := tests.tr_k(r, 'main');
  l uuid[]; e jsonb; v jsonb; pi uuid; x uuid; u uuid; op uuid; wc text; cn uuid;
begin
  perform tests.stk_neg_off(c, 'true');
  select code into wc from public.warehouses where id = w; select base_unit_id into u from public.items where id = a;
  -- an item that only ever was reserved keeps its identity
  insert into public.items (company_id, code, name_ar, base_unit_id, kind) values (c, 'DLN', 'لم يصل بعد', u, 'stock') returning id into x;
  insert into public.item_units (company_id, item_id, unit_id, factor) select c, x, u, 1 where not exists (select 1 from public.item_units where item_id = x);
  r := r || jsonb_build_object('x', x);
  l := tests.dle_lines(r, '[["x",4],["a",20]]');
  update public.sales_invoice_lines set warehouse_id = tests.tr_k(r, 'w2') where id = l[1];
  perform tests.dle_mv(r, l[1], 'reserve', 4);
  update public.sales_invoices set status = 'cancelled', draft_payments = null where id = (select invoice_id from public.sales_invoice_lines where id = l[1]);     -- no open document holds it
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.item_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', x, 'track_batches', true)));
  return next is(e -> 'detail', '{"field":"track_batches","reason":"has_moves"}'::jsonb, 'a reservation holds the item''s identity');
  e := tests.inv_err(format('select public.warehouse_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', tests.tr_k(r, 'w2'), 'is_active', false)));
  return next is(e -> 'detail' ->> 'reason', 'has_undelivered', 'a warehouse that owes goods is not stopped, though nothing is in it');
  -- an opening, then a reservation: no undo
  v := public.opening_stock_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(tests.os_row(wc, 'A1', (select name_ar from public.units where id = u), 7, 3))));
  op := coalesce(v ->> 'opening_id', v ->> 'id')::uuid;
  perform tests.as_postgres();
  perform tests.dle_mv(r, l[2], 'reserve', 20);
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.opening_stock_undo(%L, %L, ''خطأ'')', c, op));
  return next ok(e::text like '%later_move%', 'an opening with a later reservation is not undone: ' || e::text);
  -- a purchase whose goods are sold and still here is not cancelled
  perform tests.as_postgres();
  perform tests.stk_doc(c, m, w, a, -87, null, null, 'sale');
  perform tests.as_user(tests.tr_k(r, 'user'));
  r := r || jsonb_build_object('s1', public.supplier_upsert(c, '{"name":"مورد","currency":"SDG"}'::jsonb) -> 'id');
  v := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(a, 10, 12)));
  pi := (v ->> 'id')::uuid;
  perform tests.as_postgres();
  perform tests.stk_doc(c, m, w, a, -5, null, null, 'sale');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.purchase_invoice_cancel(%L, %L, ''خطأ'')', c, pi));
  return next is(e -> 'detail' ->> 'reason', 'consumed', 'goods that a customer bought do not go back: ' || e::text);
  -- a price credit note: the average is the value over what is available
  perform tests.as_postgres();
  return next is(tests.dle_st(r, a), '25/20/5 12 60.00', 'twenty-five here, twenty of them sold');
  return next lives_ok(format('select tests.prt_post(%L::jsonb, ''user'', %L::jsonb)', r, jsonb_build_object('invoice_id', pi, 'kind', 'price_credit', 'amount', 20, 'supplier_ref', 'CN-9')), 'a price credit note');
  perform tests.as_postgres();
  return next is(tests.dle_st(r, a), '25/20/5 10 50.00', 'takes the average down on the five available, not on the twenty-five here');
  -- a count below what is reserved
  perform tests.as_user(tests.tr_k(r, 'user'));
  cn := (public.stock_count_start(c, w, jsonb_build_object('item_ids', jsonb_build_array(a))) ->> 'id')::uuid;
  perform public.stock_count_record(c, cn, jsonb_build_array(jsonb_build_object('item_id', a, 'counted_qty', 18)));
  perform public.stock_count_submit(c, cn);
  v := public.stock_count_post(c, cn);
  return next is((select w2 -> 'detail' from jsonb_array_elements(v -> 'warnings') w2 where w2 ->> 'code' = 'BELOW_RESERVED'),
    jsonb_build_object('item_id', a, 'warehouse_id', w, 'physical', 18, 'reserved', 20), 'the count says it');
  perform tests.as_postgres();
end $t$;

create or replace function tests.test_dle_04_reports()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.sinv_new('dle4@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); l uuid[]; v jsonb; q jsonb;
begin
  perform tests.stk_neg_off(c, 'true');
  update public.items set min_stock = 40 where id = a;
  perform tests.as_user(tests.tr_k(r, 'user'));
  q := jsonb_build_object('item_id', a);
  return next is(public.report_low_stock(c, q) -> 'rows', '[]'::jsonb, '100 here, 40 at least: nothing low');
  l := tests.dle_lines(r, '[["a",70],["a",50]]');
  perform tests.dle_mv(r, l[1], 'reserve', 70);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.report_low_stock(c, q) #> '{rows,0}';
  return next is((v ->> 'qty')::numeric || '/' || (v ->> 'shortage')::numeric, '30.000000/10.000000', 'low: the available is judged');
  return next is((public.alerts_counts(c, '{}'::jsonb) ->> 'low_stock')::int, 1, 'and the bell');
  v := public.report_stock_balances(c, q || jsonb_build_object('warehouse_ids', jsonb_build_array(w))) #> '{rows,0}';
  return next is((v ->> 'qty')::numeric || '/' || (v ->> 'reserved')::numeric || '/' || (v ->> 'available')::numeric, '100.000000/70.000000/30.000000', 'the balances: three figures');
  v := public.report_stock_valuation(c, q);
  return next is((v #>> '{rows,0,value}') || ' ' || (v #>> '{totals,value}') || ' ' || (v #>> '{totals,reserved_value}'), '300.00 300.00 700.00', 'the value is the available''s; the rest is 1143''s');
  v := public.report_item_card(c, q) -> 'now';
  return next is((v ->> 'physical')::numeric || '/' || (v ->> 'reserved')::numeric || '/' || (v ->> 'available')::numeric, '100.000000/70.000000/30.000000', 'the card');
  return next is(public.report_negative_stock(c, q) -> 'rows', '[]'::jsonb, 'nothing negative');
  perform tests.dle_mv(r, l[2], 'reserve', 50);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.report_negative_stock(c, q) #> '{rows,0}';
  return next is((v ->> 'qty')::numeric || '/' || (v ->> 'available')::numeric, '100.000000/-20.000000', 'sold beyond what is here');
  perform tests.as_postgres();
end $t$;
