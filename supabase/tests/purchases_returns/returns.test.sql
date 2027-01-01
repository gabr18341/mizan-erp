-- T005 Task 5 (migration 20270120000005): purchase returns and supplier credit notes (purchase_return_post).
--   pret_01 isolation: companies (RLS, RPC) and branches; who reads returns, their lines and credit rows (q8); rights; rows never change; audit
--   pret_02 a return without an invoice (SDG at the current average, the price difference on 5111; USD at the rate of the day); a USD return with
--           an invoice at the invoice's rate; shape errors; BATCH_REQUIRED
--   pret_03 Review Focus 3: a batch of which part was sold => INSUFFICIENT_BATCH_QTY (negative stock allowed or not); batch_id/not_original
--   pret_04 Review Focus 3, O37: an untracked item, negative stock refused => INSUFFICIENT_STOCK; allowed => posts with NEGATIVE_STOCK
--   pret_05 above what was received => qty/exceeds_invoiced; cumulative amounts add up to the line; tax; dates; PERIOD_CLOSED; the invoice cancel
--           refuses an invoice with returns (IN_USE has_returns)
--   pret_06 a return after the invoice was paid: the supplier owes us (debit balance), statement = ledger; a supplier receipt takes it back;
--           (review I1; T005 Task 6) registered with the direction rule: a supplier payment voucher allocating to it is refused (wrong_direction)
--   pret_07 a supplier credit note (price_credit): the part of the goods still held lowers the inventory, the rest goes to 5111; without an
--           invoice all to 5111; never above the invoice
--   pret_08 Review Focus 2: replay (same request => replayed, nothing written; another user => DUPLICATE; another payload => request_id/conflict)
--   pret_09 (review I2) credit notes netted into later goods returns: credit then full return accepted with exact totals; return then credit
--           still capped; partial returns around a credit (two lines, one taxed) add up to the invoice to the cent
--   pret_10 (review) credit-note edge cases: zero stock, negative stock, a credit above the item's stock value (capped at it), a USD invoice,
--           rounding across several items
-- Every scenario ends with tests.prt_ties: balance = sum(moves); inventory ledger = stock value (tests.stk_ties); one purchase_return entry per
-- return, balanced; the supplier sub-ledger = the ap control account.
-- Helpers: purchases_orders/orders.test.sql (tests.po_new: sinv_new + suppliers `s1` SDG, `s2` USD), sales/invoices.test.sql (tests.sinv_*),
-- inventory/transfers.test.sql (tests.tr_k), inventory/catalog.test.sql (tests.inv_err), inventory/stock_engine.test.sql (tests.stk_*),
-- inventory/stock_vouchers_dates.test.sql (tests.dd_*), accounting/accounts.test.sql (tests.acc_new_company). The purchase invoice helpers are
-- local (prt_inv) so this bundle does not pull in purchases_invoices.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- an invoice line {item_id, qty, unit_cost} + extra keys
create or replace function tests.prt_il(p_item uuid, p_qty numeric, p_cost numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'qty', p_qty, 'unit_cost', p_cost) || coalesce(p_extra, '{}'::jsonb) $$;

-- a posted purchase invoice into W: supplier key, lines (+ extra keys), saved and posted by the owner
create or replace function tests.prt_inv(r jsonb, p_sup text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v_id uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_id := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> p_sup, 'lines', p_lines)
                                                 || coalesce(p_extra, '{}'::jsonb)) ->> 'id')::uuid;
  return public.purchase_invoice_post(c, v_id, gen_random_uuid());
end $$;

-- purchase_return_post as a user
create or replace function tests.prt_post(r jsonb, p_user text, p_payload jsonb, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.purchase_return_post(tests.tr_k(r, 'company'), p_payload, coalesce(p_req, gen_random_uuid()));
end $$;

-- its refusal {code, detail} (null when it succeeds)
create or replace function tests.prt_err(r jsonb, p_user text, p_payload jsonb, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.purchase_return_post(%L, %L::jsonb, %L)$q$, tests.tr_k(r, 'company'), p_payload,
                              coalesce(p_req, gen_random_uuid())));
end $$;

-- the lines of the entry of a source as text: code:debit:credit[:currency amount] in line order
create or replace function tests.prt_entry(p_company uuid, p_type text, p_id uuid)
returns text language sql stable as $$
  select coalesce(string_agg(a.code || ':' || l.debit::numeric(20,2) || ':' || l.credit::numeric(20,2)
                             || case when l.currency <> 'SDG' then ':' || l.currency || ' ' || l.amount_currency::numeric(20,2) else '' end, ',' order by l.line_no), '')
    from public.journal_entries e
    join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where e.company_id = p_company and e.source_type = p_type and e.source_id = p_id $$;

