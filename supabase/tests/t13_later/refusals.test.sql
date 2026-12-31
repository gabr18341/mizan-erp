-- T013 PR 2: what is refused, in the order it is judged, with nothing written (design §3.5); replays; who may do it.
--   lat_10 the draft: when it is received, the expected day, batches; a page older than the system
--   lat_11 the note's shape and lines (refs 10, 11, 13, 14, 15, 16, 47)
--   lat_12 its date (refs 17, 18, 19), the closed period
--   lat_13 a request id is one document, for the note, its reversal and the invoice's post
--   lat_14 the reversal (refs 20, 21, 22, 30, 41); batches, two units, the sum of each
--   lat_15 the invoice: cancel (ref 26), return and credit (open since PR 3: ref 25)
--   lat_16 the order (ref 46), what is awaited, over-ordering, the shortages
--   lat_17 item, unit, warehouse, branch while goods are awaited (ref 50)
create or replace function tests.test_lat_10_draft()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat10@x.test'); x uuid := tests.tr_k(r, 'x'); y uuid := tests.tr_k(r, 'y'); v uuid; d jsonb; f text; old jsonb;
begin
  d := tests.pin_save(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 2, 5)), '{"expected_arrival_date": "2020-01-01"}')); v := (d ->> 'id')::uuid; perform tests.as_postgres();
  return next is((select (receipt_mode, expected_arrival_date, transit_account_id)::text from public.purchase_invoices where id = v), '(later,2020-01-01,)', 'saved: an expected day may be before the invoice''s');
  return next is(d ->> 'receipt_mode', 'later', 'the answer says it');
  return next is((select count(*)::int from public.purchase_line_receipts where invoice_id = v), 0, 'a draft awaits nothing');
  f := tests.lat_print(r);
  -- a page of before: the same body without the key
  old := tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 2, 5, '{"warehouse_id": null}')), jsonb_build_object('id', v));
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', old)), 'VALIDATION_FAILED lines/stale', 'a page older than the system does not save over it');
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', old || '{"receipt_mode": "soon"}')), 'VALIDATION_FAILED receipt_mode/invalid', 'ref 1');
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', old || '{"receipt_mode": null}')), 'VALIDATION_FAILED receipt_mode/invalid', '... null is no answer');
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', old || '{"receipt_mode": "immediate", "expected_arrival_date": "2031-01-01"}')), 'VALIDATION_FAILED expected_arrival_date/later_only', 'ref 8: a day of arrival is a later invoice''s');
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', old || '{"receipt_mode": "later", "expected_arrival_date": "2031-02-30"}')), 'VALIDATION_FAILED expected_arrival_date/invalid', '... and a day');
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(y, 1, 5, '{"batch_no": "B1"}'), tests.pin_l(y, 1, 5, '{"expiry_date": "2031-01-01"}'))))), 'VALIDATION_FAILED 1.batch_no/chosen_at_receipt 2.expiry_date/chosen_at_receipt', 'ref 6: the batch is written at the receipt');
  return next is(tests.lat_print(r), f, 'nothing was written');
  -- the page of today: the day kept when it is not sent, cleared by null; back to immediate
  perform tests.pin_save(r, 'user', old || '{"receipt_mode": "later"}'); perform tests.as_postgres();
  return next is((select expected_arrival_date from public.purchase_invoices where id = v), date '2020-01-01', 'a day not sent stays');
  perform tests.pin_save(r, 'user', old || '{"receipt_mode": "later", "expected_arrival_date": null}'); perform tests.as_postgres();
  return next is((select expected_arrival_date from public.purchase_invoices where id = v), null, 'null clears it');
  d := tests.pin_save(r, 'user', old || '{"receipt_mode": "immediate"}'); perform tests.as_postgres();
  return next is((select receipt_mode from public.purchase_invoices where id = v) || (d ? 'receipt_mode')::text, 'immediatefalse', 'and immediate again: an answer as before T013');
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', old)), 'ok', 'an immediate draft is any page''s');
  return next is((tests.pin_post(r, 'user', v) ->> 'status'), 'posted', '... and is posted'); perform tests.as_postgres();
  return next is(tests.rcp_stock(r, 'w'), 'X1:2', '... into the warehouse');
end $$;

