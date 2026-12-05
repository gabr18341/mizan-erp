-- T004 Task 2: FEFO and batches, cancelling an invoice, settlement, the stock policy, dates, states at post, scope and cost confidentiality
-- (migration 20270112000002). Helpers: invoices.test.sql (tests.sinv_*), tests.stk_* (stock_engine.test.sql), tests.dd_* (stock_vouchers_dates.test.sql).

-- a tracked item with two batches in W (expiry in 30 and 90 days from today): B1 5 @ 10, B2 10 @ 12; returns {item, b1, b2}
create or replace function tests.sinv_tracked(r jsonb)
returns jsonb language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); v_i uuid; v_b1 uuid; v_b2 uuid;
begin
  v_i := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'TRK1', true);
  v_b1 := tests.stk_batch(c, v_i, 'LOT-1', tests.dd_today() + 30);
  v_b2 := tests.stk_batch(c, v_i, 'LOT-2', tests.dd_today() + 90);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), v_i, 5, 10, v_b1);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), v_i, 10, 12, v_b2);
  return jsonb_build_object('item', v_i, 'b1', v_b1, 'b2', v_b2);
end $$;

create or replace function tests.sinv_bal(p_company uuid, p_item uuid, p_batch uuid default null)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return coalesce((select sum(qty) from public.stock_balances where company_id = p_company and item_id = p_item and batch_id is not distinct from p_batch), 0);
end $$;

-- ------------------------------------------------------------------ 09 FEFO, batch rows, cancel restores the batches and both entries
create or replace function tests.test_sinv_09_fefo_and_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si09@x.test'); c uuid := tests.tr_k(r, 'company'); t jsonb := tests.sinv_tracked(r); i uuid := (t ->> 'item')::uuid;
  b1 uuid := (t ->> 'b1')::uuid; b2 uuid := (t ->> 'b2')::uuid; v_id uuid; o jsonb; e jsonb; v_e uuid; v_c uuid; v_val numeric; v_cogs numeric; v_n int;