-- the invariants proved after each scenario: balance = sum(moves); the engine's value invariants (inventory ledger = stock value, ...); every
-- purchase return has exactly one purchase_return entry, it balances and its suppliers line is the document's total; the ap control account =
-- the sum of its supplier party lines (no party-less ap line)
create or replace function tests.prt_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = p_company group by 1, 2, 3
                    except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = p_company) x), 0,
                 p_label || 'balance = sum(moves)');
  return query select * from tests.stk_ties(p_company, p_label);
  return next is((select count(*)::int from public.purchase_returns x
                   where x.company_id = p_company
                     and (select count(*) from public.journal_entries e where e.company_id = p_company and e.source_type = 'purchase_return'
                                                                          and e.source_id = x.id and e.id = x.journal_entry_id) <> 1), 0,
                 p_label || 'every purchase return has exactly one purchase_return entry');
  return next is((select count(*)::int from public.journal_entries e
                   where e.company_id = p_company and e.source_type = 'purchase_return'
                     and (select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.company_id = p_company and l.entry_id = e.id) <> 0), 0,
                 p_label || 'every purchase return entry balances');
  return next is((select count(*)::int from public.purchase_returns x
                   where x.company_id = p_company
                     and (select sum(case when x.currency = 'SDG' then l.debit else l.amount_currency end) from public.journal_lines l
                           where l.company_id = p_company and l.entry_id = x.journal_entry_id and l.party_type = 'supplier') is distinct from x.total), 0,
                 p_label || 'the suppliers line of each return is its total (in the supplier''s currency)');
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.company_id = p_company and a.system_key = 'ap' and l.party_id is null), 0,
                 p_label || 'every ap line names its supplier (sub-ledger = control account)');
end $$;

-- ------------------------------------------------------------------ pret_01 isolation, rights, immutability, audit
create or replace function tests.test_pret_01_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  o jsonb := tests.acc_new_company('pret01o@x.test'); oc uuid := (o ->> 'company')::uuid; ou uuid := (o ->> 'user')::uuid;
  p jsonb; x jsonb; e jsonb; v_pl jsonb;
begin
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(a, 5, 10)));
  v_pl := jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 1)));
  x := tests.prt_post(r, 'user', v_pl);
  return next is(x ->> 'number', 'PRT-' || (select code from public.branches where id = tests.tr_k(r, 'main')) || '-000001', 'the first return is numbered PRT-<branch>-000001');
  -- companies
  perform tests.as_user(ou);
  return next is((select count(*)::int from public.purchase_returns where id = (x ->> 'id')::uuid)
                 + (select count(*)::int from public.purchase_return_lines where return_id = (x ->> 'id')::uuid)
                 + (select count(*)::int from public.document_payments where document_id = (x ->> 'id')::uuid), 0,
                 'the owner of another company reads none of our returns, their lines or credit rows');
  return next is(tests.inv_err(format($q$select public.purchase_return_post(%L, %L::jsonb, %L)$q$, oc, v_pl, gen_random_uuid())) ->> 'code', 'NOT_FOUND',
                 'he cannot return our invoice through his company');
  return next is(tests.inv_err(format($q$select public.purchase_return_post(%L, %L::jsonb, %L)$q$, c, v_pl, gen_random_uuid())) ->> 'code', 'NOT_A_MEMBER',
                 '... nor post in our company');
  -- branches: the manager of B reads nothing of MAIN and cannot return from it
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select count(*)::int from public.purchase_returns where company_id = c)
                 + (select count(*)::int from public.document_payments where company_id = c and document_type = 'purchase_return'), 0,
                 'the manager of B reads no return or credit row of MAIN');
  e := tests.prt_err(r, 'bm_u', v_pl);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... and cannot return a MAIN invoice');
  e := tests.prt_err(r, 'bm_u', jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(
         jsonb_build_object('item_id', a, 'qty', 1, 'unit_cost', 10))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor return goods from a MAIN warehouse');
  -- who reads and who posts (q8)
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.purchase_returns where company_id = c)
                 + (select count(*)::int from public.purchase_return_lines where company_id = c)
                 + (select count(*)::int from public.document_payments where company_id = c and document_type = 'purchase_return'), 0,
                 'a cashier reads no return, line or credit row');
  e := tests.prt_err(r, 'cash_u', v_pl);
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.return.post', 'a cashier returns nothing');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.purchase_returns where company_id = c), 0, 'a storekeeper reads none');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.purchase_returns where company_id = c) || '/' ||
                 (select count(*)::int from public.purchase_return_lines where company_id = c) || '/' ||
                 (select count(*)::int from public.document_payments where company_id = c and document_type = 'purchase_return'), '1/1/1',
                 'an all-branch manager reads the return, its line and its credit row');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  e := tests.prt_err(r, 'mgr_u', v_pl);
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"inventory.cost.view"}}'::jsonb,
                 'his cost view withdrawn, the manager cannot return: INSUFFICIENT_PERMISSION {permission:inventory.cost.view}');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.purchase_returns where company_id = c), 0, '... and reads no return');
  perform tests.as_anon();
  return next throws_ok($q$select * from public.purchase_returns$q$, '42501', null, 'anon cannot read purchase returns');
  -- rows never change; every write is audited
  perform tests.as_postgres();
  return next is(tests.inv_err(format($q$update public.purchase_returns set notes = 'x' where id = %L$q$, x ->> 'id')),
                 '{"code":"DOCUMENT_NOT_DRAFT","detail":{"table":"purchase_returns","reason":"posted_is_immutable"}}'::jsonb, 'a posted return never changes');
  return next is(tests.inv_err(format($q$delete from public.purchase_return_lines where return_id = %L$q$, x ->> 'id')) ->> 'code', 'DOCUMENT_NOT_DRAFT',
                 '... nor do its lines');
  return next is((select new_data ->> 'request_id' from audit.log where company_id = c and record_id = (x ->> 'id')::uuid and action = 'purchase_return_post'),
                 (select request_id::text from public.purchase_returns where id = (x ->> 'id')::uuid), 'the post event is audited with its request id');
  return next ok(exists (select 1 from audit.log where company_id = c and table_name = 'purchase_returns' and record_id = (x ->> 'id')::uuid and action not like 'purchase_return%')
                 and exists (select 1 from audit.log where company_id = c and table_name = 'purchase_return_lines'), 'the row trigger logs the return and its lines');
  return query select * from tests.prt_ties(c, 'pret_01: ');