create or replace function tests.test_lat_11_note()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.rcp_new('lat11@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); y uuid := tests.tr_k(r, 'y'); bi uuid := tests.tr_k(r, 'bi'); v uuid; i uuid; d uuid; k uuid; f text; n jsonb; q record; e jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 5), tests.pin_l(y, 6, 5), tests.pin_l(bi, 2, 240, jsonb_build_object('unit_id', r ->> 'carton')), tests.pin_l(x, 4, 5, jsonb_build_object('warehouse_id', r ->> 'w2'))));
  i := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5)))) ->> 'id')::uuid;
  d := tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 1, 5))));
  k := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 1, 5))); perform tests.pin_cancel(r, 'user', k);
  perform tests.as_postgres(); update public.units set allows_fractions = false where id = tests.tr_k(r, 'carton'); insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'OLD', date '2030-05-05');
  f := tests.lat_print(r);
  -- refs 10, 11
  return next is(tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, d, '[[1, 1]]'))) || ' ' || tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, k, '[[1, 1]]'))), 'VALIDATION_FAILED invoice_id/not_posted VALIDATION_FAILED invoice_id/not_posted', 'a draft and a cancelled invoice receive nothing');
  return next is(tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, i, '[[1, 1]]'))), 'VALIDATION_FAILED invoice_id/not_later', 'nor one whose goods came with it');
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1]]', jsonb_build_object('invoice_id', gen_random_uuid()))) ->> 'code', 'NOT_FOUND', 'an unknown invoice');
  -- shape
  n := tests.lat_np(r, v, '[[1, 1]]');
  for q in select * from (values (n || '{"price": 1}', 'VALIDATION_FAILED price/unknown'), (n - 'request_id', 'VALIDATION_FAILED request_id/required'), (n || '{"warehouse_id": "x"}', 'VALIDATION_FAILED warehouse_id/invalid'), (n - 'lines', 'VALIDATION_FAILED lines/required'),
      (n || '{"lines": []}', 'VALIDATION_FAILED lines/required'), (n || jsonb_build_object('lines', (select jsonb_agg(1) from generate_series(1, 201))), 'VALIDATION_FAILED lines/too_many_lines'),
      (n || jsonb_build_object('delivered_by', repeat('س', 121)), 'VALIDATION_FAILED delivered_by/too_long'), (n || jsonb_build_object('notes', repeat('س', 401)), 'VALIDATION_FAILED notes/too_long'), (n || '{"notes": 5}', 'VALIDATION_FAILED notes/invalid'),
      (n || jsonb_build_object('warehouse_id', r ->> 'wb'), 'VALIDATION_FAILED warehouse_id/not_in_invoice')) z(body, want) loop
    return next is(tests.lat_errs(tests.lat_nerr(r, 'user', q.body)), q.want, 'shape: ' || q.want);
  end loop;
  -- the lines: each its own, all at once
  n := tests.lat_np(r, v, '[[1, 11], [4, 1], [1, 1], [3, 1, {"batch_no": "B"}], [1, "abc"], [1, 0], [2, 1, {"batch_no": "OLD", "expiry_date": "2031-01-01"}], [1, 1, {"unit_cost": 3}]]');
  n := jsonb_set(n, '{lines,8}', jsonb_build_object('invoice_line_id', gen_random_uuid(), 'qty', 1)); n := jsonb_set(n, '{lines,9}', jsonb_build_object('invoice_line_id', tests.rcp_line(v, 1), 'qty', 1, 'unit_id', r ->> 'carton'));
  e := tests.lat_nerr(r, 'user', n);
  return next is(tests.lat_errs(e), 'VALIDATION_FAILED 1.qty/exceeds_remaining 2.invoice_line_id/other_warehouse 3.invoice_line_id/duplicate 4.batch_no/not_tracked 5.invoice_line_id/duplicate 6.invoice_line_id/duplicate 7.expiry_date/batch_expiry_mismatch 8.unit_cost/unknown 8.invoice_line_id/duplicate 9.invoice_line_id/not_found 10.unit_id/not_found', 'every line says what is wrong with it');
  return next is(e #> '{detail,errors,0}', '{"line": 1, "field": "qty", "code": "exceeds_remaining", "ordered": 10, "received": 0, "short": 0, "remaining": 10}', 'ref 16, with its figures');
  return next is(e #>> '{detail,errors,6,existing}', '2030-05-05', 'ref 15, with the day the batch has');
  return next is(tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, "abc"]]'))) || tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, -1]]'))) || tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[3, 1.5]]'))), 'VALIDATION_FAILED 1.qty/invalidVALIDATION_FAILED 1.qty/invalidVALIDATION_FAILED 1.qty/fraction_not_allowed', 'ref 14');
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1], [2, 1]]')), jsonb_build_object('code', 'BATCH_REQUIRED', 'detail', jsonb_build_object('line', 2, 'item_id', y, 'field', 'batch_no')), 'an item with batches names its batch');
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[2, 1, {"batch_no": "N1"}]]')) #>> '{detail,field}', 'expiry_date', '... and its expiry');
  -- one line entered twice: the sum counts, in the line's unit
  n := tests.lat_np(r, v, '[[3, 1], [3, 1]]'); n := jsonb_set(n, '{lines,1}', jsonb_build_object('invoice_line_id', tests.rcp_line(v, 3), 'qty', 13, 'unit_id', r ->> 'piece'));
  return next is(tests.lat_nerr(r, 'user', n) #> '{detail,errors}', '[{"line": 2, "field": "qty", "code": "exceeds_remaining", "ordered": 2, "received": 0, "short": 0, "remaining": 2}]', 'a carton and 13 pieces of two cartons of 12');
  return next is(tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[2, 1, {"batch_no": "N1", "expiry_date": "2031-01-01"}], [2, 1, {"batch_no": "N1", "expiry_date": "2031-01-02"}], [2, 1, {"batch_no": "N2", "expiry_date": "2031-01-02"}]]'))), 'VALIDATION_FAILED 2.expiry_date/batch_expiry_mismatch 2.invoice_line_id/duplicate', 'a new batch has one expiry');
  return next is(tests.lat_print(r), f, 'nothing was written by any of them');
  -- 1 carton and 11 pieces are taken; one piece is left
  n := jsonb_set(n, '{lines,1,qty}', '11');
  n := tests.lat_npost(r, 'user', n);
  return next is((select string_agg(format('%s %s %s', l ->> 'qty', l ->> 'base_qty', l ->> 'remaining'), ', ' order by l -> 'line_no') from jsonb_array_elements(n -> 'lines') l), '1 12 1, 11 11 1', 'a carton and 11 pieces: one left, in the unit of each entry');
  -- who may
  perform tests.as_user(tests.tr_k(r, 'user')); perform tests.as_postgres();
  return next is(tests.lat_nerr(r, 'cash_u', tests.lat_np(r, v, '[[1, 1]]')) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier does not receive');
  return next is(tests.lat_nerr(r, 'kb_u', tests.lat_np(r, v, '[[1, 1]]')) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'nor a storekeeper of another branch');
  return next is(tests.lat_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_lat_12_dates()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat12@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); t date := tests.dd_today(); v uuid; w uuid; n uuid; k uuid; f text; e jsonb; p uuid;
begin
  perform tests.dd_cover(c, t - 10); perform tests.as_postgres();
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 5), tests.pin_l(tests.tr_k(r, 'bi'), 10, 5)), jsonb_build_object('invoice_date', t - 8));
  f := tests.lat_print(r);
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1]]', jsonb_build_object('note_date', t - 9))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'note_date', 'code', 'before_invoice', 'invoice_date', t - 8)), 'ref 17: before the invoice');
  return next is(tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1]]', jsonb_build_object('note_date', t + 1)))) || tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1]]', '{"note_date": "2026-02-30"}'))), 'VALIDATION_FAILED note_date/futureVALIDATION_FAILED note_date/invalid', '... after today, no day at all');
  return next is(tests.lat_print(r), f, 'nothing was written');
  -- a day that is past: the goods and the entry bear it
  n := tests.lat_note(r, v, '[[1, 2]]', jsonb_build_object('note_date', t - 7));
  return next is((select ((m.move_date at time zone 'Africa/Khartoum')::date, e2.entry_date)::text from public.receipt_notes g join public.stock_moves m on m.source_id = g.id join public.journal_entries e2 on e2.id = g.journal_entry_id where g.id = n), format('(%s,%s)', t - 7, t - 7), 'the move and the entry of that day');
  -- a count posted since: both items were counted, the reason is said once
  k := tests.dd_count(r, 'w', '{}'::jsonb, jsonb_build_array(tests.cn_l(x, 2)), t);
  e := tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1], [2, 1]]', jsonb_build_object('note_date', t - 1)));
  return next is((select jsonb_agg(z - 'count_id' - 'count_number') from jsonb_array_elements(e #> '{detail,errors}') z), jsonb_build_array(jsonb_build_object('field', 'note_date', 'code', 'before_count', 'count_date', t)), 'ref 18: said once for the note, not for its line');
  -- before_cost_change: what a reversal gave back to 1144 today is not taken from it yesterday
  w := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'bi'), 5, 5), tests.pin_l(tests.tr_k(r, 'ci'), 5, 5)), jsonb_build_object('invoice_date', t - 8));
  p := tests.lat_note(r, w, '[[1, 2]]', jsonb_build_object('note_date', t - 6)); perform tests.lat_rev(r, p);
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, w, '[[1, 5]]', jsonb_build_object('note_date', t - 1))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'note_date', 'code', 'before_cost_change', 'date', t, 'what', 'reversal')), 'ref 19: a note was reversed on that line today');
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, w, '[[2, 5]]', jsonb_build_object('note_date', t - 1))), null, '... and on no other line');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select (l ->> 'earliest_date')::date from jsonb_array_elements(public.receipt_load(c, w) -> 'warehouses') l), t, 'the form offers that day as the first');
  return next is((select (l ->> 'earliest_date')::date from jsonb_array_elements(public.receipt_load(c, v) -> 'warehouses') l), t - 8, '... and the invoice''s where nothing was reversed');
  perform tests.as_postgres();
  -- the invoice's period may be closed when its goods arrive; the note's own may not
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'ci'), 10, 5)), jsonb_build_object('invoice_date', t - 8));
  perform tests.dd_period(c, t, 'closed'); perform tests.as_postgres(); f := tests.lat_print(r);
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1]]')) ->> 'code', 'PERIOD_CLOSED', 'a closed period takes no receipt');
  return next is(tests.lat_rerr(r, n) ->> 'code', 'PERIOD_CLOSED', '... nor a reversal, which is of today');
  return next is(tests.lat_print(r), f, 'nothing was written');
  perform tests.dd_period(c, t, 'open'); perform tests.as_postgres();
  -- a later purchase dated before the count: no goods enter, so it is taken; an immediate one is not
  return next is(tests.lat_errs(tests.pin_perr(r, 'user', tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5)), jsonb_build_object('invoice_date', t - 1))))), 'VALIDATION_FAILED 1.invoice_date/before_count', 'at once: before the count');
  return next is(tests.lat_errs(tests.pin_perr(r, 'user', tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 1, 5)), jsonb_build_object('invoice_date', t - 1))))), 'ok', 'later: taken');
  perform tests.as_postgres(); v := tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 1, 5)))); perform tests.as_postgres(); update public.purchase_invoices set invoice_date = date '1999-05-05' where id = v;
  return next is(tests.lat_errs(tests.pin_perr(r, 'user', v)), 'VALIDATION_FAILED invoice_date/no_fiscal_period', 'a day without a fiscal year, at the field');
  return next is(tests.lat_broken(r), null, 'the invariants, and 1144 on every past day');
