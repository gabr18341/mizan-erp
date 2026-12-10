-- T004 Task 3: the rules around a sales return (migration 20270112000003): states and tenants, idempotency, the receiving warehouse (S13), R54, dates and periods,
-- returns without an invoice and their approval, scope, permissions, cost confidentiality, immutability. Helpers: returns.test.sql (tests.sret_*), invoices.test.sql.

-- ------------------------------------------------------------------ 06 states, tenants, shape, idempotency, cancel
create or replace function tests.test_sret_06_states_tenants_idempotency()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr06@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); r2 jsonb := tests.sinv_new('sr06b@x.test');
  inv uuid; ln uuid; inv2 uuid; ln2 uuid; invx uuid; lnx uuid; v_d uuid; o jsonb; e jsonb; v_req uuid := gen_random_uuid(); v_n int;
begin
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 5, 25))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  inv2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25))) ->> 'id')::uuid; ln2 := tests.sret_lid(inv2);
  invx := (tests.sinv_sell(r2, jsonb_build_array(tests.sinv_l(tests.tr_k(r2, 'a'), 2, 25))) ->> 'id')::uuid; lnx := tests.sret_lid(invx);
  -- the request id
  e := tests.sret_err(r, 'user', jsonb_build_object('invoice_id', inv, 'lines', jsonb_build_array(tests.sret_l(ln, 1)), 'payments', jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"required"}]'::jsonb, 'request_id is required: a retry can never create a second return');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), '{"request_id":"nope"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"invalid"}]'::jsonb, '... and a uuid');
  -- keys
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, '{"unit_price":25}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 25)), '{"zzz":1,"discount":5}'::jsonb));
  return next is((select jsonb_agg(x order by x ->> 'field' collate "C") from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 '[{"field":"discount","code":"not_allowed"},{"field":"zzz","code":"unknown"}]'::jsonb, 'unknown keys and keys that belong to a return without an invoice are refused (the line key is judged after)');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, '{"unit_price":25}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"unknown"}]'::jsonb, 'a line takes original_line_id, qty, batch_id only');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, '[]'::jsonb, jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'no lines');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"required"}]'::jsonb, 'no refund rows');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 0)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"invalid"}]'::jsonb, 'qty 0');
  -- the original lines: another invoice's line, another company's line, a repeated line, an unknown id
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln2, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"original_line_id","code":"not_found"}]'::jsonb, 'a line of another invoice: not_found');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(lnx, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"original_line_id","code":"not_found"}]'::jsonb, 'a line of another company: not_found, no leak');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1), tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 50))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"original_line_id","code":"duplicate"}]'::jsonb, 'the same line twice: duplicate');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(jsonb_build_object('qty', 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"original_line_id","code":"required"}]'::jsonb, 'a line without the original line');
  -- the invoice: another company's, unknown, malformed
  e := tests.sret_err(r, 'user', tests.sret_pl(invx, jsonb_build_array(tests.sret_l(lnx, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e ->> 'code', 'NOT_FOUND', 'another company''s invoice: NOT_FOUND');
  e := tests.sret_err(r, 'user', tests.sret_pl(gen_random_uuid(), jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown invoice: NOT_FOUND');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), '{"invoice_id":"x"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_id","code":"invalid"}]'::jsonb, 'a malformed invoice id');
  -- a draft and a cancelled invoice cannot be returned
  v_d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  e := tests.sret_err(r, 'user', tests.sret_pl(v_d, jsonb_build_array(tests.sret_l(gen_random_uuid(), 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_id","code":"not_posted","status":"draft"}]'::jsonb, 'a draft invoice: invoice_id/not_posted {status: draft}');
  perform tests.sinv_cancel(r, 'user', inv2, 'خطأ');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv2, jsonb_build_array(tests.sret_l(ln2, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_id","code":"not_posted","status":"cancelled"}]'::jsonb, 'a cancelled invoice: not_posted {status: cancelled}');
  -- idempotency: the same request replays; another user is DUPLICATE; another payload is a conflict
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('request_id', v_req)));
  e := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('request_id', v_req)));
  return next is((e - 'replayed'), o, 'a replay returns the stored result exactly (plus replayed:true)');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('request_id', v_req)));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))), 'the same request with another payload: request_id/conflict');
  e := tests.sret_err(r, 'mgr_u', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('request_id', v_req)));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'the request of another user: DUPLICATE {field: request_id}');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_returns where company_id = c), 1, 'one return in all');
  -- cancel: an invoice with returns cannot be cancelled
  e := tests.sinv_cerr(r, 'user', inv);
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'has_returns')), 'an invoice with returns cannot be cancelled: IN_USE {reason: has_returns}');
  perform tests.as_postgres();
  return next is((select status from public.sales_invoices where id = inv), 'posted', '... it stays posted');
  -- the draft cancel and the cancel of an invoice without returns are untouched
  o := tests.sinv_cancel(r, 'user', v_d, null);
  return next is(o ->> 'status', 'cancelled', 'a draft still cancels without a reason');
  -- a return after the cancel is not possible (see above); the tables hold what the post wrote
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_return_lines where company_id = c), 1, 'one return line');
end $$;