end $$;

-- ------------------------------------------------------------------ pret_02 without an invoice; USD; shapes
create or replace function tests.test_pret_02_without_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci');
  t uuid := tests.tr_k(r, 't'); x jsonb; p jsonb; e jsonb;
begin
  -- SDG: 4 of A (100 at 10) back at 12: the supplier owes 48, the stock gives up 40 at its average, 8 is a price difference (5111)
  x := tests.prt_post(r, 'user', jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w', 'supplier_ref', 'CN-7',
         'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 4, 'unit_cost', 12))));
  perform tests.as_postgres();
  return next is((x ->> 'kind', x ->> 'total', x ->> 'inventory_amount', x ->> 'cogs_amount', x ->> 'original_invoice_id'),
                 ('goods'::text, '48.00'::text, '40.00'::text, '8.00'::text, null::text), 'goods without an invoice: total 48, inventory 40, price difference 8');
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:48.00:0.00,1141:0.00:40.00,5111:0.00:8.00',
                 'the entry: Dr suppliers 48 / Cr inventory 40 / Cr cost of sales 8');
  return next is((tests.stk_qty(c, a), tests.stk_avg(a)), (96::numeric, 10::numeric), 'A: 96 left at the same average');
  return next is((select string_agg(m.move_type || ':' || m.qty::numeric(20,2) || ':' || k.cost_amount::numeric(20,2) || ':' || m.source_type, ',')
                    from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id where m.source_id = (x ->> 'id')::uuid),
                 'purchase_return:-4.00:-40.00:purchase_return', 'one purchase_return move at the current average, source purchase_return');
  return next is((x -> 'lines' -> 0 ->> 'cost_amount', x -> 'lines' -> 0 ->> 'unit_cost_base'), ('40.00'::text, '10.000000'::text), 'the line records the engine''s cost');
  return next is((select string_agg(method || ':' || amount::text || ':' || amount_base::text, ',') from public.document_payments
                   where document_type = 'purchase_return' and document_id = (x ->> 'id')::uuid), 'credit:48.00:48.00', 'one credit row = the total');
  -- USD with an invoice: the invoice's rate even after the rate changed (no difference against the invoice)
  p := tests.prt_inv(r, 's2', jsonb_build_array(tests.prt_il(ci, 2, 10)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 1))));
  return next is((x ->> 'exchange_rate')::numeric, 2650::numeric, 'a USD return of an invoice takes the invoice''s rate (2,650), not today''s (2,700)');
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:26500.00:0.00:USD 10.00,1141:0.00:26500.00',
                 '... Dr suppliers USD 10 = 26,500 / Cr inventory 26,500 (the unit came in at 26,500)');
  -- USD without an invoice: the rate of the day
  x := tests.prt_post(r, 'user', jsonb_build_object('supplier_id', r ->> 's2', 'warehouse_id', r ->> 'w',
         'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 1, 'unit_cost', 1))));
  return next is(((x ->> 'exchange_rate')::numeric, tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid)),
                 (2700::numeric, '2111:2700.00:0.00:USD 1.00,1141:0.00:10.00,5111:0.00:2690.00'::text), 'without an invoice: the rate of the day (2,700)');
  -- shapes
  e := tests.prt_err(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'colour', 'red', 'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"colour","code":"unknown"},{"line":1,"field":"unit_cost","code":"invalid"},{"field":"supplier_id","code":"required"}]'::jsonb,
                 'unknown keys, a line without its cost, no supplier');
  e := tests.prt_err(r, 'user', jsonb_build_object('supplier_id', r ->> 's1', 'lines', '[]'::jsonb, 'amount', 5));
  return next is(e -> 'detail' -> 'errors', '[{"field":"amount","code":"not_allowed"},{"field":"lines","code":"required"},{"field":"warehouse_id","code":"required"}]'::jsonb,
                 'goods take lines and a warehouse, not an amount');
  e := tests.prt_err(r, 'user', jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(jsonb_build_object('item_id', t, 'qty', 1, 'unit_cost', 5))));
  return next is(e, jsonb_build_object('code', 'BATCH_REQUIRED', 'detail', jsonb_build_object('line', 1, 'item_id', t, 'field', 'batch_id')),
                 'a batch-tracked item without its batch: BATCH_REQUIRED {line, item_id, field:batch_id}');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.purchase_return_post(%L, %L::jsonb, null)$q$, c,
                   jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 1, 'unit_cost', 5)))))
                   -> 'detail' -> 'errors', '[{"field":"request_id","code":"required"}]'::jsonb, 'the request id is required');
  return query select * from tests.prt_ties(c, 'pret_02: ');
