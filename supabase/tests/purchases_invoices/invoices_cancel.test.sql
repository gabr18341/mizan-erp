-- T005 Task 4 (migration 20270120000004): the cancel of a purchase invoice, the open-documents rule, the shortages rule.
--   pin_12 Review Focus 3: a cancel after part of the goods was sold => IN_USE {reason:'consumed'} (a batch, an untracked item); has_settlements;
--          PERIOD_CLOSED; a sound cancel gives the goods back at their cost (the average restored), reverses the entry, and keeps inventory = stock
--          value when the value left cannot carry the receipt's amount
--   pin_16 a draft purchase invoice and an open purchase order hold the item's stock identity (item_upsert IN_USE open_documents)
--   pin_17 purchase_order_from_shortages: the last supplier also from posted invoices; a fully received order line is no longer on order
-- Helpers: invoices.test.sql (tests.pin_*), and the files it names.

-- ------------------------------------------------------------------ pin_12 cancel
create or replace function tests.test_pin_12_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin12@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  ci uuid := tests.tr_k(r, 'ci'); t uuid := tests.tr_k(r, 't'); v_x date := tests.dd_today() + 100;
  o jsonb; e jsonb; v_s uuid; v_v uuid; v_b uuid; v_e uuid; c0 jsonb;
begin
  -- a batch of which 3 were sold
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(t, 10, 50, jsonb_build_object('batch_no', 'C-1', 'expiry_date', v_x)))));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(t, 3, 80)), jsonb_build_array(tests.sinv_p('cash', 240))));
  perform tests.sinv_post(r, 'user', v_s);
  v_b := (o -> 'lines' -> 0 ->> 'batch_id')::uuid;
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid);
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'consumed', 'line', 1, 'item_id', t, 'batch_id', v_b,
                   'received', 10, 'available', 7)), 'a batch of which 3 were sold: IN_USE {reason:consumed, line, item_id, batch_id, received, available}');
  -- an untracked item: the balance below what was received, even with allow_negative_stock on
  perform tests.stk_neg_off(c, 'true');
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 10, 10))));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 105, 20)), jsonb_build_array(tests.sinv_p('cash', 2100))));
  perform tests.sinv_post(r, 'user', v_s);
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid);
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'consumed', 'line', 1, 'item_id', a, 'received', 10, 'available', 5)),
                 'an untracked item sold below what was received: consumed (negative stock allowed or not)');
  perform tests.as_postgres();
  return next is((select status from public.purchase_invoices where id = (o ->> 'id')::uuid), 'posted', 'nothing changed');
  perform tests.stk_neg_off(c, 'false');
  -- a sound cancel: the goods leave at exactly their cost, the entry is reversed today
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 10, 100)),
         '{"extra_costs":[{"amount":50,"paid_by":"cash"}],"payments":[{"method":"cash","amount":200}]}'::jsonb));
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid, null);
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"required"}]'::jsonb, 'a posted invoice is cancelled with a reason');
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid, repeat('x', 401));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"too_long","max":400}]'::jsonb, '... of at most 400 characters');
  c0 := tests.pin_cancel(r, 'user', (o ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is(c0 ->> 'status', 'cancelled', 'cancelled');
  return next is((tests.stk_qty(c, ci), (select stock_value_base from public.item_costs where item_id = ci)), (0::numeric, 0::numeric), 'the 10 units left at their cost (1,050)');
  return next is((select string_agg(m.move_type || ':' || m.qty::numeric(20,2) || ':' || k.cost_amount::numeric(20,2), ',' order by m.created_at)
                    from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id where m.source_id = (o ->> 'id')::uuid),
                 'purchase_receipt:10.00:1050.00,purchase_return:-10.00:-1050.00', 'a purchase_return move of the same quantity and amount');
  return next is((select status from public.journal_entries where id = (o ->> 'entry_id')::uuid), 'reversed', 'the entry is reversed');
  return next is((select entry_date from public.journal_entries where id = (c0 ->> 'reversal_entry_id')::uuid), tests.dd_today(), '... by an entry of today');
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid);
  return next is(e, '{"code":"DOCUMENT_NOT_DRAFT","detail":{"status":"cancelled"}}'::jsonb, 'a cancelled invoice is final');
  -- the engine's exact purchase_return is the undo of one receipt of a purchase invoice line, once
  perform tests.as_postgres();
  return next is(tests.inv_verrs(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -10, null, 'purchase_return', 'purchase_invoice', %L, %L, now(), 1050)$q$,
                   c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), ci, o ->> 'id', o -> 'lines' -> 0 ->> 'line_id')),
                 '[{"field":"source_line_id","code":"conflict"}]'::jsonb, 'the engine refuses a second exact undo of the same receipt (conflict)');
  return next is(tests.inv_verrs(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -1, null, 'purchase_return', 'purchase_invoice', %L, null, now(), 1)$q$,
                   c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), ci, gen_random_uuid())),
                 '[{"field":"source_line_id","code":"not_found"}]'::jsonb, '... and an exact purchase_return that undoes no receipt (not_found)');
  -- the average comes back: 50 of B at 20, receive 50 at 40 (average 30), cancel => 50 at 20
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(bi, 50, 40))));
  perform tests.as_postgres();
  return next is(tests.stk_avg(bi), 30::numeric, 'B after the receipt: average 30');
  perform tests.pin_cancel(r, 'user', (o ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is((tests.stk_qty(c, bi), tests.stk_avg(bi), (select stock_value_base from public.item_costs where item_id = bi)), (50::numeric, 20::numeric, 1000::numeric),
                 'after the cancel: 50 at 20 again (value 1,000)');
  -- the old stock sold at the higher average: the value left (1,500) cannot carry the receipt (2,000): the move takes 1,500, 500 goes back to cogs
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(bi, 50, 40))));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 50, 60)), jsonb_build_array(tests.sinv_p('cash', 3000))));
  perform tests.sinv_post(r, 'user', v_s);
  perform tests.pin_cancel(r, 'user', (o ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is((tests.stk_qty(c, bi), (select stock_value_base from public.item_costs where item_id = bi)), (0::numeric, 0::numeric), 'B: nothing left, no value left');
  return next is((select tests.pin_entry(c, 'stock_cost_diff', m.id) from public.stock_moves m where m.source_id = (o ->> 'id')::uuid and m.move_type = 'purchase_return'),
                 '1141:500.00:0.00,5111:0.00:500.00', 'the 500 the stock no longer holds: Dr inventory / Cr 5111');
  return next is((select (k.cost_amount, k.cost_diff_amount, k.journal_entry_id)
                    from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_id = (o ->> 'id')::uuid and m.move_type = 'purchase_return'),
                 (-2000::numeric, -500::numeric, (select e.id from public.journal_entries e join public.stock_moves m on m.id = e.source_id
                                                   where e.source_type = 'stock_cost_diff' and m.source_id = (o ->> 'id')::uuid and m.move_type = 'purchase_return')),
                 '... posted by the engine and recorded on the move''s cost row (amount -2,000 = the receipt, cost_diff_amount, journal_entry_id)');
  return next is((select e.description from public.journal_entries e join public.stock_moves m on m.id = e.source_id
                   where e.source_type = 'stock_cost_diff' and m.source_id = (o ->> 'id')::uuid and m.move_type = 'purchase_return'),
                 'فرق تكلفة إلغاء فاتورة شراء: قيمة المخزون أقل من تكلفة الاستلام', '... its memo names the cancel, not a receipt (final fix wave A2)');
  -- a settled invoice
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_v := (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier',
           'party_id', r ->> 's1', 'amount', 10)) ->> 'id')::uuid;
  perform public.voucher_post(c, v_v);
  perform tests.as_postgres();
  insert into public.voucher_allocations (company_id, voucher_id, branch_id, document_type, document_id, currency, amount, rate_doc, rate_pay, amount_base)
  values (c, v_v, tests.tr_k(r, 'main'), 'purchase_invoice', (o ->> 'id')::uuid, 'SDG', 10, 1, 1, 10);
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid);
  return next is(e, '{"code":"IN_USE","detail":{"reason":"has_settlements"}}'::jsonb, 'a paid invoice: IN_USE has_settlements');
  -- a closed period today
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  perform tests.dd_period(c, tests.dd_today(), 'closed');
  e := tests.pin_cerr(r, 'user', (o ->> 'id')::uuid);
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'today''s period closed: PERIOD_CLOSED');
  perform tests.dd_period(c, tests.dd_today(), 'open');
  -- a branch manager of B cannot cancel an invoice of MAIN; a draft is cancelled without a reason and moves nothing
  e := tests.pin_cerr(r, 'bm_u', (o ->> 'id')::uuid);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the manager of B cannot cancel in MAIN');
  return query select * from tests.pin_ties(c, 'pin_12: ');
