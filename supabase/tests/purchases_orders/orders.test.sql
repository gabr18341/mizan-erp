-- T005 Task 3b (migration 20270120000003): purchase orders (purchase_order_save / purchase_order_close), shortages to purchase orders
-- (purchase_order_from_shortages) and the purchase order share link.
--   po_01 isolation: companies (RLS, RPC) and branches; who reads orders (cost view, q8)
--   po_02 save: number, currency, units, R54, inactive supplier (supplier_id/inactive), validation, request_id replay
--   po_03 an order moves no stock and writes no entry (save, sent, close, shortages)
--   po_04 close: a draft is cancelled, a sent order is closed with a reason, a closed order is final
--   po_05 shortages: 3 short items of 2 suppliers => 2 drafts, an item with no supplier => unassigned; qty = min x 2 - balance rounded up (R54);
--         a second tap orders nothing again (on_order)
--   po_06 sharing: the public page carries no cost; share_doc_visible refuses a member without purchases.order.create; the POS registration
--         refuses a purchase order
-- Helpers: sales/invoices.test.sql (tests.sinv_new: owner `user`, branches MAIN `main` and B `b`, warehouses `w` / `w2` (MAIN), `wb` (B),
-- items `a` (100 in W), `bi` (50 in W, a carton of 12), `ci`, `t` (batches), unit `piece`, `carton`; `bm_u` manager of B), inventory/transfers.test.sql
-- (tests.tr_k, `mgr_u` an all-branch manager, `cash_u` a cashier, `km_u` a storekeeper of MAIN), inventory/catalog.test.sql (tests.inv_err),
-- accounting/accounts.test.sql (tests.acc_new_company), sales/share_links.test.sql (tests.shr_*).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- sinv_new + two suppliers (SDG `s1`, USD `s2`)
create or replace function tests.po_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.sinv_new(p_email); c uuid := tests.tr_k(r, 'company'); v_s1 uuid; v_s2 uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s1 := (public.supplier_upsert(c, '{"name":"مورد الخرطوم","currency":"SDG"}'::jsonb) ->> 'id')::uuid;
  v_s2 := (public.supplier_upsert(c, '{"name":"مورد دبي","currency":"USD"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  return r || jsonb_build_object('s1', v_s1, 's2', v_s2);
end $$;

-- a line {item_id, qty} + extra keys
create or replace function tests.po_l(p_item uuid, p_qty numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$ select jsonb_build_object('item_id', p_item, 'qty', p_qty) || coalesce(p_extra, '{}'::jsonb) $$;

-- purchase_order_save as a user
create or replace function tests.po_save(r jsonb, p_user text, p_order jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.purchase_order_save(tests.tr_k(r, 'company'), p_order);
end $$;

-- a new order: warehouse key, supplier key, lines
create or replace function tests.po_new_order(r jsonb, p_user text, p_wh text, p_sup text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.po_save(r, p_user, jsonb_build_object('warehouse_id', r ->> p_wh, 'supplier_id', r ->> p_sup, 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb));
end $$;

-- the refusal {code, detail} of an RPC called as a user (null when it succeeds)
create or replace function tests.po_err(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(p_sql);
end $$;

-- purchase_order_save refusal as a user
create or replace function tests.po_serr(r jsonb, p_user text, p_order jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.po_err(r, p_user, format($q$select public.purchase_order_save(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_order));
end $$;

-- rows a user reads from a table of the company (under RLS)
create or replace function tests.po_count(r jsonb, p_user text, p_table text)
returns int language plpgsql as $$
declare n int;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  execute format('select count(*)::int from public.%I where company_id = %L', p_table, tests.tr_k(r, 'company')) into n;
  perform tests.as_postgres();
  return n;
end $$;

-- stock and ledger fingerprint of a company: moves, balances (sum), entries, lines
create or replace function tests.po_fp(c uuid)
returns text language sql as $$
  select (select count(*) from public.stock_moves where company_id = c) || '/' ||
         (select coalesce(sum(qty), 0)::numeric(20, 6) from public.stock_balances where company_id = c) || '/' ||
         (select count(*) from public.journal_entries where company_id = c) || '/' ||
         (select count(*) from public.journal_lines where company_id = c) $$;

-- ------------------------------------------------------------------ po_01 isolation
create or replace function tests.test_po_01_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('po01@x.test'); c uuid := tests.tr_k(r, 'company');
  o jsonb := tests.acc_new_company('po01o@x.test'); oc uuid := (o ->> 'company')::uuid; ou uuid := (o ->> 'user')::uuid;
  p jsonb; pb jsonb; e jsonb;
begin
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 10, '{"unit_cost": 1234.5}')));
  pb := tests.po_new_order(r, 'user', 'wb', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)));
  -- companies
  perform tests.as_user(ou);
  return next is((select count(*)::int from public.purchase_orders where id = (p ->> 'id')::uuid), 0, 'the owner of another company reads no order of ours');
  return next is((select count(*)::int from public.purchase_order_lines where order_id = (p ->> 'id')::uuid), 0, '... nor its lines');
  return next is(tests.inv_err(format($q$select public.purchase_order_save(%L, %L)$q$, oc, jsonb_build_object('id', p ->> 'id', 'notes', 'x'))) ->> 'code',
                 'NOT_FOUND', 'he cannot change our order through his company');
  return next is(tests.inv_err(format($q$select public.purchase_order_close(%L, %L, 'x')$q$, oc, p ->> 'id')) ->> 'code',
                 'NOT_FOUND', '... nor close it');
  return next is(tests.inv_err(format($q$select public.purchase_order_from_shortages(%L, %L)$q$, c, r ->> 'w')) ->> 'code',
                 'NOT_A_MEMBER', '... nor order into our company');
  -- branches: the manager of B reads the order of B only, and cannot write into MAIN
  return next is(tests.po_count(r, 'user', 'purchase_orders') || '/' || tests.po_count(r, 'user', 'purchase_order_lines'), '2/2', 'the owner reads both orders');
  return next is(tests.po_count(r, 'bm_u', 'purchase_orders') || '/' || tests.po_count(r, 'bm_u', 'purchase_order_lines'), '1/1',
                 'the manager of B reads the order of B and its line');
  e := tests.po_serr(r, 'bm_u', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... he cannot order into a warehouse of MAIN');
  e := tests.po_serr(r, 'bm_u', jsonb_build_object('id', p ->> 'id', 'notes', 'x'));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor change the order of MAIN');
  e := tests.po_err(r, 'bm_u', format($q$select public.purchase_order_close(%L, %L, 'x')$q$, c, p ->> 'id'));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor close it');
  e := tests.po_serr(r, 'bm_u', jsonb_build_object('id', pb ->> 'id', 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1',
                                                    'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor move the order of B into MAIN');
  -- who reads orders at all (q8: a purchase document is cost)
  return next is(tests.po_count(r, 'cash_u', 'purchase_orders'), 0, 'a cashier reads none');
  return next is(tests.po_count(r, 'km_u', 'purchase_orders'), 0, 'a storekeeper reads none');
  return next is(tests.po_count(r, 'mgr_u', 'purchase_orders'), 2, 'an all-branch manager reads both');
  e := tests.po_serr(r, 'cash_u', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.order.create', 'a cashier orders nothing');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  return next is(tests.po_count(r, 'mgr_u', 'purchase_orders') || '/' || tests.po_count(r, 'mgr_u', 'purchase_order_lines'), '0/0',
                 'a manager whose cost view was withdrawn reads no order and no line');
  e := tests.po_serr(r, 'mgr_u', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view', '... and saves none');
  e := tests.po_err(r, 'mgr_u', format($q$select public.purchase_order_from_shortages(%L, %L)$q$, c, r ->> 'w'));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view', '... nor turns shortages into orders');
  e := tests.po_err(r, 'mgr_u', format($q$select public.purchase_order_close(%L, %L, 'x')$q$, c, p ->> 'id'));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view', '... nor closes one');
  perform tests.as_anon();
  return next throws_ok($q$select * from public.purchase_orders$q$, '42501', null, 'anon cannot read orders');
end $$;

-- ------------------------------------------------------------------ po_02 save
create or replace function tests.test_po_02_save()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('po02@x.test'); c uuid := tests.tr_k(r, 'company'); p jsonb; p2 jsonb; e jsonb; req uuid := gen_random_uuid(); pl jsonb;
begin
  p := tests.po_new_order(r, 'user', 'w', 's2', jsonb_build_array(
         tests.po_l(tests.tr_k(r, 'a'), 10, '{"unit_cost": 2.5}'),
         tests.po_l(tests.tr_k(r, 'bi'), 2, jsonb_build_object('unit_id', r ->> 'carton', 'note', 'كرتونة كاملة'))),
         '{"notes":"عاجل"}');
  return next ok(p ->> 'number' ~ '^PO-[A-Z0-9]+-000001$', 'numbered PO-<branch>-000001 at creation: ' || (p ->> 'number'));
  return next is(p ->> 'status' || ':' || (p ->> 'source') || ':' || (p ->> 'currency') || ':' || (p ->> 'created'), 'draft:manual:USD:true',
                 'a manual draft in the supplier''s currency');
  return next is(p ->> 'branch_id', r ->> 'main', 'its branch is the warehouse''s');
  return next is(p ->> 'order_date', (now() at time zone 'Africa/Khartoum')::date::text, 'dated today in the company zone');
  return next is(p -> 'lines' -> 0 ->> 'unit_id', r ->> 'piece', 'a line without a unit is in the item''s base unit');
  return next is(trim_scale((p -> 'lines' -> 1 ->> 'base_qty')::numeric) || ':' || trim_scale((p -> 'lines' -> 1 ->> 'factor')::numeric), '24:12',
                 '2 cartons of 12 = 24 pieces');
  return next is(trim_scale((p -> 'lines' -> 0 ->> 'unit_cost')::numeric) || ':' || coalesce(p -> 'lines' -> 1 ->> 'unit_cost', 'null'), '2.5:null',
                 'the expected cost is optional');
  return next is(trim_scale((p -> 'lines' -> 0 ->> 'received_qty')::numeric), 0::numeric, 'nothing received');
  -- header-only update: sent, then back to draft is allowed; other keys need the lines
  p2 := tests.po_save(r, 'user', jsonb_build_object('id', p ->> 'id', 'status', 'sent', 'expected_date', ((p ->> 'order_date')::date + 7)));
  return next is(p2 ->> 'status' || ':' || jsonb_array_length(p2 -> 'lines'), 'sent:2', 'marked sent, lines kept');
  e := tests.po_serr(r, 'user', jsonb_build_object('id', p ->> 'id', 'supplier_id', r ->> 's1'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"supplier_id","code":"needs_lines"}]'::jsonb, 'the supplier changes only with the lines');
  e := tests.po_serr(r, 'user', jsonb_build_object('id', p ->> 'id', 'expected_date', ((p ->> 'order_date')::date - 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"expected_date","code":"before_order_date"}]'::jsonb, 'expected before ordered: refused');
  e := tests.po_serr(r, 'user', jsonb_build_object('id', p ->> 'id', 'status', 'received'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"status","code":"invalid"}]'::jsonb, 'received is not set by a save');
  -- full update: another supplier, one line; the currency follows the supplier
  p2 := tests.po_save(r, 'user', jsonb_build_object('id', p ->> 'id', 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1',
                                                     'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'ci'), 4))));
  return next is(p2 ->> 'currency' || ':' || jsonb_array_length(p2 -> 'lines') || ':' || (p2 ->> 'status') || ':' || (p2 ->> 'number'),
                 'SDG:1:sent:' || (p ->> 'number'), 'the lines are replaced, the currency follows the supplier, the number stays');
  -- validation
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'transit', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"transit"}]'::jsonb, 'the transit warehouse receives no order');
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"supplier_id","code":"required"}]'::jsonb, 'a supplier is required');
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', gen_random_uuid(), 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"supplier_id","code":"not_found"}]'::jsonb, 'an unknown supplier');
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(
         tests.po_l(gen_random_uuid(), 1), tests.po_l(tests.tr_k(r, 'a'), 0), tests.po_l(tests.tr_k(r, 'a'), 1, '{"unit_cost": -1}'),
         tests.po_l(tests.tr_k(r, 'a'), 1, jsonb_build_object('unit_id', r ->> 'carton')), tests.po_l(tests.tr_k(r, 'a'), 1, '{"price": 1}'))));
  return next is(e -> 'detail' -> 'errors',
                 '[{"line":1,"field":"item_id","code":"not_found"},{"line":2,"field":"qty","code":"invalid"},{"line":3,"field":"unit_cost","code":"invalid"},{"line":4,"field":"unit_id","code":"not_found"},{"line":5,"field":"price","code":"unknown"}]'::jsonb,
                 'line errors name the line (1-based)');
  -- R54 (O22): once a piece takes no fraction, 1.5 pieces is refused
  perform tests.as_postgres();
  update public.units set allows_fractions = false where company_id = c and id in (tests.tr_k(r, 'piece'), tests.tr_k(r, 'carton'));
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1.5))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"fraction_not_allowed"}]'::jsonb, 'R54: 1.5 pieces refused');
  -- the inactive supplier (Task 3 decision C: no new order)
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_deactivate(c, tests.tr_k(r, 's2'));
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's2', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"supplier_id","code":"inactive"}]'::jsonb, 'an inactive supplier takes no order: supplier_id/inactive');
  -- request_id: replay, another user, another payload
  pl := jsonb_build_object('request_id', req, 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 5)));
  p := tests.po_save(r, 'user', pl);
  p2 := tests.po_save(r, 'user', pl);
  return next is((p2 ->> 'id') || ':' || (p2 ->> 'replayed') || ':' || (p2 ->> 'created'), (p ->> 'id') || ':true:false', 'the same request again: the stored order, replayed');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.purchase_orders where company_id = c and client_request_id = req), 1, '... one order');
  e := tests.po_serr(r, 'mgr_u', pl);
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'field'), 'DUPLICATE:request_id', 'another user with the same request id: DUPLICATE');
  e := tests.po_serr(r, 'user', pl || jsonb_build_object('notes', 'x'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'another payload: request_id/conflict');
  -- audit
  perform tests.as_postgres();
  return next ok((select count(*) from audit.log where company_id = c and action = 'purchase_order_save') >= 4, 'every save is audited');
end $$;

-- ------------------------------------------------------------------ po_03 no stock, no entry
create or replace function tests.test_po_03_no_stock_no_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('po03@x.test'); c uuid := tests.tr_k(r, 'company'); fp text; p jsonb; s jsonb;
begin
  fp := tests.po_fp(c);
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 10, '{"unit_cost": 100}')));
  perform tests.po_save(r, 'user', jsonb_build_object('id', p ->> 'id', 'status', 'sent'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, (p ->> 'id')::uuid, 'المورد اعتذر');
  perform tests.as_postgres();
  update public.items set min_stock = 500 where company_id = c and id = tests.tr_k(r, 'a');
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next is(jsonb_array_length(s -> 'orders'), 1, 'a shortage draft was made');
  perform tests.as_postgres();
  return next is(tests.po_fp(c), fp, 'saving, sending, closing and drafting from shortages moved no stock and wrote no entry');
end $$;

-- ------------------------------------------------------------------ po_04 close
create or replace function tests.test_po_04_close()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('po04@x.test'); c uuid := tests.tr_k(r, 'company'); p jsonb; q jsonb; x jsonb; e jsonb;
begin
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 10)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  x := public.purchase_order_close(c, (p ->> 'id')::uuid, null);
  return next is(x ->> 'status', 'cancelled', 'a draft is cancelled (no reason needed)');
  e := tests.po_err(r, 'user', format($q$select public.purchase_order_close(%L, %L, 'x')$q$, c, p ->> 'id'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'status'), 'DOCUMENT_NOT_DRAFT:cancelled', 'a cancelled order is final');
  e := tests.po_serr(r, 'user', jsonb_build_object('id', p ->> 'id', 'notes', 'x'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'status'), 'DOCUMENT_NOT_DRAFT:cancelled', '... and is not saved again');
  q := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 10)), '{"status":"sent"}');
  e := tests.po_err(r, 'user', format($q$select public.purchase_order_close(%L, %L, '  ')$q$, c, q ->> 'id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"required"}]'::jsonb, 'closing a sent order needs a reason');
  e := tests.po_err(r, 'user', format($q$select public.purchase_order_close(%L, %L, %L)$q$, c, q ->> 'id', repeat('x', 401)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"too_long","max":400}]'::jsonb, '... of at most 400 characters');
  -- a partly received order (the invoice of Task 4 sets it): its lines are frozen, the rest can be closed
  perform tests.as_postgres();
  update public.purchase_orders set status = 'partly_received' where id = (q ->> 'id')::uuid;
  update public.purchase_order_lines set received_qty = 4 where order_id = (q ->> 'id')::uuid;
  e := tests.po_serr(r, 'user', jsonb_build_object('id', q ->> 'id', 'notes', 'x'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'status'), 'DOCUMENT_NOT_DRAFT:partly_received', 'a partly received order is not edited');
  perform tests.as_user(tests.tr_k(r, 'user'));
  x := public.purchase_order_close(c, (q ->> 'id')::uuid, 'الباقي لن يصل');
  return next is(x ->> 'status' || ':' || (x ->> 'close_reason'), 'closed:الباقي لن يصل', 'the remainder of a partly received order is closed with its reason');
  perform tests.as_postgres();
  return next is((select trim_scale(received_qty) from public.purchase_order_lines where order_id = (q ->> 'id')::uuid), 4::numeric, '... what was received stays');
  return next is((select (new_data ->> 'to') || ':' || (new_data ->> 'reason') from audit.log where company_id = c and action = 'purchase_order_close'
                   and record_id = (q ->> 'id')::uuid), 'closed:الباقي لن يصل', 'the close is audited');
  e := tests.po_err(r, 'user', format($q$select public.purchase_order_close(%L, %L, 'x')$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown order: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ po_05 shortages
create or replace function tests.test_po_05_shortages()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('po05@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; s2 jsonb; o1 jsonb; o2 jsonb; dz uuid;
  v_s3 uuid; fp text;
begin
  -- history in W2 (another warehouse: the last supplier is company-wide): A and B1 from S1, later B1 and C1 from S2, D1 from S3 (deactivated),
  -- and a cancelled order of C1 from S1 (a cancelled order names no supplier)
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s3 := (public.supplier_upsert(c, '{"name":"مورد متوقف"}'::jsonb) ->> 'id')::uuid;
  dz := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'D1');
  o1 := tests.po_new_order(r, 'user', 'w2', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 1), tests.po_l(tests.tr_k(r, 'bi'), 1)),
                           jsonb_build_object('order_date', (now() at time zone 'Africa/Khartoum')::date - 10));
  o2 := tests.po_new_order(r, 'user', 'w2', 's2', jsonb_build_array(tests.po_l(tests.tr_k(r, 'bi'), 1), tests.po_l(tests.tr_k(r, 'ci'), 1)),
                           jsonb_build_object('order_date', (now() at time zone 'Africa/Khartoum')::date - 5));
  perform tests.po_save(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w2', 'supplier_id', v_s3, 'lines', jsonb_build_array(tests.po_l(dz, 1)),
                                                       'order_date', (now() at time zone 'Africa/Khartoum')::date - 3));
  perform public.supplier_deactivate(c, v_s3);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, (tests.po_new_order(r, 'user', 'w2', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'ci'), 1)),
                                         jsonb_build_object('order_date', (now() at time zone 'Africa/Khartoum')::date - 1)) ->> 'id')::uuid, null);
  -- minimums in W: A 150 (balance 100 => 2 x 150 - 100 = 200), B1 60 (balance 50 => 70), C1 2.3 (balance 0 => 4.6, rounded UP to 5: a piece
  -- takes no fraction), T1 3 (no supplier ever => unassigned), D1 1 (last supplier inactive => unassigned); B1 has a warehouse minimum of 55
  -- in W that wins over its item minimum (2 x 55 - 50 = 60); A1 in W2 has none of these
  perform tests.as_postgres();
  update public.units set allows_fractions = false where company_id = c and id = tests.tr_k(r, 'piece');
  update public.items set min_stock = 150 where company_id = c and id = tests.tr_k(r, 'a');
  update public.items set min_stock = 60 where company_id = c and id = tests.tr_k(r, 'bi');
  update public.items set min_stock = 2.3 where company_id = c and id = tests.tr_k(r, 'ci');
  update public.items set min_stock = 3 where company_id = c and id = tests.tr_k(r, 't');
  update public.items set min_stock = 1 where company_id = c and id = dz;
  insert into public.item_warehouse_settings (company_id, item_id, warehouse_id, min_stock) values (c, tests.tr_k(r, 'bi'), tests.tr_k(r, 'w'), 55);
  fp := tests.po_fp(c);
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next is(jsonb_array_length(s -> 'orders'), 2, '3 short items of 2 suppliers: 2 draft orders');
  return next is(s -> 'unassigned', jsonb_build_array(dz, tests.tr_k(r, 't')), 'D1 (last supplier inactive) and T1 (no supplier) are unassigned, in code order');
  return next is(s -> 'on_order', '[]'::jsonb, 'nothing was on order in W');
  perform tests.as_postgres();
  return next is(
    (select string_agg(i.code || '@' || sp.name || '=' || trim_scale(l.qty) || ':' || trim_scale(l.base_qty) || ':' || coalesce(l.unit_cost::text, '-'),
                       ', ' order by i.code collate "C")
       from public.purchase_order_lines l
       join public.purchase_orders o on o.id = l.order_id
       join public.items i on i.id = l.item_id
       join public.suppliers sp on sp.id = o.supplier_id
      where o.company_id = c and o.source = 'shortages'),
    'A1@مورد الخرطوم=200:200:-, B1@مورد دبي=60:60:-, C1@مورد دبي=5:5:-',
    'A1 to its last supplier S1 (200), B1 and C1 to S2 (B1''s later order): the warehouse minimum wins (60), 4.6 is rounded up to 5; no cost');
  return next is((select string_agg(o.status || ':' || o.currency || ':' || (o.warehouse_id = tests.tr_k(r, 'w'))::text || ':' || (o.order_date = (now() at time zone 'Africa/Khartoum')::date)::text, ',' order by o.currency)
                    from public.purchase_orders o where o.company_id = c and o.source = 'shortages'),
                 'draft:SDG:true:true,draft:USD:true:true', 'drafts of W, dated today, in each supplier''s currency');
  return next is((select string_agg(x ->> 'lines', ',' order by x ->> 'lines') from jsonb_array_elements(s -> 'orders') x), '1,2', 'the result counts the lines');
  return next is(tests.po_fp(c), fp, 'no stock moved, no entry');
  -- the second tap: everything short is now on an open order of W
  perform tests.as_user(tests.tr_k(r, 'user'));
  s2 := public.purchase_order_from_shortages(c, tests.tr_k(r, 'w'));
  return next is(s2 -> 'orders', '[]'::jsonb, 'a second tap makes no order');
  return next is(s2 -> 'on_order', jsonb_build_array(tests.tr_k(r, 'a'), tests.tr_k(r, 'bi'), tests.tr_k(r, 'ci')), '... it names the items already on order');
  return next is(jsonb_array_length(s2 -> 'unassigned'), 2, '... the unassigned stay unassigned');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.purchase_orders where company_id = c and source = 'shortages'), 2, 'still two drafts');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'purchase_order_from_shortages'), 2, 'each call is audited');
  -- validation and scope
  return next is(tests.po_err(r, 'user', format($q$select public.purchase_order_from_shortages(%L, %L)$q$, c, r ->> 'transit')) -> 'detail' -> 'errors',
                 '[{"field":"warehouse_id","code":"transit"}]'::jsonb, 'the transit warehouse: refused');
  return next is(tests.po_err(r, 'user', format($q$select public.purchase_order_from_shortages(%L, %L)$q$, c, gen_random_uuid())) -> 'detail' -> 'errors',
                 '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'an unknown warehouse: refused');
  return next is(tests.po_err(r, 'bm_u', format($q$select public.purchase_order_from_shortages(%L, %L)$q$, c, r ->> 'w')) ->> 'code',
                 'BRANCH_OUT_OF_SCOPE', 'the manager of B cannot order for W of MAIN');
  return next is(tests.po_err(r, 'km_u', format($q$select public.purchase_order_from_shortages(%L, %L)$q$, c, r ->> 'w')) -> 'detail' ->> 'permission',
                 'purchases.order.create', 'a storekeeper cannot');
end $$;

-- ------------------------------------------------------------------ po_06 sharing
create or replace function tests.test_po_06_share()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('po06@x.test'); c uuid := tests.tr_k(r, 'company'); p jsonb; t text; v jsonb; e jsonb; m uuid;
begin
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(
         tests.po_l(tests.tr_k(r, 'a'), 10, '{"unit_cost": 98765.4321}'),
         tests.po_l(tests.tr_k(r, 'bi'), 2, jsonb_build_object('unit_id', r ->> 'carton', 'unit_cost', 55555))),
         jsonb_build_object('notes', 'التسليم صباحاً', 'expected_date', (now() at time zone 'Africa/Khartoum')::date + 3));
  t := tests.shr_create(r, 'user', 'purchase_order', (p ->> 'id')::uuid);
  return next ok(t ~ '^[A-Za-z0-9_-]{43}$', 'a draft order gets a token');
  return next is(tests.shr_create(r, 'user', 'purchase_order', (p ->> 'id')::uuid), t, 'one live token');
  v := tests.shr_view(t);
  perform tests.as_postgres();
  return next is(v ->> 'type', 'purchase_order', 'anon reads the order of the token');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v) x),
                 array['branch', 'company', 'document', 'lines', 'supplier', 'type'], 'top-level keys: a supplier, no customer, no payments');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'document') x),
                 array['date', 'expected_date', 'notes', 'number', 'status'], 'the document keys: no total');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'lines' -> 0) x),
                 array['item_name_ar', 'item_name_en', 'line_no', 'qty', 'unit_name_ar', 'unit_name_en'], 'the line keys: item, unit, quantity');
  return next is(v -> 'document' ->> 'number', p ->> 'number', '... its number');
  return next is(v -> 'supplier' ->> 'name', 'مورد الخرطوم', '... the supplier''s name');
  return next is(v -> 'lines' -> 1 ->> 'unit_name_ar', 'كرتونة', '... the line''s own unit');
  return next is(trim_scale((v -> 'lines' -> 1 ->> 'qty')::numeric), 2::numeric, '... and quantity');
  return next ok(v::text !~ '98765|55555', 'no cost figure anywhere in the answer');
  return next ok(v::text !~* '(cost|price|total|amount|received|currency|member|created_by|request)', 'no cost, price, total, received, member or request key');
  return next ok(v::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', 'no uuid in the answer');
  -- who may share: purchases.order.create AND cost view, in the branch
  return next is(tests.shr_cerr(r, 'cash_u', 'purchase_order', (p ->> 'id')::uuid) ->> 'code', 'NOT_FOUND', 'a cashier cannot share it');
  return next is(tests.shr_cerr(r, 'km_u', 'purchase_order', (p ->> 'id')::uuid) ->> 'code', 'NOT_FOUND', 'a storekeeper cannot');
  return next is(tests.shr_cerr(r, 'bm_u', 'purchase_order', (p ->> 'id')::uuid) ->> 'code', 'NOT_FOUND', 'the manager of B cannot (branch)');
  perform tests.set_claims(tests.tr_k(r, 'cash_u'));
  return next is(private.share_doc_visible(c, 'purchase_order', (p ->> 'id')::uuid), null, 'share_doc_visible: a member without purchases.order.create => no');
  perform tests.set_claims(tests.tr_k(r, 'mgr_u'));
  return next is(private.share_doc_visible(c, 'purchase_order', (p ->> 'id')::uuid), 'posted', '... an all-branch manager => yes');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.order.create', false);
  perform tests.set_claims(tests.tr_k(r, 'mgr_u'));
  return next is(private.share_doc_visible(c, 'purchase_order', (p ->> 'id')::uuid), null, '... the same manager once purchases.order.create is withdrawn => no');
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and role_code = 'branch_manager';
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  perform tests.set_claims(tests.tr_k(r, 'mgr_u'));
  return next is(private.share_doc_visible(c, 'purchase_order', (p ->> 'id')::uuid), null, '... or once his cost view is withdrawn => no');
  -- a cancelled order is still shown, with its status; revoke works
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, (p ->> 'id')::uuid, null);
  return next is(tests.shr_view(t) -> 'document' ->> 'status', 'cancelled', 'the supplier sees that the order was cancelled');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.share_link_revoke(c, 'purchase_order', (p ->> 'id')::uuid), '{"revoked":1}'::jsonb, 'revoke ends the link');
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', '... the page is gone');
  -- the POS registration still refuses a purchase order (decision G: register_share_token not redefined)
  perform tests.as_postgres();
  m := tests.tr_k(r, 'owner_m');
  e := tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'purchase_order', p ->> 'id', 'P' || repeat('b', 42), m));
  return next is(e ->> 'code', 'NOT_FOUND', 'register_share_token(purchase_order): NOT_FOUND');
  -- the other types are unchanged
  return next is(tests.inv_err(format($q$select private.share_check_args('not_a_type', %L)$q$, gen_random_uuid())) -> 'detail' -> 'errors',
                 '[{"field":"doc_type","code":"invalid"}]'::jsonb, 'an unknown type is still refused');
  return next ok(has_function_privilege('anon', 'public.public_document_view(text)', 'execute'), 'anon still executes public_document_view');
  return next ok(not has_function_privilege('anon', 'public.purchase_order_save(uuid, jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.purchase_order_close(uuid, uuid, text)', 'execute')
                 and not has_function_privilege('anon', 'public.purchase_order_from_shortages(uuid, uuid)', 'execute'), '... and none of the order RPCs');
end $$;