end $$;

-- ------------------------------------------------------------------ pret_03 Review Focus 3: a batch partly sold
create or replace function tests.test_pret_03_batch_partly_sold()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret03@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't'); v_x date := tests.dd_today() + 100;
  p jsonb; p2 jsonb; x jsonb; e jsonb; v_s uuid; v_b uuid; v_b2 uuid; v_l text;
begin
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(t, 10, 50, jsonb_build_object('batch_no', 'R-1', 'expiry_date', v_x))));
  v_b := (p -> 'lines' -> 0 ->> 'batch_id')::uuid;
  v_l := p -> 'lines' -> 0 ->> 'line_id';
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(t, 3, 80)), jsonb_build_array(tests.sinv_p('cash', 240))));
  perform tests.sinv_post(r, 'user', v_s);
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 8))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_BATCH_QTY', 'detail', jsonb_build_object('line', 1, 'item_id', t, 'batch_id', v_b,
                   'warehouse_id', r ->> 'w', 'available', 7, 'requested', 8)),
                 '3 of the batch were sold: returning 8 = INSUFFICIENT_BATCH_QTY {line, item_id, batch_id, warehouse_id, available 7, requested 8}');
  perform tests.stk_neg_off(c, 'true');
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 8))));
  return next is(e ->> 'code', 'INSUFFICIENT_BATCH_QTY', '... also when negative stock is allowed (never more than the batch holds)');
  perform tests.stk_neg_off(c, 'false');
  -- a second batch R-2: naming it on a line of R-1 is refused; without an invoice it is capped at what it holds
  p2 := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(t, 5, 50, jsonb_build_object('batch_no', 'R-2', 'expiry_date', v_x))));
  v_b2 := (p2 -> 'lines' -> 0 ->> 'batch_id')::uuid;
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 1, 'batch_id', v_b2))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_original"}]'::jsonb, 'the batch of a line is the batch it received (not_original)');
  e := tests.prt_err(r, 'user', jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w',
         'lines', jsonb_build_array(jsonb_build_object('item_id', t, 'qty', 6, 'unit_cost', 50, 'batch_id', v_b2))));
  return next is(e -> 'detail' ->> 'available', '5', 'without an invoice the named batch caps the quantity too (available 5)');
  -- the 7 left of R-1 go back at the average (50): nothing of R-2 moves
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 7))));
  perform tests.as_postgres();
  return next is((select string_agg(coalesce(b.batch_no, '-') || ':' || sb.qty::numeric(20,2), ',' order by b.batch_no)
                    from public.stock_balances sb join public.batches b on b.id = sb.batch_id where sb.company_id = c and sb.item_id = t),
                 'R-1:0.00,R-2:5.00', 'R-1 is empty, R-2 untouched');
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:350.00:0.00,1141:0.00:350.00', 'Dr suppliers 350 / Cr inventory 350');
  return query select * from tests.prt_ties(c, 'pret_03: ');
end $$;

-- ------------------------------------------------------------------ pret_04 Review Focus 3, O37: an untracked item partly sold
create or replace function tests.test_pret_04_untracked_negative()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret04@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); p jsonb; x jsonb; e jsonb; v_s uuid; v_pl jsonb;
begin
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(ci, 10, 100)));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(ci, 5, 150)), jsonb_build_array(tests.sinv_p('cash', 750))));
  perform tests.sinv_post(r, 'user', v_s);
  v_pl := jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 8)));
  perform tests.stk_neg_off(c, 'false');
  e := tests.prt_err(r, 'user', v_pl);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', ci, 'warehouse_id', r ->> 'w', 'available', 5, 'requested', 8)),
                 'negative stock refused (O37): 8 back of 5 left = INSUFFICIENT_STOCK {item_id, warehouse_id, available, requested}');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.purchase_returns where company_id = c), 0, 'nothing was written');
  perform tests.stk_neg_off(c, 'true');
  x := tests.prt_post(r, 'user', v_pl);
  return next is(x -> 'warnings' -> 0 ->> 'code', 'NEGATIVE_STOCK', 'negative stock allowed: the return posts with the NEGATIVE_STOCK warning');
  return next is((x -> 'warnings' -> 0 ->> 'line')::int, 1, '... naming the line');
  perform tests.as_postgres();
  return next is(tests.stk_qty(c, ci), -3::numeric, 'C1 is at -3');
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:800.00:0.00,1141:0.00:800.00', 'Dr suppliers 800 / Cr inventory 800 (8 at 100)');
  perform tests.stk_neg_off(c, 'false');
  return query select * from tests.prt_ties(c, 'pret_04: ');