end $$;

create or replace function tests.test_lat_13_replays()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat13@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; b jsonb; a jsonb; z jsonb; n uuid; q uuid := gen_random_uuid(); f text; d uuid; pr uuid := gen_random_uuid();
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 5)));
  b := tests.lat_np(r, v, '[[1, 4]]');
  a := tests.lat_npost(r, 'km_u', b); n := (a ->> 'id')::uuid; f := tests.lat_print(r);
  z := tests.lat_npost(r, 'km_u', b);
  return next is(z, a || '{"replayed": true}', 'pressed again: the same note, said to be so');
  return next is(tests.lat_nerr(r, 'user', b), '{"code": "DUPLICATE", "detail": {"field": "request_id"}}', 'another person with his request id');
  return next is(tests.lat_errs(tests.lat_nerr(r, 'km_u', jsonb_set(b, '{lines,0,qty}', '5'))), 'VALIDATION_FAILED request_id/conflict', 'other content under it');
  return next is(tests.lat_print(r), f, 'nothing was written');
  -- the reversal
  a := tests.lat_rev(r, n, 'km_u', q); f := tests.lat_print(r);
  return next is(tests.lat_rev(r, n, 'km_u', q), a || '{"replayed": true}', 'the reversal pressed again');
  return next is(tests.lat_rerr(r, n, 'km_u'), '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "reversed"}}', 'another request: ref 30');
  return next is(tests.lat_rerr(r, n, 'user', 'x', q), '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "reversed"}}', 'another person');
  return next is(tests.lat_print(r), f, 'nothing was written');
  -- the post of a later invoice; the replay of a cancelled one
  d := tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 1, 5))));
  a := tests.pin_post(r, 'user', d, pr); z := tests.pin_post(r, 'user', d, pr);
  return next is(z, a || '{"replayed": true}', 'the post pressed again');
  perform tests.pin_cancel(r, 'user', d); z := tests.pin_post(r, 'user', d, pr);
  return next is(concat_ws(' ', z ->> 'status', z ->> 'replayed', z ->> 'receipt_mode', z -> 'receipt_status'), 'cancelled true later null', 'the post of an invoice cancelled since: what it is now');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_lat_14_reverse()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat14@x.test'); c uuid := tests.tr_k(r, 'company'); y uuid := tests.tr_k(r, 'y'); bi uuid := tests.tr_k(r, 'bi'); v uuid; n uuid; g uuid; i uuid; f text; a jsonb; s uuid;