-- ------------------------------------------------------------------ 07 the receiving warehouse, R54, dates
create or replace function tests.test_sret_07_warehouse_fraction_dates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); wb uuid := tests.tr_k(r, 'wb');
  v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_old date := tests.dd_od(); inv uuid; ln uuid; invp uuid; lnp uuid; invo uuid; lno uuid; o jsonb; e jsonb; v_bal numeric;
begin
  perform tests.dd_cover(c, v_old - 5);
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 6, 25))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = w;           -- the warehouse of the sale is stopped now
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w)), 'S13: a stopped warehouse takes nothing back: warehouse_id/inactive {warehouse_id}');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_returns where company_id = c), 0, '... nothing written');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('warehouse_id', w)));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w)), 'naming the stopped one is the same refusal');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('warehouse_id', wb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"branch_mismatch"}]'::jsonb, 'a warehouse of another branch: branch_mismatch');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('warehouse_id', gen_random_uuid())));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'an unknown warehouse');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('warehouse_id', w2)));
  perform tests.as_postgres();
  return next is(o ->> 'warehouse_id', w2::text, 'another ACTIVE warehouse of the same branch takes the goods');
  return next is((select coalesce(sum(qty), 0) from public.stock_balances where warehouse_id = w2 and item_id = a), 2::numeric, '... they arrive there');
  return next is((select coalesce(sum(qty), 0) from public.stock_balances where warehouse_id = w and item_id = a), 94::numeric, '... and the stopped one is untouched');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 20::numeric, '... at the original cost (2 x 10)');
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = w;
  -- R54: a half piece of a whole-only unit
  perform tests.as_postgres();
  update public.units set allows_fractions = false where id = (select base_unit_id from public.items where id = a);
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 0.5)), jsonb_build_array(tests.sinv_p('cash', 12.5))));
  return next ok(coalesce(e -> 'detail' -> 'errors' -> 0 ->> 'field' = 'qty' and e -> 'detail' -> 'errors' -> 0 ->> 'code' <> 'exceeds_returnable' and (e -> 'detail' -> 'errors' -> 0 ->> 'line') = '1', false),
                 'R54: 0.5 of a whole-only unit is refused on the line ' || e::text);
  -- dates: future, before the invoice
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_t + 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"return_date","code":"future"}]'::jsonb, 'a future return date');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_t - 1)));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'return_date', 'code', 'before_invoice', 'invoice_date', v_t)), 'before the invoice date: return_date/before_invoice {invoice_date}');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), '{"return_date":"2026-13-45"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"return_date","code":"invalid"}]'::jsonb, 'an invalid date');
  -- a back-dated invoice returned on its day: entries carry the return date, moves are stamped at the end of that day
  invp := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 100)), jsonb_build_object('invoice_date', v_p)) ->> 'id')::uuid; lnp := tests.sret_lid(invp);
  v_bal := tests.sinv_bal(tests.tr_k(r, 'company'), a);
  o := tests.sret_post(r, 'user', tests.sret_pl(invp, jsonb_build_array(tests.sret_l(lnp, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_p)));
  return next is(o ->> 'return_date', v_p::text, 'a return on the invoice day (in the past) is accepted');
  return next is(tests.dd_edates(c, 'sales_return', (o ->> 'id')::uuid), v_p::text, 'the revenue entry carries the return date');
  return next is(tests.dd_edates(c, 'sales_return_cogs', (o ->> 'id')::uuid), v_p::text, '... and the cost entry');
  return next is(tests.dd_mdates(c, 'sales_return', (o ->> 'id')::uuid), v_p::text, 'the move is dated the return date');
  perform tests.as_postgres();
  return next is((select (m.move_date at time zone 'Africa/Khartoum')::time from public.stock_moves m where m.source_id = (o ->> 'id')::uuid order by m.created_at, m.id limit 1), time '23:59:59.999999', '... stamped at the end of its day');
  return next ok(tests.dd_mreal(c, 'sales_return', (o ->> 'id')::uuid), 'created_at is the real time');
  -- a closed period
  invo := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('invoice_date', v_old)) ->> 'id')::uuid; lno := tests.sret_lid(invo);
  perform tests.dd_period(c, v_old, 'closed');
  e := tests.sret_err(r, 'user', tests.sret_pl(invo, jsonb_build_array(tests.sret_l(lno, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_old)));
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a closed period: PERIOD_CLOSED');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_returns where original_invoice_id = invo), 0, '... nothing written');
  perform tests.dd_period(c, v_old, 'open');
  o := tests.sret_post(r, 'user', tests.sret_pl(invo, jsonb_build_array(tests.sret_l(lno, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_old)));
  return next is(o ->> 'status', 'posted', 'the period reopened: posted');
end $$;

-- ------------------------------------------------------------------ 08 a return WITHOUT an invoice: approval, pricing, batches, customer
create or replace function tests.test_sret_08_no_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); cc uuid := tests.tr_k(r, 'cc'); t jsonb := tests.sinv_tracked(r);
  i uuid := (t ->> 'item')::uuid; b1 uuid := (t ->> 'b1')::uuid; v_req uuid := gen_random_uuid(); o jsonb; e jsonb; v_tok text; v_ctx jsonb; p jsonb; v_e uuid; v_v numeric;
begin
  perform tests.sinv_price(r, 'a', 25);
  p := jsonb_build_object('request_id', v_req, 'warehouse_id', w, 'lines', jsonb_build_array(tests.sinv_l(a, 2, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 50)));
  -- the owner holds sales.return.approve: he approves himself
  o := tests.sret_post(r, 'user', p);
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is(o ->> 'original_invoice_id', null, 'a return without an invoice');
  return next is(o ->> 'approved_by', (r ->> 'owner_m'), 'approved by the holder himself');
  perform tests.as_postgres();
  return next is((select (new_data ->> 'self_approved_return')::boolean from audit.log where company_id = c and action = 'sales_return_post' and record_id = (o ->> 'id')::uuid), true, '... audited as self-approved');
  return next is(tests.sinv_bal(c, a), 102::numeric, 'the goods are back: 100 + 2');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 20::numeric, 'at the current average cost 10');
  return next is(tests.sinv_lines(v_e), 'cash:C:50 sales_returns:D:50', 'Dr sales returns / Cr cash');
  return next is((select customer_id from public.sales_returns where id = (o ->> 'id')::uuid), (r ->> 'cash_cust')::uuid, 'the customer is the cash customer by default');
  -- a caller without the permission needs a token: a manager with sales.return.approve taken away
  perform tests.sinv_role(r, 'sales.return.approve', false);
  p := p || jsonb_build_object('request_id', gen_random_uuid());
  e := tests.sret_err(r, 'mgr_u', p);
  v_ctx := e -> 'detail' -> 'context';
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'without the permission and without a token: APPROVAL_REQUIRED');
  return next is(e -> 'detail' ->> 'reason', 'no_invoice', '... {reason: no_invoice}');
  return next is(v_ctx ->> 'type' || ':' || (v_ctx ->> 'id'), 'sales_return:' || (p ->> 'request_id'), '... with the context to request the token with (type, the request id)');
  return next ok(coalesce((v_ctx ->> 'reason') ~ '^return:50(\.00?)?:50(\.00?)?:[0-9a-f-]{36}:[0-9a-f-]{36}:[0-9]{4}-[0-9]{2}-[0-9]{2}:[0-9a-f]{32}$', false), '... bound to the figures: total, cash refund, customer, warehouse, date, the lines ' || coalesce(v_ctx ->> 'reason', 'null'));
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.return.approve', v_ctx);
  perform tests.as_postgres();
  e := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('lines', jsonb_build_array(tests.sinv_l(a, 3, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 75))), jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token for other figures is refused');
  perform tests.as_postgres();
  return next is((select bool_and(used_at is null) from private.approval_tokens where context = v_ctx), true, '... and stays unused (every token of that context)');
  o := tests.sret_post(r, 'mgr_u', p, jsonb_build_object('token', v_tok));
  return next is(o ->> 'approved_by', (r ->> 'owner_m'), 'the token of the approver lets the manager post: approved_by is the approver');
  perform tests.as_postgres();
  return next is((select (new_data ->> 'self_approved_return')::boolean from audit.log where company_id = c and action = 'sales_return_post' and record_id = (o ->> 'id')::uuid), false, '... not self-approved');
  e := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('request_id', gen_random_uuid()), jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token is spent once (and bound to its request id)');
  o := tests.sret_post(r, 'mgr_u', p, jsonb_build_object('token', 'unused'));
  return next is(o ->> 'replayed', 'true', 'the replay of the posted request needs no token and consumes none');
  e := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('request_id', gen_random_uuid()), '{"x":1}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"approval","code":"invalid"}]'::jsonb, 'a malformed approval');
  -- M-5: the context is bound to the warehouse (and the date, the lines): the token of the figures into w does not post into w2; S24: the discount approval does not approve a return
  e := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', tests.tr_k(r, 'w2')));
  v_ctx := e -> 'detail' -> 'context';
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.return.approve', v_ctx);
  perform tests.as_postgres();
  e := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('request_id', (v_ctx ->> 'id')::uuid, 'warehouse_id', w), jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'the token was issued for the figures into another warehouse: refused (the context binds the warehouse)');
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', v_ctx);
  perform tests.as_postgres();
  e := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('request_id', (v_ctx ->> 'id')::uuid, 'warehouse_id', tests.tr_k(r, 'w2')), jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'S24: a sales.discount.approve token no longer approves a return');
  perform tests.sinv_role(r, 'sales.return.approve', true);
  -- the price rules of an invoice line: S18 (list price) needs pos.price.override
  perform tests.sinv_role(r, 'pos.price.override', false);
  e := tests.sret_err(r, 'mgr_u', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 20)), 'payments', jsonb_build_array(tests.sinv_p('cash', 20))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"not_list_price","list_price":25}]'::jsonb, 'a price other than the list price needs pos.price.override');
  perform tests.sinv_role(r, 'pos.price.override', true);
  -- tracked items need a named batch; named, it receives
  e := tests.sret_err(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'lines', jsonb_build_array(tests.sinv_l(i, 1, 30)), 'payments', jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"required"}]'::jsonb, 'a tracked item needs a named batch');
  perform tests.as_postgres();
  v_v := (select coalesce(sum(qty), 0) from public.stock_balances where item_id = i and batch_id = b1);
  o := tests.sret_post(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'lines', jsonb_build_array(tests.sinv_l(i, 1, 30, jsonb_build_object('batch_id', b1))),
                       'payments', jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(tests.sinv_bal(c, i, b1), v_v + 1, 'the named batch receives');
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b1, 'base_qty', 1)), '... and the result names it');
  -- a credit return for a credit customer; the stopped customer; no warehouse
  o := tests.sret_post(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'customer_id', cc, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)),
                       'payments', jsonb_build_array(tests.sinv_p('credit', 25))));
  return next is(tests.sinv_party_balance(c, cc), -25::numeric, 'a return without an invoice on credit: the customer is owed 25');
  perform tests.as_postgres();
  update public.customers set is_active = false where id = cc;
  e := tests.sret_err(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'customer_id', cc, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('credit', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"inactive"}]'::jsonb, 'a stopped customer');
  e := tests.sret_err(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"required"}]'::jsonb, 'no warehouse and no branch');
  e := tests.sret_err(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 24))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":25.00,"paid":24}]'::jsonb, 'the refund must equal the total');