end $$;

-- ------------------------------------------------------------------ pret_05 above what was received; cumulative amounts; tax; dates
create or replace function tests.test_pret_05_exceeds_received()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret05@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci');
  n uuid; v_tax uuid; p jsonb; x jsonb; e jsonb; l1 text; l2 text;
begin
  n := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'NR5', false);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tax := (public.tax_upsert(c, '{"name_ar":"ضريبة 10","rate":10}'::jsonb) ->> 'id')::uuid;
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(n, 5, 3.33), tests.prt_il(ci, 3, 100, jsonb_build_object('tax_id', v_tax))));
  l1 := p -> 'lines' -> 0 ->> 'line_id';
  l2 := p -> 'lines' -> 1 ->> 'line_id';
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', l1, 'qty', 3), jsonb_build_object('original_line_id', l2, 'qty', 1))));
  perform tests.as_postgres();
  return next is((x ->> 'total', x ->> 'tax_total'), ('119.99'::text, '10.00'::text), '3 of 5 at 3.33 (9.99) and 1 of 3 at 100 + 10% tax: total 119.99');
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:119.99:0.00,1141:0.00:109.99,1154:0.00:10.00',
                 'Dr suppliers 119.99 / Cr inventory 109.99 / Cr input tax 10');
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l1, 'qty', 3))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"exceeds_invoiced","received":5,"returned":3,"returnable":2}]'::jsonb,
                 'above what was received less what was returned: qty/exceeds_invoiced {received 5, returned 3, returnable 2}');
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', l1, 'qty', 1), jsonb_build_object('original_line_id', l1, 'qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"original_line_id","code":"duplicate"}]'::jsonb, 'one line per original line');
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l1, 'qty', 2))));
  perform tests.as_postgres();
  return next is(x -> 'lines' -> 0 ->> 'net', '6.66', 'the last 2 take what is left of the line (16.65 - 9.99 = 6.66)');
  return next is((select sum(net) from public.purchase_return_lines where original_line_id = l1::uuid),
                 (select net from public.purchase_invoice_lines where id = l1::uuid), 'the returns of a line add up to the line to the cent');
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l1, 'qty', 1))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'returnable', '0', 'nothing left to return on that line');
  -- dates
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'return_date', tests.dd_today() + 1,
         'lines', jsonb_build_array(jsonb_build_object('original_line_id', l2, 'qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"return_date","code":"future"}]'::jsonb, 'a future date is refused');
  perform tests.dd_cover(c, tests.dd_today() - 1);   -- on 1 January yesterday is a day of the year before
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'return_date', tests.dd_today() - 1,
         'lines', jsonb_build_array(jsonb_build_object('original_line_id', l2, 'qty', 1))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'return_date', 'code', 'before_invoice', 'invoice_date', tests.dd_today())),
                 'a date before the invoice is refused (before_invoice)');
  perform tests.dd_period(c, tests.dd_today(), 'closed');
  e := tests.prt_err(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l2, 'qty', 1))));
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a closed period: PERIOD_CLOSED');
  perform tests.dd_period(c, tests.dd_today(), 'open');
  -- the invoice of a return cannot be cancelled (Task 4 reads purchase_returns.original_invoice_id)
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.purchase_invoice_cancel(%L, %L, 'خطأ')$q$, c, p ->> 'id'));
  return next is(e, '{"code":"IN_USE","detail":{"reason":"has_returns"}}'::jsonb, 'an invoice with returns cannot be cancelled: IN_USE has_returns');
  return query select * from tests.prt_ties(c, 'pret_05: ');
end $$;

-- ------------------------------------------------------------------ pret_06 after payment: the supplier owes us; statement = ledger
create or replace function tests.test_pret_06_after_payment()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret06@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); s1 uuid := tests.tr_k(r, 's1');
  p jsonb; x jsonb; s jsonb; v_v uuid;
