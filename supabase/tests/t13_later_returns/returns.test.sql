-- T013 PR 3: goods returned, and prices credited, of a purchase received later (purchase_return_post, migration 20270202000004).
--   clb_01 what may go back: only what came in, by batch; refusals an older page can meet (lines / stale, with a reason), each with nothing written; the same request
--   clb_02 the money: the examples of the design (1's credit, 4d, held units); a dollar purchase; carriage leaves with the units
--   clb_03 the reports: purchases by day, supplier and item with an accepted claim; the tax report by month; the stock of a claim is untouched
--   clb_04 thirty random purchases, each at once and later: the same returns and credits, to the piastre of the supplier's account
create or replace function tests.test_clb_01_what_may_go_back()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clb01@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); y uuid := tests.tr_k(r, 'y'); d date := tests.dd_today(); v uuid; b1 uuid; b2 uuid; b3 uuid; f text; p jsonb; p2 jsonb; q jsonb; rq uuid := gen_random_uuid(); n text; m uuid; e jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(y, 10, 10), tests.pin_l(x, 6, 100)), jsonb_build_object('invoice_date', d - 5));
  m := tests.lat_note(r, v, '[[1, 4, {"batch_no": "B1", "expiry_date": "2031-01-31"}], [1, 3, {"batch_no": "B2", "expiry_date": "2031-02-28"}], [2, 2]]', jsonb_build_object('note_date', d - 2));
  select id into b1 from public.batches where item_id = y and batch_no = 'B1'; select id into b2 from public.batches where item_id = y and batch_no = 'B2'; b3 := tests.stk_batch(c, y, 'B3', '2031-03-31');
  select number into n from public.receipt_notes where id = m; f := tests.clm_print(r);
  return next is(tests.clm_rerr(r, tests.clm_rl(v, '[[1, 1]]')), jsonb_build_object('code', 'BATCH_REQUIRED', 'detail', jsonb_build_object('line', 1, 'item_id', y, 'field', 'batch_id')), 'which batch: asked for');
  return next is(tests.clm_rerr(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 1, jsonb_build_object('batch_id', b3))))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'batch_not_received', 'line', 1, 'batch_id', b3)), 'a batch that did not come with this purchase');
  return next is(tests.lat_errs(tests.clm_rerr(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(2, 1, jsonb_build_object('batch_id', b1)))))), 'VALIDATION_FAILED 1.batch_id/not_tracked', 'a batch on an item without any');
  return next is(tests.clm_rerr(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 4, jsonb_build_object('batch_id', b2))))) #> '{detail,errors}', '[{"field": "lines", "code": "stale", "reason": "exceeds_received", "line": 1, "received": 3, "returned": 0, "returnable": 3}]'::jsonb, 'ref 25: 3 of batch B2 came');
  return next is(tests.lat_errs(tests.clm_rerr(r, tests.clm_rl(v, '[[2, 3]]'))), 'VALIDATION_FAILED 1.lines/stale(exceeds_received)', '... two of the other line');
  return next is(tests.lat_errs(tests.clm_rerr(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 1, jsonb_build_object('batch_id', b1)), jsonb_build_array(1, 2, jsonb_build_object('batch_id', b1)))))), 'VALIDATION_FAILED 2.original_line_id/duplicate', 'a line and a batch once');
  return next is(tests.clm_rerr(r, tests.clm_rl(v, '[[2, 1]]', jsonb_build_object('return_date', d - 3))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'before_receipt', 'note_date', d - 2, 'number', n)), 'ref 52: before the last receipt');
  return next is(tests.lat_errs(tests.clm_rerr(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 5, 'return_date', d - 3))), 'VALIDATION_FAILED lines/stale(before_receipt)', '... a price credit too');
  return next is(tests.lat_errs(tests.clm_rerr(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 700.01))) , 'VALIDATION_FAILED total/exceeds_invoice', 'more than the invoice');
  return next is(tests.clm_print(r), f, 'nothing was written by any of them');
  q := tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 4, jsonb_build_object('batch_id', b1)), jsonb_build_array(1, 1, jsonb_build_object('batch_id', b2)), jsonb_build_array(2, 1)), jsonb_build_object('return_date', d - 1));
  p := tests.clm_ret(r, q, 'user', rq); f := tests.clm_print(r);
  return next is(concat_ws(' ', p ->> 'total', p ->> 'inventory_amount', p ->> 'cogs_amount', (select string_agg(l.batch_id::text || trim_scale(l.base_qty), ',' order by l.line_no) from public.purchase_return_lines l where l.return_id = (p ->> 'id')::uuid)), '150.00 150.00 0.00 ' || b1 || '4,' || b2 || '1', 'both batches of a line and another line: each leaves by its batch');
  return next is((select string_agg(trim_scale(goods_total) || '/' || trim_scale(goods_transit) || ' v' || cost_version, ' ' order by l.line_no) from public.purchase_line_costs k join public.purchase_invoice_lines l on l.id = k.line_id where l.invoice_id = v), '50/30 v0 500/400 v0', 'the lines stand for what is held or awaited; their version does not rise');
  p2 := tests.clm_ret(r, q, 'user', rq);
  return next is((p2 - 'replayed', tests.clm_print(r)), (p, f), 'the same request again: the same return');
  return next is((tests.clm_rerr(r, q, 'mgr_u', rq) ->> 'code', tests.lat_errs(tests.clm_rerr(r, q || '{"notes": "x"}', 'user', rq))), ('DUPLICATE'::text, 'VALIDATION_FAILED request_id/conflict'::text), 'another user; another payload');
  return next is(tests.lat_errs(tests.clm_rerr(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 1, jsonb_build_object('batch_id', b1)))))), 'VALIDATION_FAILED 1.lines/stale(exceeds_received)', 'batch B1 is all back');
  return next is(tests.lat_rerr(r, m), '{"code": "IN_USE", "detail": {"reason": "has_returns"}}'::jsonb, 'ref 21: its receipt is not reversed any more');
  -- all of it went back though 3 + 4 are awaited still; then those come, and one goes back
  perform tests.clm_ret(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 2, jsonb_build_object('batch_id', b2)), jsonb_build_array(2, 1))));
  return next is((select string_agg(trim_scale(goods_total) || '/' || trim_scale(goods_transit), ' ' order by l.line_no) from public.purchase_line_costs k join public.purchase_invoice_lines l on l.id = k.line_id where l.invoice_id = v), '30/30 400/400', 'nothing is held: only what is awaited is left on the lines');
  perform tests.lat_note(r, v, '[[1, 3, {"batch_no": "B1", "expiry_date": "2031-01-31"}], [2, 4]]'); perform tests.clm_ret(r, tests.clm_rl(v, jsonb_build_array(jsonb_build_array(1, 1, jsonb_build_object('batch_id', b1)))));
  return next is((tests.clm_broken(r), tests.lat_1144(r)), (null::text, 0.00), 'the invariants; nothing on the way');
  return next is(tests.pin_cerr(r, 'user', v) #>> '{detail,reason}', 'has_returns', 'the invoice is not cancelled after a return');
end $$;

create or replace function tests.test_clb_02_money()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clb02@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); a uuid := tests.tr_k(r, 'a'); v uuid; p jsonb; h jsonb; m uuid; g text; q record;
begin
  -- example 1's credit: 50 at 100; 100 x 120 and 1,000 of carriage; 40 come, 30 sold; a credit of 1,200
  h := tests.his_run(tests.his_new(r, '[[0, 100, 120]]', 1000, '[50, 100]'), '[["R",1,40],["S",0,30],["D",1200]]');
  return next is(tests.clm_entry((select journal_entry_id from public.purchase_returns where id = (h #>> '{docs,2,id}')::uuid)), '2111:1200.00:0.00,1141:0.00:480.00,1144:0.00:720.00', 'example 1: 720 off what is awaited, 480 off what is held');
  return next is((tests.his_fig(h), (select trim_scale(avg_cost_base) from public.item_costs where item_id = (h -> 'x' ->> 0)::uuid), tests.his_1144(h)), ('6320 / 3400'::text, 105.3333333333, 7080::numeric), '... the average 105.33');
  -- 4d: 10 at 100 received, 5 sold, a credit of 100, 10 bought at 100, the receipt reversed
  h := tests.his_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["S",0,5],["D",100],["B",0,10,100],["V",0]]');
  return next is((select tests.clm_entry(n.reversal_entry_id) || ' | ' || tests.clm_entry(n.adjust_entry_id) from public.receipt_notes n where n.id = (h #>> '{docs,0,id}')::uuid), '1141:0.00:1000.00,1144:1000.00:0.00 | 1144:0.00:100.00,1141:50.00:0.00,5111:50.00:0.00', '4d: 1,000 back, then the credit''s 50 to stock and its 50 to the cost of sales');
  return next is((tests.his_fig(h), tests.his_1144(h)), ('500 / 500'::text, 900::numeric), '... 5 at 100, 500 sold, 900 awaited');
  -- held units: 10 x 100, notes of 4 and 2; 2 back; a credit of 80; the note of 4 reversed
  h := tests.his_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,4],["R",1,2],["P",1,2],["D",80]]');
  return next is(tests.clm_entry((select journal_entry_id from public.purchase_returns where id = (h #>> '{docs,3,id}')::uuid)), '2111:80.00:0.00,1141:0.00:40.00,1144:0.00:40.00', 'held units: 40 and 40');
  h := tests.his_do(h, '["V",0]');
  return next is((tests.his_fig(h), tests.his_1144(h)), ('0 / 0'::text, 720::numeric), '... 720 = 8 at 90');
  -- carriage: 10 at 100 and 100; all come; 4 back at 110; he takes 400; 40 of carriage is ours to bear
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100)), '{"extra_costs": [{"amount": 100, "paid_by": "supplier"}]}'); perform tests.lat_note(r, v, '[[1, 10]]'); p := tests.clm_ret(r, tests.clm_rl(v, '[[1, 4]]'));
  return next is(tests.clm_entry((p ->> 'entry_id')::uuid), '2111:400.00:0.00,1141:0.00:440.00,5111:40.00:0.00', 'units go back at the average; the carriage they had is a cost of sales');
  return next is((select (trim_scale(goods_total), trim_scale(expense_total), cost_version)::text from public.purchase_line_costs k where k.line_id = tests.rcp_line(v, 1)), '(600,60,0)', '... and leaves the line''s figures');
  -- A and B 10 x 100 each, all come, 5 of A back, a credit of 100: by what is held, 33.33 and 66.67
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(a, 10, 100))); perform tests.lat_note(r, v, '[[1, 10], [2, 10]]'); perform tests.clm_ret(r, tests.clm_rl(v, '[[1, 5]]')); p := tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 100));
  return next is((select string_agg(q2 ->> 'share', ' ' order by (q2 ->> 'share')::numeric) from jsonb_array_elements(p -> 'cost_allocation') q2), '33.33 66.67', 'a price credit after a return: by the units still ours');
  -- a credit when only the awaited is left, and when nothing of the goods is worth anything
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 3, 100))); p := tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 300));
  return next is((tests.clm_entry((p ->> 'entry_id')::uuid), tests.clm_room(r, v)), ('2111:300.00:0.00,1144:0.00:300.00'::text, 0::numeric), 'the whole price given up before anything came: all off 1144');
  m := tests.lat_note(r, v, '[[1, 3]]');
  return next is((select journal_entry_id from public.receipt_notes where id = m), null::uuid, '... and the goods come in at 0, without an entry');
  -- dollars
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 7, 14.2857)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55)); perform tests.lat_note(r, v, '[[1, 5]]'); g := tests.clm_ret(r, tests.clm_rl(v, '[[1, 2]]')) ->> 'total'; g := g || ' ' || (tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]')) ->> 'amount');
  g := g || ' ' || (tests.clm_ret(r, tests.clm_rl(v, '[[1, 3]]')) ->> 'total');
  return next is((g, tests.clm_room(r, v), tests.lat_1144(r)), ('28.57 28.57 42.86'::text, 0::numeric, 7080.00 + 900 + 720), 'dollars: 28.57 + 28.57 + 42.86 = 100.00, and nothing left');
  return next is(tests.clm_broken(r), null, 'the invariants');