end $$;

-- ------------------------------------------------------------------ pin_16 open documents
create or replace function tests.test_pin_16_open_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin16@x.test'); c uuid := tests.tr_k(r, 'company'); v_i uuid; v_d uuid; p jsonb; e jsonb;
begin
  v_i := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'NP1', false);
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(v_i, 1, 10))));
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(v_i, 3)), '{"status":"sent"}'::jsonb);
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_i, 'track_batches', true)));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'track_batches', 'reason', 'open_documents',
                   'documents', jsonb_build_array('DRAFT-' || left(v_d::text, 8), p ->> 'number'))),
                 'a draft purchase invoice and an open purchase order hold the item (IN_USE open_documents)');
  perform tests.pin_cancel(r, 'user', v_d, null);
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_i, 'track_batches', true)));
  return next is(e -> 'detail' -> 'documents', jsonb_build_array(p ->> 'number'), '... the open order alone still does');
  perform public.purchase_order_close(c, (p ->> 'id')::uuid, 'ألغي');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_i, 'track_batches', true)));
  return next is(e, null, 'neither left: the item may change');
end $$;

-- ------------------------------------------------------------------ pin_17 shortages: the last supplier and the on-order rule
create or replace function tests.test_pin_17_shortages()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin17@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci');
  p jsonb; s jsonb;