begin
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(ci, 10, 10)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_v := (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier',
           'party_id', s1, 'amount', 100)) ->> 'id')::uuid;
  perform public.voucher_post(c, v_v);
  return next is((public.supplier_statement(c, s1) ->> 'closing_balance')::numeric, 0::numeric, 'the invoice is paid: nothing owed');
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 4))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.supplier_statement(c, s1);
  return next is((s ->> 'closing_balance')::numeric, -40::numeric, 'after returning 4: the supplier owes us 40 (a debit balance)');
  perform tests.as_postgres();
  return next is((s ->> 'closing_balance')::numeric,
                 (select sum(l.credit - l.debit) from public.journal_lines l join public.accounts a on a.id = l.account_id
                   where l.company_id = c and a.system_key = 'ap' and l.party_type = 'supplier' and l.party_id = s1),
                 'the statement = the ledger');
  return next is(s -> 'rows' -> -1 ->> 'source_type', 'purchase_return', '... its last row is the return');
  return next is((select (balance_due, paid_amount) from public.purchase_invoices where id = (p ->> 'id')::uuid), (100::numeric, 0::numeric),
                 'the invoice is unchanged (balance_due frozen; the return is its own credit)');
  -- review I1, then T005 Task 6 (20270120000006 A): registered WITH the direction rule, settled by a receipt only
  return next is((select voucher_type from private.settlement_sources where document_type = 'purchase_return'), 'receipt',
                 'a purchase return is registered in private.settlement_sources, settled by a supplier receipt (Task 6 direction rule)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c,
                   jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier', 'party_id', s1, 'amount', 40,
                                      'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 40)))))
                   -> 'detail' -> 'errors',
                 '[{"field":"allocations","code":"wrong_direction","line":1}]'::jsonb,
                 'a supplier PAYMENT voucher allocating to a purchase_return is refused (a payment never settles a credit)');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.voucher_allocations where company_id = c and document_type = 'purchase_return'), 0,
                 '... and no allocation names it');
  -- the supplier pays it back: a receipt with party supplier
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_v := (public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box', 'party_type', 'supplier',
           'party_id', s1, 'amount', 40)) ->> 'id')::uuid;
  perform public.voucher_post(c, v_v);
  return next is((public.supplier_statement(c, s1) ->> 'closing_balance')::numeric, 0::numeric, 'a supplier receipt of 40 settles it');
  return query select * from tests.prt_ties(c, 'pret_06: ');
end $$;

-- ------------------------------------------------------------------ pret_07 supplier credit note (price_credit)
create or replace function tests.test_pret_07_credit_note()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret07@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid; p jsonb; x jsonb; e jsonb; v_s uuid;
begin
  n := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'NR7', false);
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(n, 10, 100)));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(n, 4, 150)), jsonb_build_array(tests.sinv_p('cash', 600))));
  perform tests.sinv_post(r, 'user', v_s);
  -- 100 off the invoice: 6 of the 10 are still held => 60 off the stock, 40 (the 4 sold) to cost of sales
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 100, 'supplier_ref', 'CN-1'));
  perform tests.as_postgres();
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:100.00:0.00,1141:0.00:60.00,5111:0.00:40.00',
                 'Dr suppliers 100 / Cr inventory 60 (the goods still held) / Cr cost of sales 40 (the goods sold)');
  return next is((tests.stk_qty(c, n), (select stock_value_base from public.item_costs where item_id = n), tests.stk_avg(n)),
                 (6::numeric, 540::numeric, 90::numeric), 'the 6 left are now worth 540 (average 90)');
  return next is(x -> 'cost_allocation', jsonb_build_array(jsonb_build_object('item_id', n, 'share', 100, 'inventory', 60, 'cogs', 40)),
                 'the split is recorded on the document');
  return next is((select count(*)::int from public.stock_moves where source_id = (x ->> 'id')::uuid), 0, 'a credit note moves no stock');
  return next is((x ->> 'kind', x ->> 'warehouse_id', jsonb_array_length(x -> 'lines')), ('price_credit'::text, null::text, 0), '... and has no lines');
  -- never above the invoice (1,000 - 100 already credited)
  e := tests.prt_err(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 901));
  return next is(e -> 'detail' -> 'errors', '[{"field":"total","code":"exceeds_invoice","max":900}]'::jsonb, 'never more than the invoice: total/exceeds_invoice {max 900}');
  e := tests.prt_err(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 5, 'lines', '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"not_allowed"}]'::jsonb, 'a credit note takes no lines');
  e := tests.prt_err(r, 'user', jsonb_build_object('kind', 'price_credit', 'supplier_id', r ->> 's1', 'amount', 5));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_id","code":"required"}]'::jsonb, 'without an invoice it names its branch');
  -- without an invoice: everything to cost of sales
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'supplier_id', r ->> 's1', 'branch_id', r ->> 'main', 'amount', 50));
  perform tests.as_postgres();
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:50.00:0.00,5111:0.00:50.00', 'without an invoice: Dr suppliers 50 / Cr cost of sales 50');
  return query select * from tests.prt_ties(c, 'pret_07: ');
end $$;

-- ------------------------------------------------------------------ pret_08 Review Focus 2: replay
create or replace function tests.test_pret_08_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); q uuid := gen_random_uuid();
  v_pl jsonb; x jsonb; y jsonb; e jsonb;