begin
  perform tests.as_postgres();
  v_val := (select stock_value_base from public.item_costs where company_id = c and item_id = i);
  -- 8 pieces, no batch named: FEFO takes LOT-1 (5, the earlier expiry) then LOT-2 (3)
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 8, 30)));
  v_id := (o ->> 'id')::uuid;
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b1, 'base_qty', 5), jsonb_build_object('line_no', 1, 'batch_id', b2, 'base_qty', 3)), 'FEFO: 5 from the earlier expiry, 3 from the next');
  return next is(tests.sinv_bal(c, i, b1), 0::numeric, 'LOT-1 is empty');
  return next is(tests.sinv_bal(c, i, b2), 7::numeric, 'LOT-2 has 7');
  return next is((select count(*)::int from public.sales_invoice_line_batches where invoice_id = v_id), 2, 'two batch rows are stored');
  return next is((select count(*)::int from public.stock_moves where source_type = 'sales_invoice' and source_id = v_id and move_type = 'sale'), 2, 'two sale moves (one per batch)');
  v_e := tests.sinv_entry(c, v_id); v_c := tests.sinv_entry(c, v_id, 'sales_invoice_cogs');
  v_cogs := (select sum(debit) from public.journal_lines where entry_id = v_c);
  return next is(v_cogs, (select - sum(k.cost_amount) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_id = v_id and m.move_type = 'sale'),
                 'the cost entry is exactly the sum of the engine''s cost amounts');
  return next ok(v_cogs > 0, '... and not zero');
  -- cancel: a reason is required, then both entries are reversed and the stock is back in its batches at the same value
  e := tests.sinv_cerr(r, 'user', v_id, '  ');
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a posted invoice needs a reason to cancel');
  e := tests.sinv_cerr(r, 'user', v_id, repeat('x', 401));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, '... of at most 400 characters');
  o := tests.sinv_cancel(r, 'user', v_id, 'خطأ في الإدخال');
  return next is(o ->> 'status', 'cancelled', 'cancelled');
  perform tests.as_postgres();
  return next is(tests.sinv_bal(c, i, b1), 5::numeric, 'LOT-1 is back (5)');
  return next is(tests.sinv_bal(c, i, b2), 10::numeric, 'LOT-2 is back (10)');
  return next is((select stock_value_base from public.item_costs where company_id = c and item_id = i), v_val, 'the stock value is exactly what it was');
  return next is((select count(*)::int from public.stock_moves where source_type = 'sales_invoice' and source_id = v_id and move_type = 'sale_return'), 2, 'two sale_return moves, one per batch');
  return next is((select string_agg(batch_id::text || ':' || qty, ',' order by batch_id::text collate "C") from public.stock_moves where source_id = v_id and move_type = 'sale_return'),
                 (select string_agg(x, ',' order by x collate "C") from (select b1::text || ':5.000000' as x union all select b2::text || ':3.000000') q), '... into the same batches, the same quantities');
  return next is((select string_agg(status, ',' order by source_type collate "C") from public.journal_entries where company_id = c and source_id = v_id), 'reversed,reversed', 'both original entries are marked reversed');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'reversal' and source_id in (v_e, v_c)), 2, 'two reversal entries');
  return next is(tests.sinv_lines((o ->> 'reversal_entry_id')::uuid), 'cash:C:240 sales:D:240', 'the revenue reversal mirrors the entry (Dr sales / Cr cash)');
  return next is((select reversal_entry_id is not null and cogs_reversal_entry_id is not null and cancelled_at is not null and cancel_reason = 'خطأ في الإدخال' and cancelled_by = (r ->> 'user')::uuid
                    from public.sales_invoices where id = v_id), true, 'the invoice records both reversals, the reason and who cancelled');
  return next is(tests.stk_key_balance(c, 'sales'), 0::numeric, 'sales nets to zero');
  return next is(tests.stk_key_balance(c, 'cogs'), 0::numeric, 'cost of goods sold nets to zero');
  return next is(tests.stk_key_balance(c, 'cash'), 0::numeric, 'the cash account nets to zero: the sale was the only movement and the cancel returned it');
  return next is(tests.stk_key_balance(c, 'inventory'), (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = c), 'the inventory account equals the stock value again (the cost entry and the return are mirrored)');
  return next is(o -> 'cogs_entry_id', null::jsonb, 'the cancel result names no cost entry');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'sales_invoice_cancel' and record_id = v_id), 1, 'the cancel is audited');
  -- a cancelled invoice is final
  e := tests.sinv_cerr(r, 'user', v_id);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'cancelled')), 'a second cancel: DOCUMENT_NOT_DRAFT');
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'cancelled')), 'it cannot be posted');
  perform tests.as_postgres();
  return next throws_ok(format($q$update public.sales_invoices set status = 'posted' where id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'nor revived');
  -- a named batch: only that batch
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 2, 30, jsonb_build_object('batch_id', b2))));
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b2, 'base_qty', 2)), 'a named batch is the one used');
  return next is(tests.sinv_bal(c, i, b1), 5::numeric, '... FEFO is not consulted');
  -- a batch that is not the item's
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(i, 1, 30, jsonb_build_object('batch_id', gen_random_uuid())))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_found"}]'::jsonb, 'an unknown batch');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 30, jsonb_build_object('batch_id', b1)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_tracked"}]'::jsonb, 'a batch for an untracked item');
  -- a line that sells more than one batch holds plus the next: 5 + 8 = 13 of 15 left (LOT-1 5, LOT-2 8)
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 13, 30)));
  return next is(jsonb_array_length(o -> 'batches'), 2, 'two batch rows again');
  return next is(tests.sinv_bal(c, i), 0::numeric, 'the item is sold out');
end $$;

