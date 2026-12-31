-- T013 PR 2: the worked examples of the design, line by line and to the cent (T013-design.md §4.3). The numbers were worked by hand before the run.
--   lat_01 example 1: local, 100 at 120 with 1,000 of carriage; 40 received, 30 sold, 60 received, reversed
--   lat_02 example 3a: cents; a line's last units take all that is left
--   lat_03 example 5a: sold before it came
--   lat_04 examples 8a and N4: discount and tax; the rounding of dollars, its bound, and a planted fault refused
--   lat_05 example N5: a carton of 12 received 4 + 4 + 4
--   lat_06 example 4: a receipt reversed after its cost changed (the late cost of the later part of T013, planted by hand)
--   lat_07 example N3: at once and later, the two prices of the same purchase
create or replace function tests.test_lat_01_example_1()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat01@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; n uuid; p jsonb; m record; c0 numeric;
begin
  perform tests.tr_stock(r, 'w', 'x', 50, 100); perform tests.as_postgres();
  c0 := tests.stk_key_balance(c, 'cogs');
  p := tests.pin_posted(r, tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 100, 120)), '{"extra_costs": [{"amount": 1000, "paid_by": "cash"}], "expected_arrival_date": "2031-02-03"}')); v := (p ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is(concat_ws(' ', p ->> 'receipt_mode', p ->> 'receipt_status', p ->> 'expected_arrival_date', p -> 'price_suggestions', p -> 'warnings'), 'later none 2031-02-03 [] []', 'posted: nothing received yet');
  return next is(tests.pin_entry(c, 'purchase_invoice', v), '1144:13000.00:0.00,2111:0.00:12000.00,1111:0.00:1000.00', 'Dr 1144 13,000 / Cr 2111 12,000, the box 1,000');
  return next is(tests.lat_fig(r), '5000 | V 5000 Q 50 A 100 | 1144 13000', 'no goods moved, no average moved');
  return next is(((select count(*)::int from public.stock_moves where source_id = v), (select count(*)::int from public.receipt_notes where invoice_id = v)), (0, 0), 'no move and no paper');
  p := tests.lat_npost(r, 'user', tests.lat_np(r, v, '[[1, 40]]', '{"delivered_by": "  سائق المورد ", "notes": " "}')); n := (p ->> 'id')::uuid;
  return next is(tests.pin_entry(c, 'receipt_note', n), '1141:5200.00:0.00,1144:0.00:5200.00', '40: goods 4,800 and carriage 400');
  return next is(tests.lat_fig(r), '10200 | V 10200 Q 90 A 113.3333333333 | 1144 7800', '... the average moves now');
  return next is(concat_ws(' ', p ->> 'number', p ->> 'kind', p ->> 'status', p ->> 'receipt_status', p #>> '{lines,0,remaining}', p #>> '{lines,0,qty}'), 'GRN-MAIN-000001 later posted partial 60 40', 'the answer');
  return next is((select (delivered_by, notes, note_date = tests.dd_today(), created_by = tests.tr_k(r, 'user'))::text from public.receipt_notes where id = n), '("سائق المورد",,t,t)', 'who brought it, trimmed; an empty note is none');
  return next is(p -> 'price_suggestions' -> 0 ->> 'old_cost', '100.0000', 'who sees cost is told the item''s cost changed: from 100');
  return next is(p -> 'price_suggestions' -> 0 ->> 'new_cost', '113.3333', '... to 113.3333');
  return next is((select trim_scale(last_cost_base) from public.item_costs where item_id = x), 130::numeric, 'the last cost of the item is what came: 5,200 / 40');
  perform tests.lat_sell(r, 'x', 30);
  return next is((tests.lat_fig(r), tests.stk_key_balance(c, 'cogs') - c0), ('6800 | V 6800 Q 60 A 113.3333333333 | 1144 7800'::text, 3400::numeric), '30 sold: 3,400');
  n := tests.lat_note(r, v, '[[1, 60]]');
  return next is((tests.pin_entry(c, 'receipt_note', n), tests.lat_fig(r)), ('1141:7800.00:0.00,1144:0.00:7800.00'::text, '14600 | V 14600 Q 120 A 121.6666666667 | 1144 0'::text), 'the last 60 take all that is left');
  return next is((select (status, trim_scale(ordered_qty), trim_scale(received_qty))::text from public.purchase_invoice_receipts where invoice_id = v), '(done,100,100)', 'received');
  p := tests.lat_rev(r, n);
  return next is(concat_ws(' ', p ->> 'status', p ->> 'receipt_status', tests.lat_fig(r)), ('reversed partial 6800 | V 6800 Q 60 A 113.3333333333 | 1144 7800'), 'reversed: as before that note');
  select * into m from public.receipt_notes where id = n;
  return next is(((select string_agg(a.code || ':' || l.debit::numeric(20, 2) || ':' || l.credit::numeric(20, 2), ',' order by l.line_no) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = m.reversal_entry_id), m.adjust_entry_id, m.number, m.reverse_reason, m.reverse_date),
                 ('1141:0.00:7800.00,1144:7800.00:0.00'::text, null::uuid, 'GRN-MAIN-000002'::text, 'وصلت خطأ'::text, tests.dd_today()), 'Dr 1144 / Cr 1141, nothing to adjust; the note keeps its number');
  return next is(tests.lat_broken(r), null, 'the invariants');
  return query select * from tests.pin_ties(c, 'example 1: ');
end $$;

create or replace function tests.test_lat_02_example_3a()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat02@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid; a uuid; b uuid; d uuid;
begin
  -- 3 units for 100.00 (a price of 100 / 3 has too many places: 33.3334 x 3 = 100.0002, printed 100.00), carriage 10.00
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 3, 33.3334)), '{"extra_costs": [{"amount": 10, "paid_by": "supplier"}]}');
  return next is(tests.lat_1144(r), 110.00, 'three for 100.00 and 10.00');
  a := tests.lat_note(r, v, '[[1, 1]]');
  return next is((select (goods_amount, expense_amount)::text from public.receipt_note_line_costs k join public.receipt_note_lines l on l.id = k.note_line_id where l.note_id = a), '(33.33,3.33)', 'one: 33.33 + 3.33');
  return next is(tests.pin_entry(c, 'receipt_note', a), '1141:36.66:0.00,1144:0.00:36.66', '... 36.66');
  b := tests.lat_note(r, v, '[[1, 1]]');
  return next is(tests.pin_entry(c, 'receipt_note', b), '1141:36.68:0.00,1144:0.00:36.68', 'another: 33.34 + 3.34 = 36.68');
  perform tests.lat_rev(r, a);
  return next is((tests.lat_1144(r), (select adjust_entry_id from public.receipt_notes where id = a)), (73.32, null::uuid), 'the first back: 36.66, so 73.32 on the way');
  d := tests.lat_note(r, v, '[[1, 2]]');
  return next is((tests.pin_entry(c, 'receipt_note', d), tests.lat_1144(r), (select stock_value_base from public.item_costs where item_id = tests.tr_k(r, 'x'))), ('1141:73.32:0.00,1144:0.00:73.32'::text, 0.00, 110.00), 'the last two take 73.32: 1144 is 0 and the stock 110.00');
  -- both notes reversed, whatever the order: all of it is on the way again
  perform tests.lat_rev(r, b); perform tests.lat_rev(r, d);
  return next is((tests.lat_1144(r), (select (stock_value_base, trim_scale(tests.stk_qty(c, item_id)))::text from public.item_costs where item_id = tests.tr_k(r, 'x')), tests.lat_broken(r)), (110.00, '(0.00,0)'::text, null::text), 'all reversed: 110.00 on the way, nothing in stock');