begin
  v_pl := jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 1, 'unit_cost', 10)));
  x := tests.prt_post(r, 'user', v_pl, q);
  y := tests.prt_post(r, 'user', v_pl, q);
  return next is(y ->> 'replayed', 'true', 'the same request again: replayed');
  return next is(y - 'replayed' - 'warnings', x - 'warnings', '... with the stored result');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.purchase_returns where company_id = c) || '/' ||
                 (select count(*)::int from public.stock_moves where company_id = c and source_type = 'purchase_return') || '/' ||
                 (select count(*)::int from public.journal_entries where company_id = c and source_type = 'purchase_return'), '1/1/1',
                 '... and nothing written twice (one return, one move, one entry)');
  e := tests.prt_err(r, 'mgr_u', v_pl, q);
  return next is(e, '{"code":"DUPLICATE","detail":{"field":"request_id"}}'::jsonb, 'another user with the same request id: DUPLICATE');
  e := tests.prt_err(r, 'user', jsonb_set(v_pl, '{lines,0,qty}', '2'), q);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'another payload with the same request id: request_id/conflict');
  return query select * from tests.prt_ties(c, 'pret_08: ');
end $$;

-- ------------------------------------------------------------------ pret_09 (review I2) credit notes netted into later goods returns
create or replace function tests.test_pret_09_credit_then_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret09@x.test'); c uuid := tests.tr_k(r, 'company'); s1 uuid := tests.tr_k(r, 's1');
  n uuid; m uuid; k uuid; v_tax uuid; p jsonb; x jsonb; e jsonb; l1 text; l2 text; v_ret numeric := 0;
begin
  n := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'NR9', false);
  m := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'MR9', false);
  k := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'KR9', false);
  -- (a) 10 x 100, a credit of 100, then all 10 back: 900, the invoice is exactly covered
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(n, 10, 100)));
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 100));
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 10))));
  perform tests.as_postgres();
  return next is((x ->> 'total', x -> 'lines' -> 0 ->> 'net', x ->> 'subtotal'), ('900.00'::text, '900.00'::text, '900.00'::text),
                 'credit 100 then a full return of 10 x 100: accepted, total 900 (the credit is netted in)');
  return next is((select sum(total) from public.purchase_returns where original_invoice_id = (p ->> 'id')::uuid),
                 (select total from public.purchase_invoices where id = (p ->> 'id')::uuid), 'returns + credits = the invoice total exactly');
  return next is(tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), '2111:900.00:0.00,1141:0.00:900.00',
                 'Dr suppliers 900 / Cr inventory 900 (the 10 left at the credited average 90): no cogs difference');
  return next is((tests.stk_qty(c, n), (select stock_value_base from public.item_costs where item_id = n)), (0::numeric, 0::numeric), 'N is empty, worth 0');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((public.supplier_statement(c, s1) ->> 'closing_balance')::numeric, 0::numeric, 'the supplier owes and is owed nothing on it');
  -- (b) a return then a credit: the credit is still capped by what is left
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(m, 10, 100)));
  perform tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
            jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 4))));
  e := tests.prt_err(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 600.01));
  return next is(e -> 'detail' -> 'errors', '[{"field":"total","code":"exceeds_invoice","max":600.00}]'::jsonb,
                 'return 4 of 10 x 100, then a credit of 600.01: total/exceeds_invoice {max 600}');
  perform tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
            jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 6))));
  e := tests.prt_err(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 0.01));
  return next is(e -> 'detail' -> 'errors', '[{"field":"total","code":"exceeds_invoice","max":0.00}]'::jsonb, 'all returned: no credit left (max 0)');
  -- (c) two lines (one taxed 10%), returns before and after an odd credit: they add up to the invoice to the cent
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tax := (public.tax_upsert(c, '{"name_ar":"ضريبة 10","rate":10}'::jsonb) ->> 'id')::uuid;
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(k, 7, 3.33), tests.prt_il(n, 3, 100, jsonb_build_object('tax_id', v_tax))));
  l1 := p -> 'lines' -> 0 ->> 'line_id';
  l2 := p -> 'lines' -> 1 ->> 'line_id';
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l1, 'qty', 2))));
  return next is(x ->> 'total', '6.66', 'before any credit: 2 of 7 x 3.33 = 6.66');
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 10.01));
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l1, 'qty', 3))));
  v_ret := v_ret + (x ->> 'total')::numeric;
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l2, 'qty', 2))));
  v_ret := v_ret + (x ->> 'total')::numeric;
  return next is(x ->> 'tax_total', '20.00', 'a credit without tax leaves the tax of a return whole (2 x 10)');
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', l1, 'qty', 2), jsonb_build_object('original_line_id', l2, 'qty', 1))));
  v_ret := v_ret + (x ->> 'total')::numeric;
  perform tests.as_postgres();
  return next is(v_ret + 6.66 + 10.01, (select total from public.purchase_invoices where id = (p ->> 'id')::uuid),
                 'the partial returns after the credit + the credit + the first return = the invoice total (353.31) to the cent');
  return next ok(v_ret < 353.31 - 6.66, '... the returns after the credit took less than the original price (the credit is netted in)');
  return next is((select sum(tax_total) from public.purchase_returns where original_invoice_id = (p ->> 'id')::uuid),
                 (select tax_total from public.purchase_invoices where id = (p ->> 'id')::uuid), 'all the input tax of the invoice is reversed, once');
  return next is((select count(*)::int from public.purchase_return_lines l join public.purchase_returns x on x.id = l.return_id
                   where x.original_invoice_id = (p ->> 'id')::uuid and (l.net < 0 or l.tax_amount < 0 or l.gross < 0 or l.line_total <> l.net + l.tax_amount)), 0,
                 'no line goes negative and every line is net + tax');
  e := tests.prt_err(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 0.01));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'max', '0.00', 'the invoice is fully covered');
  return query select * from tests.prt_ties(c, 'pret_09: ');