-- ------------------------------------------------------------------ 10 cancel rules and settlement by a receipt
create or replace function tests.test_sinv_10_cancel_rules_and_settlement()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc'); box uuid := tests.tr_k(r, 'box');
  v_d uuid; v_id uuid; v_v uuid; o jsonb; e jsonb; v_w text;
begin
  -- a draft is cancelled without reason and without effects
  v_d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  perform tests.as_postgres();
  v_w := (select count(*) from public.journal_entries where company_id = c) || '/' || (select count(*) from public.stock_moves where company_id = c);
  o := tests.sinv_cancel(r, 'user', v_d, null);
  return next is(o ->> 'status', 'cancelled', 'a draft can be cancelled');
  return next is(o -> 'reversal_entry_id', 'null'::jsonb, '... no reversal');
  perform tests.as_postgres();
  return next is((select count(*) from public.journal_entries where company_id = c) || '/' || (select count(*) from public.stock_moves where company_id = c), v_w, '... no entry and no move');
  e := tests.sinv_perr(r, 'user', v_d);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'cancelled')), 'a cancelled draft cannot be posted');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('id', v_d)));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', '... nor saved');
  e := tests.sinv_cerr(r, 'user', gen_random_uuid());
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown invoice');
  e := tests.sinv_cerr(r, 'user', v_d, repeat('y', 401));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'an over-long reason is refused even on a cancelled one (checked first)');

  -- a credit invoice settled by a receipt
  v_id := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', cc)) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select total || ':' || is_open from private.settlement_sales_invoices where id = v_id), '100.00:true', 'the settlement view: the open amount (the credit portion) and open');
  return next is((select relation::text from private.settlement_sources where document_type = 'sales_invoice'), 'private.settlement_sales_invoices', 'registered as a settleable document type');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_v := tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', cc, 'amount', 60,
           'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_id, 'amount', 60))));
  return next ok(v_v is not null, 'a receipt settles 60 of it');
  e := tests.inv_err(format($q$select tests.vc_post(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', cc, 'amount', 50,
           'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_id, 'amount', 50)))::text));
  return next is(e ->> 'code', 'VALIDATION_FAILED', '50 more would exceed the open 40: refused');
  e := tests.sinv_cerr(r, 'user', v_id);
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'has_settlements')), 'a settled invoice cannot be cancelled: IN_USE {reason: has_settlements}');
  perform tests.as_postgres();
  return next is((select status from public.sales_invoices where id = v_id), 'posted', '... it stays posted');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, v_v, 'سبب');
  o := tests.sinv_cancel(r, 'user', v_id, 'بعد إلغاء السند');
  return next is(o ->> 'status', 'cancelled', 'after the receipt is cancelled, the invoice can be too');
  return next is(tests.sinv_party_balance(c, cc), 0::numeric, 'the customer owes nothing');
  perform tests.as_postgres();
  return next is((select is_open from private.settlement_sales_invoices where id = v_id), false, 'a cancelled invoice is not open for settlement');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select tests.vc_post(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', cc, 'amount', 10,
           'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_id, 'amount', 10)))::text));
  return next is(e ->> 'code', 'VALIDATION_FAILED', '... nothing can be allocated to it');
  -- permission: the storekeeper and the cashier cannot cancel, the manager can
  v_id := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25))) ->> 'id')::uuid;
  e := tests.sinv_cerr(r, 'cash_u', v_id);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot cancel');
  o := tests.sinv_cancel(r, 'mgr_u', v_id, 'سبب');
  return next is(o ->> 'status', 'cancelled', 'a branch manager can');
end $$;