end $$;

create or replace function tests.test_lat_03_example_5a()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat03@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid; n uuid; c0 numeric;
begin
  perform tests.stk_neg_off(c, 'true'); perform tests.as_postgres();
  perform tests.tr_stock(r, 'w', 'x', 5, 100); perform tests.as_postgres();
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 20, 120)));
  c0 := tests.stk_key_balance(c, 'cogs');
  perform tests.lat_sell(r, 'x', 15);
  return next is(tests.lat_fig(r), '-1000 | V -1000 Q -10 A 100 | 1144 2400', '15 sold of 5: below zero, though 20 are on the way');
  n := tests.lat_note(r, v, '[[1, 12]]');
  return next is(tests.pin_entry(c, 'receipt_note', n), '1141:1440.00:0.00,1144:0.00:1440.00', '12 at 120');
  return next is(tests.lat_fig(r), '240 | V 240 Q 2 A 120 | 1144 960', 'they fill the deficit: 2 left at 120');
  return next is(tests.stk_key_balance(c, 'cogs') - c0, 1700::numeric, 'cost of the 15: 1,500 and the engine''s difference of 200');
  return next is(tests.lat_broken(r), null, 'the invariants');
  return next is(tests.lat_rerr(r, n) #> '{detail}', jsonb_build_object('reason', 'consumed', 'line', 1, 'item_id', r -> 'x', 'received', 12, 'available', 2), 'and it is not reversed: 10 of the 12 are gone');
end $$;

create or replace function tests.test_lat_04_tax_and_dollars()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat04@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); t uuid; v uuid; n uuid; d uuid; e jsonb; f text;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  t := (public.tax_upsert(c, '{"name_ar": "ضريبة 17", "rate": 17, "is_inclusive": false}') ->> 'id')::uuid;
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100, jsonb_build_object('discount', '0.1', 'tax_id', t))));
  return next is(tests.pin_entry(c, 'purchase_invoice', v), '1144:900.00:0.00,1154:153.00:0.00,2111:0.00:1053.00', '8a: 10 x 100 less 10 %, tax 17 %: the tax at the invoice, whole');
  n := tests.lat_note(r, v, '[[1, 6]]');
  return next is(tests.pin_entry(c, 'receipt_note', n), '1141:540.00:0.00,1144:0.00:540.00', '... six of them: 540, and no tax');
  -- N4: three lines of 1.01 USD at 2,500.55
  v := tests.lat_buy(r, (select jsonb_agg(tests.pin_l(x, 1, 1.01)) from generate_series(1, 3)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55));
  return next is(tests.pin_entry(c, 'purchase_invoice', v), '1144:7576.68:0.00,2111:0.00:7576.67:USD 3.03,5515:0.00:0.01', 'N4: 3 x 2,525.56 against 7,576.67: 0.01 to rounding');
  return next is(tests.lat_broken(r), null, 'the invariants');
  -- a planted 1.00: a fault is not rounding. The total of a stored draft is changed behind the RPC
  d := tests.pin_draft(r, 'user', tests.lat_pl(r, (select jsonb_agg(tests.pin_l(x, 1, 1.01)) from generate_series(1, 3)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55)));
  perform tests.as_postgres(); update public.purchase_invoice_lines set net = net + 0.0004 where invoice_id = d and line_no = 1; update public.purchase_invoices set total = total - 0.01 where id = d;
  f := tests.lat_print(r); e := tests.pin_perr(r, 'user', d);
  return next is(e ->> 'code', 'UNBALANCED_ENTRY', 'planted: 0.01 dollars too little owed = 25 pounds: refused');
  return next is((e #>> '{detail,bound}')::numeric, 0.02, '... the bound of three lines and one dollar line: 0.02');
  return next is(tests.lat_print(r), f, '... and nothing is written');
end $$;

create or replace function tests.test_lat_05_example_n5()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat05@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; ol uuid; v uuid; n uuid; i int; w text := ''; bi uuid := tests.tr_k(r, 'bi');
begin
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(bi, 1, jsonb_build_object('unit_id', r ->> 'carton'))), '{"status": "draft"}'); ol := (o #>> '{lines,0,line_id}')::uuid;
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(bi, 1, 240, jsonb_build_object('unit_id', r ->> 'carton', 'order_line_id', ol))));
  return next is((select (p.status, l.received_qty, l.in_transit_qty)::text from public.purchase_order_lines l join public.purchase_orders p on p.id = l.order_id where l.id = ol), '(sent,0.000000,1.000000)', 'a draft order whose goods are invoiced is sent; the carton is on the way');
  for i in 1 .. 3 loop
    n := tests.lat_note(r, v, '[[1, 4]]', '{}'::jsonb || jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('invoice_line_id', tests.rcp_line(v, 1), 'qty', 4, 'unit_id', r ->> 'piece'))));
    w := w || (select format('%s/%s/%s ', l.received_qty, l.in_transit_qty, p.status) from public.purchase_order_lines l join public.purchase_orders p on p.id = l.order_id where l.id = ol);
  end loop;
  return next is(w, '0.333333/0.666667/partly_received 0.666667/0.333333/partly_received 1.000000/0.000000/received ', '4 + 4 + 4 pieces of a carton of 12');
  perform tests.lat_rev(r, n);
  return next is((select (p.status, l.received_qty, l.in_transit_qty)::text from public.purchase_order_lines l join public.purchase_orders p on p.id = l.order_id where l.id = ol), '(partly_received,0.666667,0.333333)', 'the last one back');
  -- an immediate purchase of the same line beside it: computed, not added
  perform tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(bi, 4, 20, jsonb_build_object('order_line_id', ol))))); perform tests.as_postgres();
  return next is((select (l.received_qty, l.in_transit_qty)::text from public.purchase_order_lines l where l.id = ol), '(1.000000,0.333333)', '8 by notes and 4 at once are 1.000000');
  return next is(tests.lat_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_lat_06_example_4()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat06@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; n uuid; m record; k int;
begin
  -- 100 for 12,000; 60 received; a late cost of 500: 200 to 1144 and 300 to 1141, which is the expense document of a later part of T013. Here it is written by hand
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 100, 120)));
  n := tests.lat_note(r, v, '[[1, 60]]');
  return next is(tests.lat_fig(r), '7200 | V 7200 Q 60 A 120 | 1144 4800', '60 of 100');
  perform private.post_journal(c, tests.tr_k(r, 'main'), tests.dd_today(), 'planted', gen_random_uuid(), 'مصروف متأخر', jsonb_build_array(jsonb_build_object('account_key', 'purchases_in_transit', 'debit', 200), jsonb_build_object('account_key', 'inventory', 'debit', 300),
          jsonb_build_object('account_key', 'cash', 'credit', 500)));
  update public.purchase_line_costs set expense_total = 500, expense_transit = 200, cost_version = 1 where line_id = tests.rcp_line(v, 1);
  update public.item_costs set stock_value_base = stock_value_base + 300, avg_cost_base = 125 where item_id = x;
  perform tests.lat_rev(r, n);
  select * into m from public.receipt_notes where id = n;
  return next is((select string_agg(e.source_type || ' ' || a.code || ':' || l.debit::numeric(20, 2) || ':' || l.credit::numeric(20, 2), ',' order by e.source_type desc, l.line_no) from public.journal_lines l join public.accounts a on a.id = l.account_id join public.journal_entries e on e.id = l.entry_id where e.id in (m.reversal_entry_id, m.adjust_entry_id)),
                 'reversal 1141:0.00:7200.00,reversal 1144:7200.00:0.00,receipt_note_adjust 1144:300.00:0.00,receipt_note_adjust 1141:0.00:300.00', 'reversed: 7,200 back, and the 300 the goods carry since, by an entry of its own');
  return next is(tests.lat_fig(r), '0 | V 0 Q 0 A 125 | 1144 12500', 'example 4: 1144 12,500, stock 0');
  return next is(tests.lat_broken(r), null, 'the invariants');
  -- one of two notes, the cost changed in between: the note's units take their share of today's cost, not what they came at (3b: 38.34, not 36.66)
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 3, 33.3334)), '{"extra_costs": [{"amount": 10, "paid_by": "supplier"}]}');
  n := tests.lat_note(r, v, '[[1, 1]]');
  perform private.post_journal(c, tests.tr_k(r, 'main'), tests.dd_today(), 'planted', gen_random_uuid(), 'مصروف متأخر', jsonb_build_array(jsonb_build_object('account_key', 'purchases_in_transit', 'debit', 3.33), jsonb_build_object('account_key', 'inventory', 'debit', 1.67),
          jsonb_build_object('account_key', 'cash', 'credit', 5)));
  update public.purchase_line_costs set expense_total = 15, expense_transit = expense_transit + 3.33, cost_version = 1 where line_id = tests.rcp_line(v, 1);
  update public.item_costs set stock_value_base = stock_value_base + 1.67, avg_cost_base = 38.33 where item_id = x;
  perform tests.lat_note(r, v, '[[1, 1]]');
  return next is((select (goods_transit, expense_transit)::text from public.purchase_line_costs where line_id = tests.rcp_line(v, 1)), '(33.33,5.00)', '3b: the second took 33.34 + 5.00');
  perform tests.lat_rev(r, n);
  return next is((select sum(l.debit) from public.receipt_notes g join public.journal_lines l on l.entry_id = g.adjust_entry_id where g.id = n), 1.68, '... the first back: 36.66 reversed and 1.68 adjusted');
  k := tests.lat_1144(r) * 100;
  return next is(k - 1250000, 7667, '... 76.67 on the way');
  perform tests.lat_note(r, v, '[[1, 2]]');
  return next is((tests.lat_1144(r), (select stock_value_base from public.item_costs where item_id = x), tests.lat_broken(r)), (12500.00, 115.00, null::text), '... and the end: nothing of it on the way, 115.00 = 100 + 10 + 5 in stock');
end $$;

create or replace function tests.test_lat_07_example_n3()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat07@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid; p jsonb;
begin
  p := jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500);
  perform tests.pin_posted(r, tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 7, 1.0007)), p)); perform tests.as_postgres();
  return next is((select stock_value_base from public.item_costs where item_id = tests.tr_k(r, 'x')), 17512.25, 'at once: the price before rounding, 7 x 1.0007 x 2,500');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 7, 1.0007)), p);
  return next is(tests.lat_1144(r), 17500.00, 'later: what the paper says, 7.00 USD');
  perform tests.lat_note(r, v, '[[1, 7]]');
  return next is((select stock_value_base from public.item_costs where item_id = tests.tr_k(r, 'x')), 35012.25, '12.25 between the two, within the 12.51 allowed');
end $$;
