-- T013 PR 3: every refusal of the four calls about claims, each with nothing written; replays; what a claim holds; its order.
--   clf_01 the claim: shape, right, invoice, date, lines (ref 10, 11, 14, 16, 17, 38, 51, 52)      clf_02 its settlement (ref 39, 40, 49), the settlement's cancel (ref 41, 55, 30)
--   clf_03 the claim's cancel (ref 29, 65), the invoice's (ref 28), the branch (ref 50)              clf_04 the same request again; another user; another payload
--   clf_05 the order awaits the lost goods again; units and cartons; the opening that is not undone    clf_06 the guards: the rows change as their triggers say and no other way
create or replace function tests.clf_shut(r jsonb, p_day date) returns void language plpgsql as $$ begin perform tests.as_postgres(); perform private.assert_period_open(tests.tr_k(r, 'company'), p_day);
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = tests.tr_k(r, 'company') and start_date <= p_day and end_date >= p_day; end $$;
create or replace function tests.test_clf_01_post()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clf01@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); d date := tests.dd_today(); v uuid; w uuid; i uuid; g uuid; b jsonb; q record; f text; n text;
begin
  w := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 3, 10)))) ->> 'id')::uuid; perform tests.as_postgres();
  i := tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 3, 10)))); perform tests.as_postgres();
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(x, 5, 10)), jsonb_build_object('invoice_date', d - 5));
  perform tests.lat_note(r, v, '[[1, 4]]', jsonb_build_object('note_date', d - 2)); select number into n from public.receipt_notes where invoice_id = v;
  update public.units set allows_fractions = false where id = tests.tr_k(r, 'piece');
  g := (select w2.id from public.purchase_invoice_lines w2 where w2.invoice_id = w); b := tests.clm_pl(v, '[[1, 1]]'); f := tests.clm_print(r);
  for q in select * from (values
      ('null', 'VALIDATION_FAILED claim/invalid', 'no claim'),
      ((b - 'request_id' - 'invoice_id' || '{"includes_expenses": true, "freight": 5}')::text, 'VALIDATION_FAILED freight/unknown includes_expenses/unknown request_id/required invoice_id/required', 'unknown keys, the carriage''s own among them; what is required'),
      ((b || '{"lines": [], "outcome": "yes", "notes": 5}')::text, 'VALIDATION_FAILED notes/invalid outcome/invalid lines/invalid', 'ref 38: no line'),
      ((b || jsonb_build_object('lines', (select jsonb_agg(b -> 'lines' -> 0) from generate_series(1, 201)), 'notes', repeat('س', 401), 'supplier_ref', 'x'))::text, 'VALIDATION_FAILED notes/too_long supplier_ref/not_allowed lines/too_many_lines', 'too many, too long; a reference without an answer'),
      ((b || jsonb_build_object('invoice_id', gen_random_uuid()))::text, 'NOT_FOUND', 'no such invoice'),
      ((b || jsonb_build_object('invoice_id', i))::text, 'VALIDATION_FAILED invoice_id/not_posted', 'ref 10: a draft'),
      ((b || jsonb_build_object('invoice_id', w))::text, 'VALIDATION_FAILED invoice_id/not_later', 'ref 11: its goods came in with it'),
      ((b || jsonb_build_object('claim_date', d + 1))::text, 'VALIDATION_FAILED claim_date/future', 'ref 17'), ((b || jsonb_build_object('claim_date', d - 6))::text, 'VALIDATION_FAILED claim_date/before_invoice', '...'), ((b || '{"claim_date": "2031-02-30"}')::text, 'VALIDATION_FAILED claim_date/invalid', '...'),
      ((b || jsonb_build_object('claim_date', d - 3))::text, 'VALIDATION_FAILED claim_date/before_receipt', 'ref 52: a part came later than that'),
      ((b || jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('invoice_line_id', g, 'qty', 1, 'reason', 'missing'), jsonb_build_object('invoice_line_id', 5, 'qty', 1, 'reason', 'lost'), 7)))::text, 'VALIDATION_FAILED 1.invoice_line_id/not_found 2.reason/invalid 2.invoice_line_id/invalid 3.line/invalid', 'a line of another invoice; ref 38: the reason'),
      (tests.clm_pl(v, '[[1, 0], [1, 1, {"unit_id": "00000000-0000-4000-8000-000000000001"}], [2, 1.0000001], [2, 1, {"price": 5, "reason": "damaged"}]]')::text, 'VALIDATION_FAILED 1.qty/invalid 2.unit_id/not_found 3.qty/invalid 4.price/unknown', 'ref 14: the quantity, the unit'),
      (tests.clm_pl(v, '[[2, 0.5]]')::text, 'VALIDATION_FAILED 1.qty/fraction_not_allowed', '... pieces are whole'),
      (tests.clm_pl(v, '[[1, 1], [1, 2]]')::text, 'VALIDATION_FAILED 2.lines/duplicate', 'ref 51: one entry for a line, a unit and a reason'),
      (tests.clm_pl(v, '[[1, 4], [1, 3, {"reason": "damaged"}]]')::text, 'VALIDATION_FAILED 2.qty/exceeds_remaining', 'ref 16: more than is awaited, all its entries together')) z(p, want, say) loop
    return next is(tests.lat_errs(tests.clm_err(r, q.p::jsonb)), q.want, q.say);
  end loop;
  return next is(tests.clm_err(r, tests.clm_pl(v, '[[1, 7]]')) #> '{detail,errors,0}', '{"line": 1, "field": "qty", "code": "exceeds_remaining", "ordered": 10, "received": 4, "short": 0, "remaining": 6}'::jsonb, '... with what is left');
  return next is(tests.clm_err(r, b || jsonb_build_object('claim_date', d - 3)) #> '{detail,errors,0}', jsonb_build_object('field', 'claim_date', 'code', 'before_receipt', 'note_date', d - 2, 'number', n), 'ref 52 names the note');
  return next is((tests.clm_err(r, b, 'km_u') ->> 'code', tests.clm_err(r, b, 'cash_u') ->> 'code'), ('INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text), 'not the storekeeper, not the cashier');
  return next is(tests.clm_err(r, b, 'bm_u') ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'nor a manager of another branch');
  return next is(f, tests.clm_print(r), 'nothing was written by any of them');
  -- a claim cancelled today: another of the same line is not dated before today; and the closed period
  perform tests.clm_cancel(r, tests.clm_new(r, v, '[[1, 1]]', jsonb_build_object('claim_date', d - 1)));
  return next is(tests.clm_err(r, b || jsonb_build_object('claim_date', d - 1)) #> '{detail,errors,0}', jsonb_build_object('field', 'claim_date', 'code', 'before_cost_change', 'date', d, 'what', 'cost'), 'ref 19: the goods are awaited again since today only');
  perform tests.clf_shut(r, d); f := tests.clm_print(r);
  return next is((tests.clm_err(r, b) ->> 'code', tests.clm_print(r)), ('PERIOD_CLOSED'::text, f), 'a closed period');
end $$;

create or replace function tests.test_clf_02_settle()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clf02@x.test'); d date := tests.dd_today(); v uuid; k uuid; b jsonb; q record; f text; a jsonb; s1 uuid; s2 uuid; rq uuid := gen_random_uuid();
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', d - 5)); k := tests.clm_new(r, v, '[[1, 6]]', jsonb_build_object('claim_date', d - 2)); b := tests.clm_spl(k, 'accepted', 100); f := tests.clm_print(r);
  for q in select * from (values ('null', 'VALIDATION_FAILED settle/invalid', 'nothing'), ('{"claim_id": 5, "outcome": "open", "amount": -1, "x": 1, "settle_date": "x"}', 'VALIDATION_FAILED x/unknown request_id/required claim_id/invalid outcome/invalid amount/invalid settle_date/invalid', 'the shape'),
      ((b || '{"amount": 0}')::text, 'VALIDATION_FAILED amount/invalid', 'ref 39'), ((b || '{"amount": 1.005}')::text, 'VALIDATION_FAILED amount/invalid', '... in piastres'), ((b || jsonb_build_object('supplier_ref', repeat('x', 61)))::text, 'VALIDATION_FAILED supplier_ref/too_long', 'the reference'),
      ((b || jsonb_build_object('claim_id', gen_random_uuid()))::text, 'NOT_FOUND', 'no such claim'), ((b || '{"amount": 600.01}')::text, 'VALIDATION_FAILED amount/exceeds_open', 'ref 39'),
      ((b || jsonb_build_object('settle_date', d + 1))::text, 'VALIDATION_FAILED settle_date/future', 'ref 49'), ((b || jsonb_build_object('settle_date', d - 3))::text, 'VALIDATION_FAILED settle_date/before_claim', '...')) z(p, want, say) loop
    return next is(tests.lat_errs(tests.clm_serr(r, q.p::jsonb)), q.want, q.say);
  end loop;
  return next is((tests.clm_serr(r, b || '{"amount": 601}') #> '{detail,errors,0,open}', tests.clm_serr(r, b || jsonb_build_object('settle_date', d - 3)) #>> '{detail,errors,0,claim_date}', tests.clm_serr(r, b, 'km_u') ->> 'code', tests.clm_print(r)), ('600.00'::jsonb, (d - 2)::text, 'INSUFFICIENT_PERMISSION'::text, f), 'with what is open and the claim''s day; nothing written');
  a := tests.clm_settle(r, tests.clm_spl(k, 'rejected', 250)); s1 := (a #>> '{settlement,id}')::uuid; a := tests.clm_settle(r, tests.clm_spl(k, 'accepted')); s2 := (a #>> '{settlement,id}')::uuid; f := tests.clm_print(r);
  return next is(tests.clm_serr(r, b) #> '{detail,errors,0}', '{"field": "claim_id", "code": "not_open", "status": "settled"}'::jsonb, 'ref 40: it is settled');
  -- the cancel of a settlement
  return next is(tests.lat_errs(tests.clm_scerr(r, s2, 'user', '  ', null)) || ' ' || tests.lat_errs(tests.clm_scerr(r, s2, 'user', repeat('س', 401))), 'VALIDATION_FAILED request_id/required reason/required VALIDATION_FAILED reason/too_long', 'ref 41');
  return next is((tests.clm_scerr(r, gen_random_uuid()) ->> 'code', tests.clm_scerr(r, s2, 'km_u') ->> 'code'), ('NOT_FOUND'::text, 'INSUFFICIENT_PERMISSION'::text), 'none such; no right');
  return next is(tests.clm_scerr(r, s1), '{"code": "IN_USE", "detail": {"reason": "not_last", "line_no": 2}}'::jsonb, 'ref 55: the last one first');
  return next is(tests.clm_print(r), f, 'nothing written');
  a := tests.clm_scancel(r, s2, 'user', rq); f := tests.clm_print(r);
  return next is((tests.clm_scancel(r, s2, 'user', rq) - 'replayed', tests.clm_print(r)), (a, f), 'the same request again: the same answer');
  return next is((tests.clm_scerr(r, s2, 'mgr_u', 'وافق المورد', rq), tests.clm_scerr(r, s2)), ('{"code": "DUPLICATE", "detail": {"field": "request_id"}}'::jsonb, '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "cancelled"}}'::jsonb), 'another user; another request: ref 30');
  return next is((tests.clm_scancel(r, s1) ->> 'open_amount', tests.clm_broken(r)), ('600.00'::text, null::text), 'then the first: the whole is open again');
  perform tests.clm_settle(r, b); select id into s1 from public.purchase_claim_settlements where claim_id = k and status = 'posted';
  perform tests.clf_shut(r, d); f := tests.clm_print(r);
  return next is((tests.clm_scerr(r, s1) ->> 'code', tests.clm_serr(r, tests.clm_spl(k, 'accepted')) ->> 'code', tests.clm_cerr(r, k) ->> 'code', tests.clm_print(r)), ('PERIOD_CLOSED'::text, 'PERIOD_CLOSED'::text, 'IN_USE'::text, f), 'a closed period');
end $$;

create or replace function tests.test_clf_03_cancel_and_holds()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clf03@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; k uuid; k2 uuid; s uuid; f text; p jsonb; rq uuid := gen_random_uuid(); a jsonb; n text; bi uuid := tests.tr_k(r, 'bi'); so constant text := 'VALIDATION_FAILED lines/stale(has_claims)';
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); k := tests.clm_new(r, v, '[[1, 2]]'); k2 := tests.clm_new(r, v, '[[1, 1]]'); f := tests.clm_print(r);
  return next is(tests.lat_errs(tests.clm_cerr(r, k, 'user', ' ', null)) || ' ' || tests.lat_errs(tests.clm_cerr(r, k, 'user', repeat('س', 401))), 'VALIDATION_FAILED request_id/required reason/required VALIDATION_FAILED reason/too_long', 'ref 41');
  return next is((tests.clm_cerr(r, gen_random_uuid()) ->> 'code', tests.clm_cerr(r, k2, 'km_u') ->> 'code'), ('NOT_FOUND'::text, 'INSUFFICIENT_PERMISSION'::text), 'none such; no right');
  return next is(tests.clm_cerr(r, k), '{"code": "IN_USE", "detail": {"reason": "later_event", "number": "CLM-MAIN-000002", "type": "claim"}}'::jsonb, 'ref 29: a later claim first');
  return next is(tests.pin_cerr(r, 'user', v) #> '{detail,errors}', '[{"field": "lines", "code": "stale", "reason": "has_claims", "number": "CLM-MAIN-000002", "settled": false}]'::jsonb, 'ref 28: the invoice waits for the latest claim');
  return next is(tests.clm_print(r), f, 'nothing written');
  s := (tests.clm_settle(r, tests.clm_spl(k2, 'accepted', 40)) #>> '{settlement,id}')::uuid;
  return next is((tests.clm_cerr(r, k2), tests.pin_cerr(r, 'user', v) #> '{detail,errors,0,settled}'), ('{"code": "IN_USE", "detail": {"reason": "claim_settled"}}'::jsonb, 'true'::jsonb), 'ref 29, 28: settled in part: the settlement first. An accepted claim is no «has returns»');
  perform tests.clm_scancel(r, s); a := tests.clm_cancel(r, k2, 'user', rq); f := tests.clm_print(r);
  return next is((tests.clm_cancel(r, k2, 'user', rq) - 'replayed', a ->> 'status', a ->> 'receipt_status', tests.clm_print(r)), (a, 'cancelled'::text, 'none'::text, f), 'cancelled; the same request again');
  return next is((tests.clm_cerr(r, k2, 'mgr_u', 'وصلت البضاعة', rq) ->> 'code', tests.clm_cerr(r, k2)), ('DUPLICATE'::text, '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "cancelled"}}'::jsonb), 'another user; another request: ref 30');
  perform tests.clm_cancel(r, k); perform tests.pin_cancel(r, 'user', v); perform tests.as_postgres();
  return next is((select status from public.purchase_invoices where id = v), 'cancelled', 'both cancelled: the invoice too');
  return next is(tests.lat_errs(tests.clm_err(r, tests.clm_pl(v, '[[1, 1]]'))), 'VALIDATION_FAILED invoice_id/not_posted', '... and no claim on it any more');
  -- a later return or price credit cannot be cancelled: neither can the claim
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); perform tests.lat_note(r, v, '[[1, 5]]'); k := tests.clm_new(r, v, '[[1, 2]]'); n := tests.clm_ret(r, tests.clm_rl(v, '[[1, 1]]')) ->> 'number';
  return next is(tests.clm_cerr(r, k) -> 'detail', jsonb_build_object('reason', 'later_event', 'number', n, 'type', 'return'), 'ref 29: a later return');
  return next is(tests.pin_cerr(r, 'user', v) #>> '{detail,reason}', 'has_returns', 'the invoice: what nothing undoes is said first');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); k := tests.clm_new(r, v, '[[1, 2]]'); n := tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 10)) ->> 'number'; perform tests.clm_new(r, v, '[[1, 1]]');
  return next is(tests.clm_cerr(r, k) -> 'detail', jsonb_build_object('reason', 'later_event', 'number', n, 'type', 'price_credit'), 'ref 29: a later price credit, before a later claim');
  -- ref 65: a stopped warehouse, another base unit, a stopped branch
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 2, 100, jsonb_build_object('warehouse_id', r ->> 'w2')))); k := tests.clm_new(r, v, '[[1, 2]]');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.warehouse_upsert(c, jsonb_build_object('id', r ->> 'w2', 'is_active', false)); f := tests.clm_print(r);
  return next is(tests.clm_cerr(r, k) -> 'detail', jsonb_build_object('reason', 'warehouse_inactive', 'warehouse_id', r -> 'w2'), 'ref 65: the goods would be awaited in a stopped warehouse');
  perform tests.as_postgres(); update public.warehouses set is_active = true where id = tests.tr_k(r, 'w2'); update public.items set base_unit_id = tests.tr_k(r, 'carton') where id = x; f := tests.clm_print(r);
  return next is((tests.clm_cerr(r, k) -> 'detail', tests.clm_print(r)), (jsonb_build_object('reason', 'item_changed', 'item_id', x), f), 'ref 65: the item is counted in another unit now');
  update public.items set base_unit_id = tests.tr_k(r, 'piece') where id = x; perform tests.clm_cancel(r, k);
  -- branch B: an open claim holds it; settled, it is stopped; then neither is cancelled
  v := (tests.pin_posted(r, jsonb_build_object('warehouse_id', r ->> 'wb', 'supplier_id', r ->> 's1', 'receipt_mode', 'later', 'lines', jsonb_build_array(tests.pin_l(x, 5, 9)))) ->> 'id')::uuid; k := tests.clm_new(r, v, '[[1, 5]]');
  select number into n from public.purchase_claims where id = k; perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format('select public.branch_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', r ->> 'b', 'is_active', false))), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'claim_open', 'documents', jsonb_build_array(n))), 'ref 50: a branch with an open claim');
  s := (tests.clm_settle(r, tests.clm_spl(k, 'rejected')) #>> '{settlement,id}')::uuid; perform tests.as_user(tests.tr_k(r, 'user')); perform public.branch_upsert(c, jsonb_build_object('id', r ->> 'b', 'is_active', false)); f := tests.clm_print(r);
  return next is((tests.clm_scerr(r, s) -> 'detail', tests.clm_print(r)), (jsonb_build_object('reason', 'branch_inactive', 'branch_id', r -> 'b'), f), 'ref 65: no claim is opened again in a stopped branch');
  perform tests.as_postgres(); update public.branches set is_active = true where id = tests.tr_k(r, 'b'); perform tests.clm_scancel(r, s); update public.branches set is_active = false where id = tests.tr_k(r, 'b'); f := tests.clm_print(r);
  return next is((tests.clm_cerr(r, k) -> 'detail', tests.clm_print(r)), (jsonb_build_object('reason', 'branch_inactive', 'branch_id', r -> 'b'), f), '... nor cancelled there');
  return next is(tests.clm_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_clf_04_the_same_request()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clf04@x.test'); v uuid; b jsonb; a jsonb; f text; sb jsonb; sa jsonb; k uuid;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), '{"extra_costs": [{"amount": 50, "paid_by": "supplier"}]}'); perform tests.lat_note(r, v, '[[1, 6]]');
  b := tests.clm_pl(v, '[[1, 2]]'); a := tests.clm_post(r, b); k := (a ->> 'id')::uuid; f := tests.clm_print(r);
  return next is((tests.clm_post(r, b) - 'replayed', tests.clm_post(r, b) -> 'replayed', tests.clm_print(r)), (a, 'true'::jsonb, f), 'the claim again: the stored answer, the split too; one document');
  return next is((tests.clm_err(r, b, 'mgr_u'), tests.lat_errs(tests.clm_err(r, b || '{"notes": "غيره"}'))), ('{"code": "DUPLICATE", "detail": {"field": "request_id"}}'::jsonb, 'VALIDATION_FAILED request_id/conflict'::text), 'another user; another payload');
  sb := tests.clm_spl(k, 'accepted', 50); sa := tests.clm_settle(r, sb); f := tests.clm_print(r);
  return next is((tests.clm_settle(r, sb) - 'replayed', tests.clm_print(r)), (sa, f), 'the settlement again: one document');
  return next is((tests.clm_serr(r, sb, 'mgr_u') ->> 'code', tests.lat_errs(tests.clm_serr(r, sb || '{"amount": 60}'))), ('DUPLICATE'::text, 'VALIDATION_FAILED request_id/conflict'::text), 'another user; another payload');
  return next is((tests.lat_errs(tests.clm_err(r, tests.clm_pl(v, '[[1, 1]]') || jsonb_build_object('request_id', sb -> 'request_id'))), tests.lat_errs(tests.clm_rerr(r, tests.clm_rl(v, '[[1, 1]]'), 'user', (sb ->> 'request_id')::uuid)), tests.clm_print(r)),
                 ('VALIDATION_FAILED request_id/conflict'::text, 'VALIDATION_FAILED request_id/conflict'::text, f), 'the id of a settlement serves no claim and no return');
end $$;

create or replace function tests.test_clf_05_order_and_units()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clf05@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); x uuid := tests.tr_k(r, 'x'); o jsonb; ol uuid; oid uuid; v uuid; p jsonb; k uuid; ids uuid;
begin
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(bi, 5, jsonb_build_object('unit_id', r ->> 'carton'))), '{"status": "sent"}'); ol := (o #>> '{lines,0,line_id}')::uuid; oid := (o ->> 'id')::uuid;
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(bi, 5, 240, jsonb_build_object('unit_id', r ->> 'carton', 'order_line_id', ol)))); perform tests.lat_note(r, v, '[[1, 3]]');
  p := tests.clm_post(r, tests.clm_pl(v, jsonb_build_array(jsonb_build_array(1, 1), jsonb_build_array(1, 7, jsonb_build_object('unit_id', r ->> 'piece', 'reason', 'damaged'))))); k := (p ->> 'id')::uuid;
  return next is(concat_ws(' ', p #>> '{lines,0,base_qty}', p #>> '{lines,1,base_qty}', p ->> 'amount', p ->> 'receipt_status'), '12 7 380.00 partial', 'a carton and 7 pieces of 240 a carton: 240 + 140');
  return next is(p -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'ORDER_STILL_OPEN', 'line', null, 'detail', jsonb_build_object('order_id', oid, 'number', o ->> 'number'))), 'the order awaits them again: said, with its number');
  return next is((select (l.received_qty, l.in_transit_qty, d.status)::text from public.purchase_order_lines l join public.purchase_orders d on d.id = l.order_id where l.id = ol), '(3.000000,0.416667,partly_received)', '... 3 received, 5 pieces on the way');
  perform tests.clm_cancel(r, k);
  return next is((select (l.received_qty, l.in_transit_qty)::text from public.purchase_order_lines l where l.id = ol), '(3.000000,2.000000)', 'cancelled: 2 on the way');
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]')); perform tests.as_user(tests.tr_k(r, 'user')); perform public.purchase_order_close(c, oid, 'لن تأتي'); perform tests.as_postgres(); perform tests.clm_cancel(r, (p ->> 'id')::uuid);
  return next is((select status from public.purchase_orders where id = oid), 'closed', 'a closed order stays closed');
  return next is(tests.clm_broken(r), null, 'the invariants');
  -- an opening whose units a claim's carriage was shared over is not undone
  perform tests.as_user(tests.tr_k(r, 'user'));
  ids := (public.opening_stock_apply(c, jsonb_build_array(tests.os_row((select code from public.warehouses where id = tests.tr_k(r, 'w')), 'X1', 'حبة', 5, 10))) ->> 'id')::uuid;
  perform tests.as_postgres();
  insert into public.item_value_shifts (company_id, branch_id, item_id, source_type, source_id, received_amount, inventory_amount, cogs_amount, received_qty, kept_qty, pool_qty, own_transit_qty, shift_date, created_at)
    values (c, tests.tr_k(r, 'main'), x, 'purchase_claim', gen_random_uuid(), 0, 0, 0, 0, 0, 5, 0, tests.dd_today(), clock_timestamp());
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format('select public.opening_stock_undo(%L, %L, %L)', c, ids, 'سبب')) #> '{detail,errors,0}', jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'later_move', 'item_id', x), 'the opening is not undone after a value shared since');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_clf_06_guards()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clf06@x.test'); v uuid; k uuid; p jsonb; q record; ret uuid; g uuid;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), '{"extra_costs": [{"amount": 50, "paid_by": "supplier"}]}'); perform tests.lat_note(r, v, '[[1, 6]]');
  p := tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]', '{"outcome": "accepted"}')); k := (p ->> 'id')::uuid; ret := (p #>> '{settlement,purchase_return_id}')::uuid; g := (tests.clm_ret(r, tests.clm_rl(v, '[[1, 1]]')) ->> 'id')::uuid;
  for q in select * from (values ('update public.purchase_claims set number = ''X'' where id = %1$L'), ('update public.purchase_claims set goods_amount = 1 where id = %1$L'), ('delete from public.purchase_claims where id = %1$L'), ('update public.purchase_claims set status = ''open'', party_snapshot = null where id = %1$L'),
      ('update public.purchase_claim_lines set qty = 9 where claim_id = %1$L'), ('delete from public.purchase_claim_lines where claim_id = %1$L'), ('update public.purchase_claim_settlements set amount = 1 where claim_id = %1$L'), ('delete from public.purchase_claim_settlements where claim_id = %1$L'),
      ('update public.purchase_cost_spreads set amount = 1 where source_id = %1$L'), ('delete from public.item_value_shifts where source_id = %1$L'), ('update public.purchase_returns set total = 1 where id = %2$L'), ('delete from public.purchase_returns where id = %2$L')) z(s) loop
    return next is(tests.rcp_msg(format(q.s, k, ret)), 'DOCUMENT_NOT_DRAFT', format(q.s, '..', '..'));
  end loop;
  return next ok(tests.rcp_msg(format('update public.purchase_returns set status = ''cancelled'', cancelled_at = now(), cancelled_by = %L, cancel_reason = ''x'', cancel_request_id = gen_random_uuid(), reversal_entry_id = journal_entry_id where id = %L', r ->> 'user', g)) like '%purchase_returns_status_check%', 'goods returned are never cancelled');
  return next ok(tests.rcp_msg(format('update public.purchase_returns set status = ''cancelled'' where id = %L', ret)) like '%purchase_returns_status_check%', 'a cancel without its stamp');
end $$;