-- ------------------------------------------------------------------ 11 the stock policy: INSUFFICIENT_STOCK writes nothing, NEGATIVE_STOCK is a warning
create or replace function tests.test_sinv_11_stock_policy()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); v_id uuid; o jsonb; e jsonb; v_w text;
begin
  -- the default (no setting): a sale of more than the stock goes through with a warning
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 150, 1)));
  return next is(o ->> 'status', 'posted', 'allow_negative_stock absent: the sale posts');
  return next is(o -> 'warnings' -> 0 ->> 'code', 'NEGATIVE_STOCK', '... with a NEGATIVE_STOCK warning');
  return next is((o -> 'warnings' -> 0 ->> 'line')::int, 1, '... naming the line');
  return next is(o::text !~* 'cost', true, '... and no cost anywhere in the result');
  return next is(tests.sinv_bal(c, a), -50::numeric, 'the balance is -50');
  perform tests.stk_neg_off(c, 'true');
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 1)));
  return next is(o -> 'warnings' -> 0 ->> 'code', 'NEGATIVE_STOCK', 'allow_negative_stock = true: the warning');
  -- now strictly false: refused, nothing written, no number consumed
  perform tests.as_postgres();
  perform tests.stk_neg_off(c, 'false');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, a, 60, 10);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 50, 1)), jsonb_build_array(tests.sinv_p('cash', 50))));
  v_w := tests.tr_written(c);
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', a, 'warehouse_id', w, 'available', 9, 'requested', 50)), 'false: INSUFFICIENT_STOCK {item_id, warehouse_id, available, requested}');
  return next is(tests.tr_written(c), v_w, '... nothing is written (no move, no entry, no number)');
  return next is(tests.sinv_status(v_id), 'draft', '... the draft is still a draft');
  return next is(e::text !~* 'cost', true, '... and the error has no cost');
  -- the number was not consumed: the next post gets the next number after the two already taken (150 + 1 earlier)
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 9, 1)));
  return next matches(o ->> 'number', '^INV-.+-000003$', 'the failed post consumed no number');
  -- two lines of one item together exceed the stock: judged on the total, in the first failing move
  perform tests.as_postgres();
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, a, 10, 10);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 6, 1), tests.sinv_l(a, 6, 1)), jsonb_build_array(tests.sinv_p('cash', 12))));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'two lines of one item are judged together');
  return next is(tests.sinv_bal(c, a), 10::numeric, '... and the first line''s move was rolled back');
end $$;

-- ------------------------------------------------------------------ 12 dates: back-dating, the count and period guards (no test depends on the calendar)
create or replace function tests.test_sinv_12_dates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si12@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1); v_old date := tests.dd_od();
  v_id uuid; o jsonb; e jsonb; k1 uuid; v_e uuid;