begin
  perform tests.as_postgres();
  update public.items set min_stock = 200 where id = a;   -- 100 in W: short, no order ever named it
  update public.items set min_stock = 100 where id = ci;  -- nothing in W: short
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next is(s -> 'unassigned', jsonb_build_array(a, ci), 'no purchase yet: both short items are unassigned');
  perform public.purchase_order_close(c, (x ->> 'id')::uuid, null) from jsonb_array_elements(s -> 'orders') x;
  -- A bought from the USD supplier on an invoice (no order): its last supplier
  perform tests.pin_posted(r, tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(a, 1, 1))));
  -- C ordered from s1 with B; C received in full, B in part: the order is partly_received
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(ci, 10), tests.po_l(bi, 2)), '{"status":"sent"}'::jsonb);
  perform tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(
    tests.pin_l(ci, 10, 5, jsonb_build_object('order_line_id', p -> 'lines' -> 0 ->> 'line_id')),
    tests.pin_l(bi, 1, 5, jsonb_build_object('order_line_id', p -> 'lines' -> 1 ->> 'line_id')))));
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = (p ->> 'id')::uuid), 'partly_received', 'the order is partly received');
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next is(s -> 'on_order', '[]'::jsonb, 'C''s order line is fully received: C is no longer on order (Task 3b carry-over)');
  return next is(s -> 'unassigned', '[]'::jsonb, 'every short item has a last supplier now');
  perform tests.as_postgres();
  return next is((select string_agg(s2.code || ':' || it.code || ':' || l.qty::numeric(20,0), ',' order by it.code collate "C")
                    from jsonb_array_elements(s -> 'orders') x
                    join public.purchase_orders o on o.id = (x ->> 'id')::uuid
                    join public.suppliers s2 on s2.id = o.supplier_id
                    join public.purchase_order_lines l on l.order_id = o.id
                    join public.items it on it.id = l.item_id),
                 (select code from public.suppliers where id = tests.tr_k(r, 's2')) || ':A1:299,' || (select code from public.suppliers where id = tests.tr_k(r, 's1')) || ':C1:190',
                 'A goes to its invoice''s supplier (s2: 200 x 2 - 101), C to s1 again (100 x 2 - 10)');
end $$;