end $$;

-- ------------------------------------------------------------------ pret_10 (review) credit-note edge cases
create or replace function tests.test_pret_10_credit_note_edges()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pret10@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci');
  z uuid; g uuid; h uuid; i1 uuid; i2 uuid; i3 uuid; p jsonb; x jsonb; v_s uuid;
begin
  z := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'ZR10', false);
  g := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'GR10', false);
  h := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'HR10', false);
  i1 := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'I1R10', false);
  i2 := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'I2R10', false);
  i3 := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'I3R10', false);
  -- zero stock: all 10 sold, a credit of 100 all to cost of sales
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(z, 10, 100)));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(z, 10, 150)), jsonb_build_array(tests.sinv_p('cash', 1500))));
  perform tests.sinv_post(r, 'user', v_s);
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 100));
  perform tests.as_postgres();
  return next is((tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid), (select stock_value_base from public.item_costs where item_id = z)),
                 ('2111:100.00:0.00,5111:0.00:100.00'::text, 0::numeric), 'zero stock: the credit goes to cost of sales, the item stays worth 0');
  -- negative stock: 12 of 10 sold, nothing is held
  perform tests.stk_neg_off(c, 'true');
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(g, 10, 100)));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(g, 12, 150)), jsonb_build_array(tests.sinv_p('cash', 1800))));
  perform tests.sinv_post(r, 'user', v_s);
  perform tests.stk_neg_off(c, 'false');
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 50));
  perform tests.as_postgres();
  return next is((tests.stk_qty(c, g), x ->> 'inventory_amount', x ->> 'cogs_amount'), (-2::numeric, '0.00'::text, '50.00'::text),
                 'negative stock (-2): nothing held, the whole credit to cost of sales');
  -- above the stock value: 10 at 100 by the invoice + 10 at 1 by another, 15 sold => 5 left worth 252.50; a credit of 1,000 on the invoice
  -- would put 500 (half of the 10 kept) on the stock: capped at its value 252.50, the rest to cost of sales
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(h, 10, 100)));
  perform tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(h, 10, 1)));
  v_s := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(h, 15, 150)), jsonb_build_array(tests.sinv_p('cash', 2250))));
  perform tests.sinv_post(r, 'user', v_s);
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 1000));
  perform tests.as_postgres();
  return next is((x ->> 'inventory_amount', x ->> 'cogs_amount', (select stock_value_base from public.item_costs where item_id = h), tests.stk_avg(h)),
                 ('252.50'::text, '747.50'::text, 0::numeric, 0::numeric), 'a credit above the stock value is capped at it (252.50), the rest (747.50) to cost of sales');
  -- a USD invoice: the credit at the invoice's rate even after the rate changed; nothing sold => all on the stock
  p := tests.prt_inv(r, 's2', jsonb_build_array(tests.prt_il(ci, 2, 10)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 5));
  perform tests.as_postgres();
  return next is(((x ->> 'exchange_rate')::numeric, tests.prt_entry(c, 'purchase_return', (x ->> 'id')::uuid)),
                 (2650::numeric, '2111:13250.00:0.00:USD 5.00,1141:0.00:13250.00'::text),
                 'USD credit of 5 at the invoice''s rate 2,650 (not 2,700): Dr suppliers USD 5 = 13,250 / Cr inventory 13,250');
  -- rounding across several items: 100 over three equal lines => 33.34 + 33.33 + 33.33, nothing lost
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(i1, 1, 100), tests.prt_il(i2, 1, 100), tests.prt_il(i3, 1, 100)));
  x := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p ->> 'id', 'amount', 100));
  perform tests.as_postgres();
  return next is((select string_agg((e ->> 'share')::numeric(20,2)::text, ',' order by (e ->> 'share')::numeric, e ->> 'item_id')
                    from jsonb_array_elements(x -> 'cost_allocation') e), '33.33,33.33,33.34', 'three equal items share 100 as 33.33, 33.33, 33.34');
  return next is(((select sum((e ->> 'share')::numeric) from jsonb_array_elements(x -> 'cost_allocation') e), x ->> 'inventory_amount', x ->> 'cogs_amount'),
                 (100::numeric, '100.00'::text, '0.00'::text), '... adding up to the credit, all on the stock');
  return next is((select sum(stock_value_base) from public.item_costs where item_id in (i1, i2, i3)), 200::numeric, 'the three items are worth 300 - 100');
  return query select * from tests.prt_ties(c, 'pret_10: ');
end $$;