begin
  perform tests.dd_cover(c, v_c - 5);
  -- a back-dated invoice: entries carry the invoice date, moves are stamped at the end of that day, the real clocks are real
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 100)), jsonb_build_object('invoice_date', v_p)));
  o := tests.sinv_post(r, 'user', v_id);
  return next is(o ->> 'invoice_date', v_p::text, 'the invoice keeps its date');
  return next is(tests.dd_edates(c, 'sales_invoice', v_id), v_p::text, 'the revenue entry is dated the invoice date');
  return next is(tests.dd_edates(c, 'sales_invoice_cogs', v_id), v_p::text, '... and the cost entry');
  return next is(tests.dd_mdates(c, 'sales_invoice', v_id), v_p::text, 'the moves are dated the invoice date');
  return next ok(tests.dd_mreal(c, 'sales_invoice', v_id), '... created_at is today');
  perform tests.as_postgres();
  return next is((select (posted_at at time zone 'Africa/Khartoum')::date from public.sales_invoices where id = v_id), v_t, 'posted_at is the real time');
  return next is((select (m.move_date at time zone 'Africa/Khartoum')::time from public.stock_moves m where m.source_id = v_id limit 1), time '23:59:59.999999', 'the move is stamped at the end of its day');
  return next is(tests.sinv_bal(c, a), 96::numeric, 'cost and balance are the current ones');
  -- cancel is dated today whatever the invoice date
  o := tests.sinv_cancel(r, 'user', v_id, 'سبب');
  return next is((select entry_date from public.journal_entries where id = (o ->> 'reversal_entry_id')::uuid), v_t, 'the reversal is dated today');
  perform tests.as_postgres();
  return next is((select (move_date at time zone 'Africa/Khartoum')::date from public.stock_moves where source_id = v_id and move_type = 'sale_return' limit 1), v_t, '... and so is the stock return');
  -- a future date at post (the draft cannot hold one, so it is forced)
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  perform tests.as_postgres();
  update public.sales_invoices set invoice_date = v_t + 1 where id = v_id;
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_date","code":"future"}]'::jsonb, 'a future date is refused at post');
  -- a closed period
  perform tests.dd_period(c, v_old, 'closed');
  perform tests.as_postgres();
  update public.sales_invoices set invoice_date = v_old where id = v_id;
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a closed period: PERIOD_CLOSED');
  return next is(tests.sinv_status(v_id), 'draft', '... nothing posted');
  perform tests.dd_period(c, v_old, 'open');
  -- on or before a posted count of the item in the warehouse
  k1 := tests.dd_count(r, 'w', '{}'::jsonb, jsonb_build_array(tests.cn_l(a, 90)), v_c);
  perform tests.as_postgres();
  update public.sales_invoices set invoice_date = v_c where id = v_id;
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'invoice_date', 'code', 'before_count', 'count_id', k1,
                   'count_number', (select number from public.stock_counts where id = k1), 'count_date', v_c)), 'on the day of a posted count: invoice_date/before_count {count_id, count_number, count_date}');
  perform tests.as_postgres();
  update public.sales_invoices set invoice_date = v_c + 1 where id = v_id;
  o := tests.sinv_post(r, 'user', v_id);
  return next is(o ->> 'status', 'posted', 'the day after the count posts');
end $$;