end $$;

-- ------------------------------------------------------------------ 09 scope, permissions, cost confidentiality, immutability, RLS
create or replace function tests.test_sret_09_scope_permissions_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); inv uuid; ln uuid; o jsonb; e jsonb; v_n int; v_ret uuid; v_box uuid := tests.tr_k(r, 'box');
  v_bank uuid := tests.tr_k(r, 'bank'); v_usd uuid := tests.tr_k(r, 'usdbox');
begin
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 10, 25))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  e := tests.sret_err(r, 'bm_u', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of another branch only: BRANCH_OUT_OF_SCOPE (the invoice''s branch)');
  e := tests.sret_err(r, 'cash_u', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'sales.return.post')), 'the cashier has no sales.return.post');
  e := tests.sret_err(r, 'km_u', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'nor the storekeeper');
  -- the boxes: another branch's, a bank box for cash, the dollar box for SDG, an unknown one, a stopped one
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', v_bank)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_kind"}]'::jsonb, 'a bank box for a cash refund');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', v_usd)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_currency"}]'::jsonb, 'a dollar box for SDG');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', gen_random_uuid())))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_not_found"}]'::jsonb, 'an unknown box (or another company''s)');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash_usd', 25))));
  return next ok(coalesce(e -> 'detail' -> 'errors' @> '[{"field":"payments","line":1,"code":"method_not_allowed"}]'::jsonb, false), 'a dollar tender is not a refund method ' || e::text);
  -- a manager WITHOUT inventory.cost.view posts: no cost in the result, the cost entry is invisible to him
  perform tests.sinv_role(r, 'inventory.cost.view', false);
  o := tests.sret_post(r, 'mgr_u', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 3)), jsonb_build_array(tests.sinv_p('cash', 75))));
  v_ret := (o ->> 'id')::uuid;
  return next is(o::text !~* 'cost|cogs', true, 'a member without cost view: no cost and no cost entry in the result');
  return next is(o ->> 'status', 'posted', '... the return still posts');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.journal_entries where source_type = 'sales_return_cogs' and source_id = v_ret), 0, 'the cost entry is hidden from him (R20)');
  return next is((select count(*)::int from public.journal_entries where source_type = 'sales_return' and source_id = v_ret), 1, '... the revenue entry is visible');
  perform tests.sinv_role(r, 'inventory.cost.view', true);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.journal_entries where source_type = 'sales_return_cogs' and source_id = v_ret), 1, 'with cost view he sees it');
  -- the tables: read for the sales roles, no write grants, immutable rows
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.sales_returns), 1, 'a manager reads the return');
  return next is((select count(*)::int from public.sales_return_lines), 1, '... and its lines');
  return next is((select count(*)::int from public.document_payments where document_type = 'sales_return'), 1, '... and the refund row');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.sales_returns), 0, 'a storekeeper reads none');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select count(*)::int from public.sales_returns), 0, 'the other branch''s manager reads none (branch scope)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok($q$insert into public.sales_returns (id) values (gen_random_uuid())$q$, '42501', null, 'no direct insert');
  return next throws_ok($q$update public.sales_returns set notes = 'x'$q$, '42501', null, 'no direct update');
  perform tests.as_postgres();
  return next throws_ok(format($q$update public.sales_returns set notes = 'x' where id = %L$q$, v_ret), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted return never changes');
  return next throws_ok(format($q$delete from public.sales_return_lines where return_id = %L$q$, v_ret), 'P0001', 'DOCUMENT_NOT_DRAFT', '... nor its lines');
  return next throws_ok(format($q$update public.document_payments set amount = 1 where document_id = %L$q$, v_ret), 'P0001', 'DOCUMENT_NOT_DRAFT', '... nor its refund rows');
end $$;