end $$;

create or replace function tests.clb_sum(r jsonb, p_by text, p_day date default null) returns text language plpgsql as $$
declare v jsonb; begin perform tests.as_user(tests.tr_k(r, 'user')); v := public.report_purchases_summary(tests.tr_k(r, 'company'), jsonb_build_object('group_by', p_by, 'from', coalesce(p_day, tests.dd_today() - 40), 'to', coalesce(p_day, tests.dd_today()))); perform tests.as_postgres();
  return (select string_agg(concat_ws('/', coalesce(x ->> 'code', x ->> 'key'), trim_scale((x ->> 'purchases')::numeric), trim_scale((x ->> 'returns')::numeric), trim_scale((x ->> 'qty')::numeric)), ' ' order by coalesce(x ->> 'code', x ->> 'key')) from jsonb_array_elements(v -> 'rows') x) || ' = ' || trim_scale((v #>> '{totals,returns}')::numeric); end $$;
create or replace function tests.clb_tax(r jsonb, p_from date, p_to date) returns text language plpgsql as $$
declare v jsonb; begin perform tests.as_user(tests.tr_k(r, 'user')); v := public.report_tax(tests.tr_k(r, 'company'), jsonb_build_object('from', p_from, 'to', p_to)); perform tests.as_postgres();
  return trim_scale((v #>> '{totals,input}')::numeric) || ' on ' || trim_scale((v #>> '{supplies,purchases,standard}')::numeric); end $$;
create or replace function tests.test_clb_03_reports()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clb03@x.test'); d date := tests.dd_today(); x uuid := tests.tr_k(r, 'x'); a uuid := tests.tr_k(r, 'a'); t uuid; v uuid; k uuid; s jsonb; sup text;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); t := (public.tax_upsert(tests.tr_k(r, 'company'), '{"name_ar": "ض 17", "rate": 17, "is_inclusive": false}') ->> 'id')::uuid; perform tests.as_postgres(); select code into sup from public.suppliers where id = tests.tr_k(r, 's1');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100, jsonb_build_object('tax_id', t)), tests.pin_l(a, 10, 50)), jsonb_build_object('invoice_date', d - 20));
  k := tests.clm_new(r, v, '[[1, 2], [2, 4]]', jsonb_build_object('claim_date', d - 10));
  return next is(tests.clb_sum(r, 'item'), 'A1/500/0/10 X1/1170/0/10 = 0', 'an open claim is no return');
  s := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 200, jsonb_build_object('settle_date', d - 5)));
  -- 200 of 400: 100 and 100, tax 17
  return next is(tests.clb_sum(r, 'item'), 'A1/500/100/10 X1/1170/117/10 = 217', 'accepted: its money by item, no quantity, for the goods never came');
  return next is((tests.clb_sum(r, 'supplier'), tests.clb_sum(r, 'day', d - 5)), (sup || '/1670/217 = 217', (d - 5) || '/0/217 = 217'), '... by supplier and by day');
  return next is((tests.clb_tax(r, d - 40, d - 6), tests.clb_tax(r, d - 5, d - 5)), ('170 on 1000'::text, '-17 on -100'::text), 'the tax report: on the day he accepted');
  perform tests.clm_scancel(r, (s #>> '{settlement,id}')::uuid);
  return next is((tests.clb_sum(r, 'item'), tests.clb_sum(r, 'supplier')), ('A1/500/0/10 X1/1170/0/10 = 0'::text, sup || '/1670/0 = 0'), 'taken back: no return in the summary');
  return next is((tests.clb_tax(r, d - 5, d - 5), tests.clb_tax(r, d, d), tests.clb_tax(r, d - 40, d)), ('-17 on -100'::text, '17 on 100'::text, '170 on 1000'::text), '... and in the tax report it counts back today: the earlier day does not move');
  perform tests.clm_settle(r, tests.clm_spl(k, 'rejected'));
  return next is((tests.clb_tax(r, d - 40, d), tests.clb_sum(r, 'supplier'), tests.clm_broken(r)), ('170 on 1000'::text, sup || '/1670/0 = 0', null::text), 'a refusal changes neither');
end $$;

create or replace function tests.test_clb_04_at_once_and_later()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clb04@x.test'); x uuid := tests.tr_k(r, 'x'); a uuid := tests.tr_k(r, 'a'); t1 uuid; t2 uuid; i int; s int; ls jsonb; ex jsonb; v uuid; w uuid; q jsonb; p1 jsonb; p2 jsonb; e1 jsonb; e2 jsonb; k int; n int; bad text := ''; done int := 0; left_ numeric; ln int; amt numeric;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); t1 := (public.tax_upsert(tests.tr_k(r, 'company'), '{"name_ar": "ض 17", "rate": 17, "is_inclusive": false}') ->> 'id')::uuid; t2 := (public.tax_upsert(tests.tr_k(r, 'company'), '{"name_ar": "ض 15 ضمنه", "rate": 15, "is_inclusive": true}') ->> 'id')::uuid;
  perform tests.as_postgres(); perform setseed(0.42);
  for i in 1 .. 30 loop
    ln := 2 + tests.his_pick(2);
    select jsonb_agg(tests.pin_l(case when g % 2 = 0 then x else a end, 2 + tests.his_pick(9), round((1 + random() * 90)::numeric, 4), jsonb_build_object('discount', (array['0', '0.1', '0.0725'])[1 + tests.his_pick(3)]) || (array['{}'::jsonb, jsonb_build_object('tax_id', t1), jsonb_build_object('tax_id', t2)])[1 + tests.his_pick(3)])) into ls from generate_series(1, ln) g;
    ex := case when i % 2 = 0 then jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55) else '{}'::jsonb end;
    v := (tests.pin_posted(r, tests.pin_pl(r, 's1', ls, ex)) ->> 'id')::uuid; w := tests.lat_buy(r, ls, ex); perform tests.lat_note(r, w, (select jsonb_agg(jsonb_build_array(g, l -> 'qty') order by g) from jsonb_array_elements(ls) with ordinality z(l, g)));
    for s in 1 .. 6 loop
      if random() < 0.4 then
        q := jsonb_build_object('kind', 'price_credit', 'amount', round((0.5 + random() * 25)::numeric, 2)) || case when random() < 0.5 then jsonb_build_object('tax_id', t1) else '{}'::jsonb end;
        e1 := q || jsonb_build_object('invoice_id', v); e2 := q || jsonb_build_object('invoice_id', w);
      else
        select jsonb_agg(jsonb_build_array(g, case when s = 6 then z.left_ else 1 + tests.his_pick(z.left_::int) end) order by g) into q
          from (select l.line_no as g, l.base_qty - coalesce((select sum(b.base_qty) from public.purchase_return_lines b where b.original_line_id = l.id), 0) as left_ from public.purchase_invoice_lines l where l.invoice_id = v) z where z.left_ > 0 and (s = 6 or random() < 0.7);
        continue when q is null;
        e1 := tests.clm_rl(v, q); e2 := tests.clm_rl(w, q);
      end if;
      p1 := null; p2 := null;
      begin p1 := tests.clm_ret(r, e1); exception when sqlstate 'P0001' then perform tests.as_postgres(); p1 := jsonb_build_object('no', sqlerrm); end;
      begin p2 := tests.clm_ret(r, e2); exception when sqlstate 'P0001' then perform tests.as_postgres(); p2 := jsonb_build_object('no', sqlerrm); end;
      done := done + 1;
      if (p1 ->> 'no', p1 -> 'subtotal', p1 -> 'discount_total', p1 -> 'tax_total', p1 -> 'total', p1 -> 'total_base', (select jsonb_agg(jsonb_build_array(l -> 'net', l -> 'tax_amount', l -> 'line_total')) from jsonb_array_elements(p1 -> 'lines') l))
         is distinct from (p2 ->> 'no', p2 -> 'subtotal', p2 -> 'discount_total', p2 -> 'tax_total', p2 -> 'total', p2 -> 'total_base', (select jsonb_agg(jsonb_build_array(l -> 'net', l -> 'tax_amount', l -> 'line_total')) from jsonb_array_elements(p2 -> 'lines') l)) then
        bad := bad || format('%s.%s: %s against %s; ', i, s, p1 - 'cost_allocation', p2 - 'cost_allocation');
      end if;
    end loop;
  end loop;
  return next is(left(bad, 1500), '', format('%s returns and credits: the copy of the arithmetic gives what the original gives', done));
  return next ok(done > 120, 'enough of them: ' || done);
  return next is(tests.clm_broken(r), null, 'the invariants');
end $$;