begin
  i := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, 5)))) ->> 'id')::uuid; perform tests.as_postgres();
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(y, 30, 10), tests.pin_l(bi, 3, 120, jsonb_build_object('unit_id', r ->> 'carton'))));
  perform tests.tr_stock(r, 'w', 'bi', - tests.stk_qty(c, bi), null); perform tests.as_postgres();
  -- one invoice line in three batches, one of them expired; a carton and pieces
  a := tests.lat_np(r, v, '[[1, 10, {"batch_no": "B1", "expiry_date": "2031-01-31"}], [1, 5, {"batch_no": "B2", "expiry_date": "2032-01-31"}], [1, 5, {"batch_no": "OLD", "expiry_date": "2020-01-31"}], [2, 1]]');
  a := jsonb_set(a, '{lines,4}', jsonb_build_object('invoice_line_id', tests.rcp_line(v, 2), 'qty', 7, 'unit_id', r ->> 'piece'));
  a := tests.lat_npost(r, 'user', a); n := (a ->> 'id')::uuid;
  return next is(a -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'EXPIRED_ON_ARRIVAL', 'line', 3, 'detail', jsonb_build_object('line', 3, 'item_id', y, 'expiry_date', '2020-01-31'))), 'an expired batch comes in, and it is said');
  return next is((select string_agg(b.batch_no || ':' || trim_scale(s2.qty), ' ' order by b.batch_no) from public.stock_balances s2 join public.batches b on b.id = s2.batch_id where s2.item_id = y), 'B1:10 B2:5 OLD:5', 'three batches');
  return next is((tests.stk_qty(c, bi), tests.lat_1144(r)), (19::numeric, 270.00), '19 pieces; 100 and 170 are on the way');
  perform tests.lat_note(r, v, '[[1, 10, {"batch_no": "B1", "expiry_date": "2031-01-31"}]]');
  f := tests.lat_print(r);
  return next is(tests.lat_errs(tests.lat_rerr(r, (select id from public.receipt_notes where invoice_id = i))), 'VALIDATION_FAILED note_id/immediate', 'ref 20: a paper is the invoice''s');
  return next is(tests.lat_errs(tests.lat_rerr(r, n, 'user', ' ')) || tests.lat_errs(tests.lat_rerr(r, n, 'user', repeat('س', 401))) || tests.lat_errs(tests.lat_rerr(r, n, 'user', 'x', null)), 'VALIDATION_FAILED reason/requiredVALIDATION_FAILED reason/too_longVALIDATION_FAILED request_id/required', 'ref 41');
  return next is(concat_ws(' ', tests.lat_rerr(r, gen_random_uuid()) ->> 'code', tests.lat_rerr(r, n, 'cash_u') ->> 'code', tests.lat_rerr(r, n, 'kb_u') ->> 'code'), 'NOT_FOUND INSUFFICIENT_PERMISSION BRANCH_OUT_OF_SCOPE', 'who may');
  return next is(tests.lat_print(r), f, 'nothing was written');
  -- consumed, by the batch; by the sum of a line's two units
  perform tests.tr_stock(r, 'w', 'y', -2, null, (select id from public.batches where item_id = y and batch_no = 'B2')); perform tests.as_postgres(); f := tests.lat_print(r);
  return next is(tests.lat_rerr(r, n), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'consumed', 'line', 2, 'item_id', y, 'batch_id', (select id from public.batches where item_id = y and batch_no = 'B2'), 'received', 5, 'available', 3)), 'ref 22: a batch that is not all there');
  return next is(tests.lat_print(r), f, 'nothing was written');
  perform tests.tr_stock(r, 'w', 'y', 2, 10, (select id from public.batches where item_id = y and batch_no = 'B2'));
  perform tests.tr_stock(r, 'w', 'bi', -1, null); perform tests.as_postgres();
  return next is(tests.lat_rerr(r, n) -> 'detail', jsonb_build_object('reason', 'consumed', 'line', 4, 'item_id', bi, 'received', 19, 'available', 18), '... 12 + 7 pieces are judged together');
  -- the warehouse is full, the company's pool is not: sold and not delivered; then the warehouse short and the pool full
  perform tests.tr_stock(r, 'w', 'bi', 1, 10); perform tests.stk_neg_off(c, 'true'); perform tests.as_postgres();
  perform tests.tr_stock(r, 'w2', 'bi', -4, null); perform tests.as_postgres();
  return next is(tests.lat_rerr(r, n) #>> '{detail,available}', '15', '... below zero elsewhere: the company holds 15');
  perform tests.tr_stock(r, 'w2', 'bi', 10, 10); perform tests.as_postgres();
  s := (tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 3, 50)), jsonb_build_array(tests.sinv_p('credit', 150)), jsonb_build_object('customer_id', r ->> 'cc', 'delivery_mode', 'later')))) ->> 'id')::uuid; perform tests.as_postgres();
  return next is(tests.lat_rerr(r, n) #>> '{detail,available}', '16', '... three of this warehouse are sold and wait for their customer');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.sales_invoice_cancel(c, s, 'سبب'); perform tests.as_postgres();
  -- goods that went back to the supplier (the next part of T013 opens such returns; a row by hand): the other note covers them, or it does not
  insert into public.purchase_returns (id, company_id, branch_id, warehouse_id, supplier_id, original_invoice_id, kind, number, return_date, currency, exchange_rate, subtotal, discount_total, tax_total, total, total_base, request_id, request_hash, inventory_amount, cogs_amount, journal_entry_id, created_by)
    select '00000000-0000-4000-8000-0000000000a1', c, i2.branch_id, i2.warehouse_id, i2.supplier_id, v, 'goods', 'PRT-X', i2.invoice_date, 'SDG', 1, 110, 0, 0, 110, 110, gen_random_uuid(), md5('x'), 110, 0, i2.journal_entry_id, tests.tr_k(r, 'user') from public.purchase_invoices i2 where i2.id = v;
  insert into public.purchase_return_lines (company_id, return_id, line_no, original_line_id, item_id, unit_id, qty, factor, base_qty, unit_cost, gross, discount_amount, net, tax_amount, line_total, cost_amount, unit_cost_base, batch_id)
    select c, '00000000-0000-4000-8000-0000000000a1', 1, l.id, y, l.unit_id, 11, 1, 11, 10, 110, 0, 110, 0, 110, 110, 10, (select id from public.batches where item_id = y and batch_no = 'B1') from public.purchase_invoice_lines l where l.id = tests.rcp_line(v, 1);
  return next is(tests.lat_rerr(r, n), '{"code": "IN_USE", "detail": {"reason": "has_returns"}}', 'ref 21: 11 of batch B1 went back, the other note brought 10');
end $$;

create or replace function tests.test_lat_15_cancel_and_return()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat15@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; n uuid; m uuid; f text; e jsonb; a jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100)), '{"extra_costs": [{"amount": 50, "paid_by": "supplier"}]}');
  n := tests.lat_note(r, v, '[[1, 4]]'); m := tests.lat_note(r, v, '[[1, 1]]'); f := tests.lat_print(r);
  return next is(tests.pin_cerr(r, 'user', v) #> '{detail,errors}', '[{"field": "lines", "code": "stale", "reason": "has_receipts", "numbers": ["GRN-MAIN-000001", "GRN-MAIN-000002"]}]', 'ref 26: its receipts first, by their numbers');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.lat_errs(tests.inv_err(format('select public.purchase_return_post(%L, %L::jsonb, %L)', c, jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', (select id from public.purchase_invoice_lines where invoice_id = v), 'qty', 6))), gen_random_uuid()))), 'VALIDATION_FAILED 1.lines/stale(exceeds_received)', 'ref 25: a return is open since PR 3 (it was ref 42), of what came: 5 of the 6 asked');
  return next is(tests.lat_errs(tests.inv_err(format('select public.purchase_return_post(%L, %L::jsonb, %L)', c, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 1000.01), gen_random_uuid()))), 'VALIDATION_FAILED total/exceeds_invoice', '... a credit note too, up to the invoice');
  return next is(tests.lat_print(r), f, 'nothing was written');
  -- a payment and the receipts do not know of each other; a paid invoice is not cancelled, as today
  perform tests.lat_rev(r, n); perform tests.lat_rev(r, m);
  perform tests.as_user(tests.tr_k(r, 'user'));
  a := public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', r ->> 's1', 'cash_account_id', r ->> 'box', 'amount', 1050));
  return next is(tests.pin_cerr(r, 'user', v) #>> '{detail,reason}', 'has_settlements', 'a paid one: the payment first');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.voucher_cancel(c, coalesce(a ->> 'voucher_id', a ->> 'id')::uuid, 'سبب'); perform tests.as_postgres();
  perform tests.pin_cancel(r, 'user', v); perform tests.as_postgres();
  return next is((select (i.status, tests.lat_1144(r), (select count(*) from public.purchase_line_receipts where invoice_id = v) + (select count(*) from public.purchase_invoice_receipts where invoice_id = v))::text from public.purchase_invoices i where id = v), '(cancelled,0.00,0)', 'every receipt reversed: cancelled, nothing on the way');
  return next is((select count(*)::int from public.receipt_note_line_costs where company_id = c), 2, 'what its notes were stays');
  return next is(tests.lat_errs(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 1]]'))), 'VALIDATION_FAILED invoice_id/not_posted', 'and nothing of it is received any more');
  return next is((select sum(debit - credit) from public.journal_lines l join public.accounts z on z.id = l.account_id where l.company_id = c and z.system_key = 'ap'), 0::numeric, 'nothing is owed');
  return next is(tests.lat_broken(r), null, 'the invariants');
  return query select * from tests.pin_ties(c, 'cancelled: ');
end $$;

create or replace function tests.test_lat_16_orders()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat16@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); o jsonb; oid uuid; ol uuid; v uuid; d uuid; n uuid; p jsonb; f text; q text; sh jsonb;
begin
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(x, 10)), '{"status": "sent"}'); oid := (o ->> 'id')::uuid; ol := (o #>> '{lines,0,line_id}')::uuid;
  -- a saved invoice names its line: a raw foreign key error before
  d := tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 6, 5, jsonb_build_object('order_line_id', ol))), jsonb_build_object('order_id', oid)));
  f := tests.lat_print(r);
  return next is(tests.po_serr(r, 'user', jsonb_build_object('id', oid, 'lines', jsonb_build_array(tests.po_l(x, 9)))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_invoices', 'draft', true, 'numbers', jsonb_build_array('DRAFT-' || left(d::text, 8)))), 'ref 46: a saved invoice names it');
  return next is(tests.lat_print(r), f, 'nothing was written');
  p := tests.pin_post(r, 'user', d); perform tests.as_postgres();
  return next is((select (z.status, l.received_qty, l.in_transit_qty)::text from public.purchase_order_lines l join public.purchase_orders z on z.id = l.order_id where l.id = ol), '(sent,0.000000,6.000000)', 'six on the way, none received: the order is still sent');
  return next is(tests.po_serr(r, 'user', jsonb_build_object('id', oid, 'lines', jsonb_build_array(tests.po_l(x, 9)))) #> '{detail,errors,0}', jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_invoices', 'draft', false, 'numbers', jsonb_build_array(p ->> 'number')), '... a posted one, by its number');
  return next is(tests.po_serr(r, 'user', jsonb_build_object('id', oid, 'notes', 'اتصل بالمورد', 'expected_date', tests.dd_today() + 5)), null, 'its notes and its day are still written');
  -- 5 more: 11 of 10 are ordered. Said at the invoice, on what is on the way too, and never at the receipt
  p := tests.pin_posted(r, tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 5, 5, jsonb_build_object('order_line_id', ol))))); perform tests.as_postgres();
  return next is(p #> '{warnings,0}', jsonb_build_object('code', 'ORDER_QTY_EXCEEDED', 'line', 1, 'detail', jsonb_build_object('order_line_id', ol, 'ordered', 10, 'received', 0, 'in_transit', 11)), 'more than ordered: said at the invoice');
  v := (p ->> 'id')::uuid;
  return next is(tests.lat_npost(r, 'user', tests.lat_np(r, v, '[[1, 5]]')) -> 'warnings', '[]'::jsonb, '... not at the receipt');
  p := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5, jsonb_build_object('order_line_id', ol))))); perform tests.as_postgres();
  return next is(p #> '{warnings,0,detail}', jsonb_build_object('order_line_id', ol, 'ordered', 10, 'received', 6, 'in_transit', 6), 'an immediate one beside them: 6 received and 6 on the way');
  return next is(tests.lat_broken(r), null, 'the invariants');
  -- an item that is not bought any more: what the order still awaits, less what is on the way
  update public.items set is_purchasable = false where id = x;
  return next is(tests.lat_errs(tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5, jsonb_build_object('order_line_id', ol)))))), 'VALIDATION_FAILED 1.item_id/not_purchasable', 'nothing more is awaited');
  perform tests.as_postgres(); update public.items set is_purchasable = true where id = x;
  -- the cancel of an unreceived one: awaited again; then the order is edited, and the cancelled invoice lets go
  perform tests.pin_cancel(r, 'user', d); perform tests.as_postgres();
  return next is((select (z.status, l.received_qty, l.in_transit_qty)::text from public.purchase_order_lines l join public.purchase_orders z on z.id = l.order_id where l.id = ol), '(partly_received,6.000000,0.000000)', 'the six are awaited again');
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(x, 3)), '{"status": "sent"}'); ol := (o #>> '{lines,0,line_id}')::uuid;
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 3, 5, jsonb_build_object('order_line_id', ol)))); perform tests.pin_cancel(r, 'user', v);
  return next is(tests.po_serr(r, 'user', jsonb_build_object('id', o ->> 'id', 'lines', jsonb_build_array(tests.po_l(x, 7)))), null, 'an order whose invoice is cancelled is edited');
  perform tests.as_postgres();
  return next is((select (order_line_id is null)::text from public.purchase_invoice_lines where invoice_id = v), 'true', '... which lets go of its line');
  -- the shortages: bought without an order and not here yet is on order; a closed order's goods still come
  update public.items set min_stock = 50, preferred_supplier_id = tests.tr_k(r, 's1') where id = tests.tr_k(r, 'ci'); v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'ci'), 5, 5)));
  perform tests.as_user(tests.tr_k(r, 'user')); sh := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next ok(sh -> 'on_order' ? (r ->> 'ci'), 'bought and awaited: not ordered again');
  perform tests.lat_note(r, v, '[[1, 5]]');
  perform tests.as_user(tests.tr_k(r, 'user')); sh := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next is(sh -> 'on_order' ? (r ->> 'ci'), false, 'received, and still short: ordered');
  -- closed while its goods were on the way: they come, it stays closed
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(x, 3)), '{"status": "sent"}'); v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 3, 5, jsonb_build_object('order_line_id', o #>> '{lines,0,line_id}'))));
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.purchase_order_close(c, (o ->> 'id')::uuid, 'سبب'); perform tests.lat_note(r, v, '[[1, 3]]');
  return next is((select (z.status, l.received_qty)::text from public.purchase_orders z join public.purchase_order_lines l on l.order_id = z.id where z.id = (o ->> 'id')::uuid), '(closed,3.000000)', 'a closed order stays closed');
  return next is(tests.lat_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_lat_17_guards()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat17@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid; v uuid; it jsonb; num jsonb; f text; u uuid; w3 uuid; k uuid; b uuid; q text;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  u := (public.unit_upsert(c, '{"name_ar": "برميل", "allows_fractions": true}') ->> 'id')::uuid;
  b := (public.branch_upsert(c, '{"code": "NN", "name_ar": "فرع الشمال"}') ->> 'id')::uuid;
  w3 := (select id from public.warehouses where branch_id = b);
  it := public.item_upsert(c, jsonb_build_object('code', 'OIL', 'name_ar', 'زيت', 'base_unit_id', u, 'units', jsonb_build_array(jsonb_build_object('unit_id', u, 'factor', 1)))); k := (it ->> 'id')::uuid;
  v := (tests.pin_posted(r, jsonb_build_object('warehouse_id', w3, 'supplier_id', r ->> 's1', 'receipt_mode', 'later', 'lines', jsonb_build_array(tests.pin_l(k, 10, 5)))) ->> 'id')::uuid; perform tests.as_postgres();
  num := jsonb_build_array((select number from public.purchase_invoices where id = v)); f := tests.lat_print(r);
  return next is(tests.po_err(r, 'user', format('select public.item_upsert(%L, %L)', c, jsonb_build_object('id', k, 'track_batches', true))), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'track_batches', 'reason', 'open_documents', 'kind', 'purchase_open', 'documents', num)), 'the item keeps its batches');
  return next is(tests.po_err(r, 'user', format('select public.item_upsert(%L, %L)', c, jsonb_build_object('id', k, 'base_unit_id', r ->> 'piece', 'units', jsonb_build_array(jsonb_build_object('unit_id', r ->> 'piece', 'factor', 1), jsonb_build_object('unit_id', u, 'factor', 2))))) #>> '{detail,kind}', 'purchase_open', '... its base unit');
  return next is(tests.po_err(r, 'user', format('select public.unit_upsert(%L, %L)', c, jsonb_build_object('id', u, 'allows_fractions', false))), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'kind', 'purchase_open', 'documents', num, 'balances', 0)), 'the unit keeps its fractions: 9.5 of the 10 may come');
  return next is(tests.po_err(r, 'user', format('select public.branch_upsert(%L, %L)', c, jsonb_build_object('id', b, 'is_active', false))), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'purchase_open', 'documents', num)), 'the branch is not stopped');
  return next is(tests.lat_print(r), f, 'nothing was written');
  return next is(tests.po_err(r, 'user', format('select public.branch_upsert(%L, %L)', c, jsonb_build_object('id', b, 'name_ar', 'فرع الشمال 2', 'is_active', true))), null, 'its name is still changed');
  -- a warehouse that is not the branch's default
  perform tests.as_user(tests.tr_k(r, 'user')); w3 := (public.warehouse_upsert(c, jsonb_build_object('branch_id', b, 'code', 'N2', 'name_ar', 'مخزن 2')) ->> 'id')::uuid;
  n := (tests.pin_posted(r, jsonb_build_object('warehouse_id', (select id from public.warehouses where branch_id = b and is_default_sales), 'supplier_id', r ->> 's1', 'receipt_mode', 'later', 'lines', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, 5, jsonb_build_object('warehouse_id', w3))))) ->> 'id')::uuid;
  q := format('select public.warehouse_upsert(%L, %L)', c, jsonb_build_object('id', w3, 'is_active', false));
  return next is(tests.po_err(r, 'user', q) #- '{detail,documents}', '{"code": "IN_USE", "detail": {"field": "is_active", "reason": "open_documents", "kind": "purchase_open"}}', 'a warehouse that a line awaits is not stopped');
  perform tests.pin_cancel(r, 'user', n);
  return next is(tests.po_err(r, 'user', q), null, 'the purchase cancelled: stopped');
  -- received: nothing is held any more
  perform tests.as_postgres();
  perform tests.lat_npost(r, 'user', tests.lat_np(r, v, '[[1, 9.5]]', jsonb_build_object('warehouse_id', (select id from public.warehouses where branch_id = b and is_default_sales))));
  perform tests.lat_npost(r, 'user', tests.lat_np(r, v, '[[1, 0.5]]', jsonb_build_object('warehouse_id', (select id from public.warehouses where branch_id = b and is_default_sales))));
  return next is(tests.po_err(r, 'user', format('select public.branch_upsert(%L, %L)', c, jsonb_build_object('id', b, 'is_active', false))), null, 'all received: the branch is stopped as before');
  -- an item stopped after the post still comes in
  perform tests.as_postgres(); v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 2, 5))); update public.items set is_active = false where id = tests.tr_k(r, 'x'); update public.suppliers set is_active = false where id = tests.tr_k(r, 's1');
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, v, '[[1, 2]]')), null, 'an item and a supplier stopped since: the goods come in');
  return next is(tests.lat_broken(r), null, 'the invariants');
end $$;