-- ------------------------------------------------------------------ 13 the state of the world at post: warehouse, customer, items, R54, open documents
create or replace function tests.test_sinv_13_states_at_post()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si13@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc'); main uuid := (r ->> 'main')::uuid;
  v_w2 uuid; v_i uuid; v_id uuid; v_d uuid; e jsonb; o jsonb; v_lab text; v_u uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_w2 := (public.warehouse_upsert(c, jsonb_build_object('branch_id', main, 'code', 'W9', 'name_ar', 'مخزن 9')) ->> 'id')::uuid;
  v_i := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'NEW1', false);
  -- a draft is an open document: it holds its warehouse and its items
  v_d := (public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', v_w2, 'lines', jsonb_build_array(tests.sinv_l(v_i, 1, 10)))) ->> 'id')::uuid;
  v_lab := 'DRAFT-' || left(v_d::text, 8);
  e := tests.inv_err(format($q$select public.warehouse_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_w2, 'is_active', false)::text));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', jsonb_build_array(v_lab))),
                 'a draft invoice holds its warehouse: IN_USE open_documents');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_i, 'track_batches', true)::text));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'track_batches', 'reason', 'open_documents', 'documents', jsonb_build_array(v_lab))),
                 'a draft invoice holds the stock identity of its items: IN_USE open_documents');
  perform tests.sinv_cancel(r, 'user', v_d, null);
  perform public.warehouse_upsert(c, jsonb_build_object('id', v_w2, 'is_active', false));
  perform public.item_upsert(c, jsonb_build_object('id', v_i, 'track_batches', true));
  return next ok(true, 'once the draft is cancelled both can change');
  -- a stopped warehouse: the save refuses it, the post of an older draft refuses it
  e := tests.sinv_serr(r, 'user', jsonb_build_object('warehouse_id', v_w2, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 10))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_w2)), 'a stopped warehouse cannot be sold from');
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  perform tests.as_postgres();
  update public.sales_invoices set warehouse_id = v_w2 where id = v_id;
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_w2)), 'the post refuses it too');
  perform tests.as_postgres();
  update public.sales_invoices set warehouse_id = (r ->> 'w')::uuid where id = v_id;
  -- the customer at post: stopped, restricted to another branch
  update public.customers set is_active = false where id = cc;
  v_d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  perform tests.as_postgres();
  update public.sales_invoices set customer_id = cc where id = v_d;
  e := tests.sinv_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"inactive"}]'::jsonb, 'a customer stopped after the draft: customer_id/inactive');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('customer_id', cc)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"inactive"}]'::jsonb, '... and at save');
  perform tests.as_postgres();
  update public.customers set is_active = true, all_branches = false where id = cc;
  insert into public.customer_branches (company_id, customer_id, branch_id) values (c, cc, (r ->> 'b')::uuid);
  e := tests.sinv_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"branch_not_allowed"}]'::jsonb, 'a customer restricted to another branch: branch_not_allowed');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('customer_id', cc)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"branch_not_allowed"}]'::jsonb, '... and at save');
  -- the item stopped after the draft
  perform tests.as_postgres();
  update public.items set is_active = false where id = a;
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"inactive"}]'::jsonb, 'an item stopped after the draft: item_id/inactive');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"inactive"}]'::jsonb, '... and at save');
  perform tests.as_postgres();
  update public.items set is_active = true where id = a;
  -- R54 / O22 at post: a quantity the unit cannot hold (1.5 cartons; forced into the stored line, a save refuses it)
  perform tests.as_postgres();
  update public.units set allows_fractions = false where id = tests.tr_k(r, 'carton');
  v_u := (select id from public.item_units where company_id = c and item_id = tests.tr_k(r, 'bi') and factor = 12);
  v_d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'bi'), 2, 480, jsonb_build_object('item_unit_id', v_u))), jsonb_build_array(tests.sinv_p('cash', 960))));
  perform tests.as_postgres();
  update public.sales_invoice_lines set qty = 1.5, base_qty = 18 where invoice_id = v_d;
  e := tests.sinv_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'qty', 'a fractional quantity of a whole-only unit is refused at post');
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'line', '1', '... on its line');
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'fraction_not_allowed', '... with the R54 code');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'bi'), 1.5, 480, jsonb_build_object('item_unit_id', v_u)))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'fraction_not_allowed', '... and at save');
  -- a service item moves no stock
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_i := (public.item_upsert(c, tests.inv_item('SRV1', tests.tr_k(r, 'piece'), '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(v_i, 2, 50)));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_moves where source_id = (o ->> 'id')::uuid), 0, 'a service item moves no stock');
  return next is((o ->> 'cogs_entry_id'), null, '... and has no cost entry');
  return next is(tests.sinv_lines(tests.sinv_entry(c, (o ->> 'id')::uuid)), 'cash:D:100 sales:C:100', '... only the revenue entry');
end $$;

-- ------------------------------------------------------------------ 14 branch scope, tenant isolation, cost confidentiality
create or replace function tests.test_sinv_14_scope_tenants_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si14@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb');
  r2 jsonb := tests.sinv_new('si14b@x.test'); v_main uuid := (r ->> 'main')::uuid; v_id uuid; v_b uuid; o jsonb; e jsonb; v_posted uuid; n int;
begin
  perform tests.tr_stock(r, 'wb', 'a', 10, 10);
  -- a manager limited to branch B: his own branch works, the other is out of scope for every RPC
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  v_posted := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25))) ->> 'id')::uuid;
  e := tests.sinv_serr(r, 'bm_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'save into the main branch''s warehouse: BRANCH_OUT_OF_SCOPE');
  e := tests.sinv_serr(r, 'bm_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('id', v_id)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'saving over a draft of another branch');
  e := tests.sinv_perr(r, 'bm_u', v_id);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'post of another branch''s draft');
  e := tests.sinv_cerr(r, 'bm_u', v_posted);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'cancel of another branch''s invoice');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  select count(*)::int into n from public.sales_invoices where company_id = c;
  return next is(n, 0, 'and its invoices are not even readable by him (RLS)');
  v_b := tests.sinv_draft(r, 'bm_u', jsonb_build_object('warehouse_id', wb, 'lines', jsonb_build_array(tests.sinv_l(a, 2, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 50))));
  o := tests.sinv_post(r, 'bm_u', v_b);
  return next is(o ->> 'status', 'posted', 'his own branch posts');
  return next is(o ->> 'branch_id', (r ->> 'b'), '... on branch B');
  return next is(tests.sinv_party_balance(c, tests.tr_k(r, 'cash_cust')) is not null, true, 'sanity');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  select count(*)::int into n from public.sales_invoices where company_id = c;
  return next is(n, 1, 'he reads his branch''s invoice (and only it)');
  -- the cash box of the invoice is the branch's own: B has no cash box, so a default cash payment cannot be placed
  e := tests.sinv_perr(r, 'bm_u', tests.sinv_draft(r, 'bm_u', jsonb_build_object('warehouse_id', wb, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', r ->> 'box'))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_branch"}]'::jsonb, 'main''s box on a B invoice: cash_account_branch');

  -- tenant isolation: another company's owner reaches nothing of this one
  perform tests.as_user(tests.tr_k(r2, 'user'));
  e := tests.inv_err(format($q$select public.sales_invoice_post(%L, %L)$q$, c, v_id));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a member of another company is not a member here (post)');
  e := tests.inv_err(format($q$select public.sales_invoice_post(%L, %L)$q$, tests.tr_k(r2, 'company'), v_id));
  return next is(e ->> 'code', 'NOT_FOUND', 'this company''s invoice id under his own company id: NOT_FOUND (post)');
  e := tests.inv_err(format($q$select public.sales_invoice_cancel(%L, %L, 'x')$q$, tests.tr_k(r2, 'company'), v_posted));
  return next is(e ->> 'code', 'NOT_FOUND', '... (cancel)');
  select count(*)::int into n from public.sales_invoices;
  return next is(n, 0, 'and his RLS shows none of its invoices');
  select count(*)::int into n from public.document_payments;
  return next is(n, 0, '... nor its payments');

  -- cost confidentiality: a manager WITHOUT inventory.cost.view posts and cancels; no cost anywhere
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25)));
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 3, 25)), jsonb_build_array(tests.sinv_p('cash', 75))));
  o := tests.sinv_post(r, 'mgr_u', v_id);
  return next is(o::text !~* 'cost|cogs', true, 'the post result of a member without cost view has no cost and no cost entry');
  return next is((select count(*)::int from public.journal_entries where source_type = 'sales_invoice_cogs'), 0, 'the cost entries are hidden from him (restricted)');
  return next is((select count(*)::int from public.journal_entries where source_type = 'sales_invoice' and source_id = v_id), 1, '... the revenue entry is not');
  return next is((select count(*)::int from public.stock_move_costs), 0, 'stock_move_costs is invisible to him');
  o := tests.sinv_cancel(r, 'mgr_u', v_id, 'سبب');
  return next is(o::text !~* 'cost|cogs', true, 'the cancel result has none either');
  perform tests.stk_neg_off(c, 'false');
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 5000, 1)), jsonb_build_array(tests.sinv_p('cash', 5000))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'INSUFFICIENT_STOCK for him');
  return next is(e::text !~* 'cost|cogs', true, '... with quantities only');
  perform tests.as_postgres();
  update public.companies set settings = settings - 'allow_negative_stock' where id = c;
  o := tests.sinv_post(r, 'mgr_u', v_id);
  return next is(o -> 'warnings' -> 0 ->> 'code', 'NEGATIVE_STOCK', 'the negative-stock warning of the same sale');
  return next is(o::text !~* 'cost|cogs', true, '... carries no cost');
  -- a member WITH cost view (the owner) is told the cost entry
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25)));
  return next ok(o ->> 'cogs_entry_id' is not null, 'the owner (cost view) gets cogs_entry_id');
end $$;
