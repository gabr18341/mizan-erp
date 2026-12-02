-- T003 Task 7: stock write-offs (damage, expiry, loss), migration 20261218000010: stock_adjustment_post only. A write-off is ONE document posted
-- at once (no draft, no cancel: the plan lists only the post RPC and a reversal is not asked for); status 'posted'. It removes stock with a
-- mandatory reason and posts the loss: Dr inventory_loss (5113) / Cr inventory (1141), ONE aggregated entry for the document.
-- Uses tests.tr_* (transfers.test.sql: tr_new, tr_k, tr_stock, tr_stock_a, tr_line, tr_bal, tr_written), tests.stk_* (stock_engine.test.sql),
-- tests.inv_err / inv_item (catalog.test.sql), tests.ib_lines (interbranch.test.sql), tests.cn_bulk (counts.test.sql); every helper is created
-- before any test runs. The helpers here are plpgsql so the file loads before the function exists (RED run).
--
-- Numbers (non round on purpose). A1 in W (tests.tr_stock_a): 7 x 12.3456 + 5.5 x 20.1234: Q 12.5, V 197.10, A 15.768; 2.5 of it cost
-- round(2.5 x 15.768, 2) = 39.42. T1 (batches): 5 x 3.3333 = 16.67 (A 3.334); 3 of it cost round(3 x 3.334, 2) = 10.00. B1 (carton = 12):
-- 30 x 2.0333 (61.00) + 18.5 x 2.7777 (51.39): Q 48.5, V 112.39, A 2.3173195876; one carton (12) costs round(12 x 2.3173195876, 2) = 27.81 and then
-- 2.5 pieces cost round(2.5 x (84.58 / 36.5 = 2.317260274), 2) = 5.79.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.ad_pl(r jsonb, p_wh text, p_reason text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('warehouse_id', r ->> p_wh, 'reason', p_reason, 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb) $$;

-- post as a user key (stays that user)
create or replace function tests.ad_post(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_adjustment_post(tests.tr_k(r, 'company'), p_payload);
end $$;

-- {code, detail} of the failure of a post as a user key (null when it succeeds); stays that user
create or replace function tests.ad_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

-- the entry of a write-off (source 'stock_adjustment'), null when none was posted
create or replace function tests.ad_entry(p_company uuid, p_doc uuid)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  select e.id into v from public.journal_entries e where e.company_id = p_company and e.source_type = 'stock_adjustment' and e.source_id = p_doc;
  return v;
end $$;

create or replace function tests.ad_count(p_company uuid)
returns int language plpgsql as $$
declare v int;
begin
  perform tests.as_postgres();
  select count(*)::int into v from public.stock_adjustments where company_id = p_company;
  return v;
end $$;

-- the warning codes of a result, sorted, comma separated
create or replace function tests.ad_codes(p_result jsonb)
returns text language sql immutable as
$$ select coalesce(string_agg(w ->> 'code', ',' order by w ->> 'code'), '') from jsonb_array_elements(coalesce(p_result -> 'warnings', '[]'::jsonb)) w $$;

-- the money of a posted write-off: the engine's cost_amounts of its moves against the lines of its entry
create or replace function tests.ad_money(p_company uuid, p_doc uuid)
returns jsonb language plpgsql as $$
declare v_e uuid := tests.ad_entry(p_company, p_doc);
begin
  perform tests.as_postgres();
  return jsonb_build_object(
    'moves', (select count(*) from public.stock_moves m where m.company_id = p_company and m.source_type = 'stock_adjustment' and m.source_id = p_doc),
    'engine', (select coalesce(- sum(k.cost_amount), 0) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id
                where m.company_id = p_company and m.source_type = 'stock_adjustment' and m.source_id = p_doc),
    'loss_d', (select coalesce(sum(l.debit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory_loss'),
    'inv_c', (select coalesce(sum(l.credit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory'),
    'lines', (select count(*) from public.journal_lines l where l.entry_id = v_e));
end $$;

-- ------------------------------------------------------------------ 01 the plan's example: 3 of an expired batch written off; balance and entry
create or replace function tests.test_adj_01_plan_example()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't');
  w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece'); v_b uuid; res jsonb; x uuid; v_e uuid; v_ln jsonb;
begin
  v_b := tests.stk_batch(c, t, 'EXP1', tests.jv_today() - 10);
  perform tests.tr_stock(r, 'w', 't', 5, 3.3333, v_b);
  perform tests.tr_stock_a(r);
  return next is(tests.tr_bal(c, w, t, v_b), 5::numeric, 'setup: 5 of the expired batch');
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'expired', jsonb_build_array(
           tests.tr_line(t, p, 3, jsonb_build_object('batch_id', v_b, 'note', 'منتهية')),
           tests.tr_line(a, p, 2.5, jsonb_build_object('reason', 'damaged')))));
  x := (res ->> 'id')::uuid;
  return next is(res ->> 'status', 'posted', 'posted at once');
  return next ok(res ->> 'number' ~ '^ADJ-MAIN-[0-9]{6}$', '... numbered ADJ-MAIN-nnnnnn');
  return next is(res ->> 'number', 'ADJ-MAIN-000001', '... the first one');
  return next is(res ->> 'reason', 'expired', '... the document reason');
  return next is(res ->> 'warehouse_id', w::text, '... the warehouse');
  return next is(tests.ad_codes(res), '', 'no warning: an expired batch leaves through a write-off without EXPIRED_BATCH (warn policy), and stock was enough');
  return next is(tests.tr_bal(c, w, t, v_b), 2::numeric, 'the batch balance is 5 - 3 = 2');
  return next is(tests.tr_bal(c, w, a), 10::numeric, 'A1 balance is 12.5 - 2.5 = 10');
  v_e := tests.ad_entry(c, x);
  return next is(res ->> 'entry_id', v_e::text, 'the result names the entry');
  return next is(tests.ib_lines(v_e), '5113:D:49.42:MAIN 1141:C:49.42:MAIN', 'ONE aggregated entry: Dr inventory_loss 5113 / Cr inventory 1141 = 39.42 + 10.00');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_adjustment' and source_id = x), 1, 'exactly one entry for the document');
  return next is(tests.stk_value(c), 164.35::numeric, 'the stock value: T1 6.67 + A1 157.68');
  return next is(tests.ad_money(c, x), jsonb_build_object('moves', 2, 'engine', 49.42, 'loss_d', 49.42, 'inv_c', 49.42, 'lines', 2),
                 'two write_off moves; the entry carries exactly the engine''s cost_amounts');
  perform tests.as_postgres();
  return next is((select string_agg(m.move_type || ':' || m.qty::text, ',' order by m.qty) from public.stock_moves m where m.source_type = 'stock_adjustment' and m.source_id = x),
                 'write_off:-3.000000,write_off:-2.500000', 'the moves are write_off, outbound, in base units');
  return next is((select count(*)::int from public.stock_moves m where m.source_type = 'stock_adjustment' and m.source_id = x
                    and m.source_line_id in (select l.id from public.stock_adjustment_lines l where l.adjustment_id = x)), 2, '... and refer to their document lines');
  v_ln := res -> 'lines';
  return next is(jsonb_array_length(v_ln), 2, 'the result lists the lines');
  return next is(v_ln -> 0 ->> 'line_no', '1', '... in order');
  return next is(v_ln -> 0 ->> 'reason', 'expired', 'line 1 takes the document reason');
  return next is(v_ln -> 1 ->> 'reason', 'damaged', 'line 2 overrides it: damaged');
  return next is((select string_agg(l.line_no || ':' || l.reason || ':' || l.base_qty::text || ':' || coalesce(l.note, '-'), ',' order by l.line_no) from public.stock_adjustment_lines l where l.adjustment_id = x),
                 '1:expired:3.000000:منتهية,2:damaged:2.500000:-', 'the stored lines carry the effective reason of each line');
  return next is((select status || ':' || reason || ':' || branch_id::text from public.stock_adjustments where id = x), 'posted:expired:' || tests.tr_k(r, 'main')::text, 'the stored header: posted, reason, the warehouse''s branch');
  return query select * from tests.stk_ties(c, 'plan example: ');
end $$;

-- ------------------------------------------------------------------ 02 validation: every error code, nothing written
create or replace function tests.test_adj_02_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); v_b uuid; v_s uuid; e jsonb; v_w text; v_pl jsonb;
begin
  v_b := tests.stk_batch(c, t, 'B-1', tests.jv_today() + 30);
  perform tests.tr_stock(r, 'w', 't', 5, 3.3333, v_b);
  perform tests.tr_stock_a(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s := (public.item_upsert(c, tests.inv_item('SRV1', p, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  v_w := tests.tr_written(c);
  -- the plan's step: a tracked item without a batch
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.tr_line(t, p, 1))));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'batch_id', 'code', 'BATCH_REQUIRED')))),
                 'a tracked item without a batch: BATCH_REQUIRED on batch_id');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  -- the payload and the header
  e := tests.ad_err(r, 'mgr_u', '[]'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"adjustment","code":"invalid"}]'::jsonb, 'a payload that is not an object');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'no lines: lines/invalid');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', '{}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'lines that are not an array: lines/invalid');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', (select jsonb_agg(tests.tr_line(a, p, 0.001)) from generate_series(1, 201))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"too_many_lines","max":200}]'::jsonb, '201 lines: too_many_lines {max: 200}, before any work');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 1)), '{"foo":1}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"foo","code":"unknown"}]'::jsonb, 'an unknown key: foo/unknown');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  e := tests.ad_err(r, 'mgr_u', jsonb_build_object('warehouse_id', w, 'lines', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"required"}]'::jsonb, 'no reason: reason/required');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'stolen', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a reason outside expired / damaged / lost / other: reason/invalid');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 1)), '{"note":12}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"note","code":"invalid"}]'::jsonb, 'a note that is not text: note/invalid');
  e := tests.ad_err(r, 'mgr_u', jsonb_build_object('reason', 'lost', 'lines', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"required"}]'::jsonb, 'no warehouse: warehouse_id/required');
  e := tests.ad_err(r, 'mgr_u', jsonb_build_object('warehouse_id', 'abc', 'reason', 'lost', 'lines', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"invalid"}]'::jsonb, 'a warehouse id that is not a uuid: warehouse_id/invalid');
  e := tests.ad_err(r, 'mgr_u', jsonb_build_object('warehouse_id', gen_random_uuid(), 'reason', 'lost', 'lines', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'an unknown warehouse: warehouse_id/not_found');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'transit', 'lost', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"transit"}]'::jsonb, 'the transit warehouse (a shortage is written off by the transfer): warehouse_id/transit');
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = tests.tr_k(r, 'w2');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w2', 'lost', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"inactive"}]'::jsonb, 'an inactive warehouse: warehouse_id/inactive');
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = tests.tr_k(r, 'w2');
  v_w := tests.tr_written(c);   -- the two warehouse updates above are audited; the refused calls below must add nothing
  -- the lines, all at once (the order of the codes inside a line: keys, item, unit, qty, batch, reason, note)
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(
         tests.tr_line(a, p, 0),                                                                  -- 1 qty
         tests.tr_line(t, p, 1),                                                                  -- 2 batch required
         tests.tr_line(a, p, 1, jsonb_build_object('batch_id', v_b)),                             -- 3 not tracked
         tests.tr_line(t, p, 1, jsonb_build_object('batch_id', gen_random_uuid())),               -- 4 batch not found
         tests.tr_line(a, k, 1),                                                                  -- 5 the unit is not the item's
         tests.tr_line(v_s, p, 1),                                                                -- 6 a service
         tests.tr_line(gen_random_uuid(), p, 1),                                                  -- 7 unknown item
         tests.tr_line(a, p, 1, jsonb_build_object('reason', 'zzz')),                             -- 8 bad line reason
         tests.tr_line(a, p, 1, jsonb_build_object('foo', 1)),                                    -- 9 unknown key
         tests.tr_line(a, p, 1.1234567),                                                          -- 10 seven decimals
         tests.tr_line(a, p, -1),                                                                 -- 11 negative
         jsonb_build_object('unit_id', p, 'qty', 1),                                              -- 12 no item
         jsonb_build_object('item_id', a, 'qty', 1),                                              -- 13 no unit
         jsonb_build_object('item_id', a, 'unit_id', p),                                          -- 14 no qty
         tests.tr_line(a, p, 1, jsonb_build_object('note', 5)),                                   -- 15 note
         '5'::jsonb)));                                                                           -- 16 not an object
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(
    jsonb_build_object('line', 1, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 2, 'field', 'batch_id', 'code', 'BATCH_REQUIRED'),
    jsonb_build_object('line', 3, 'field', 'batch_id', 'code', 'not_tracked'),
    jsonb_build_object('line', 4, 'field', 'batch_id', 'code', 'not_found'),
    jsonb_build_object('line', 5, 'field', 'unit_id', 'code', 'not_found'),
    jsonb_build_object('line', 6, 'field', 'item_id', 'code', 'not_stock'),
    jsonb_build_object('line', 7, 'field', 'item_id', 'code', 'not_found'),
    jsonb_build_object('line', 8, 'field', 'reason', 'code', 'invalid'),
    jsonb_build_object('line', 9, 'field', 'foo', 'code', 'unknown'),
    jsonb_build_object('line', 10, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 11, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 12, 'field', 'item_id', 'code', 'required'),
    jsonb_build_object('line', 13, 'field', 'unit_id', 'code', 'required'),
    jsonb_build_object('line', 14, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 15, 'field', 'note', 'code', 'invalid'),
    jsonb_build_object('line', 16, 'field', 'line', 'code', 'invalid')), 'every line error with its line number and code');
  -- a batch of another item
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'ci'), p, 1, jsonb_build_object('batch_id', v_b)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_tracked"}]'::jsonb, 'a batch named for an item that does not track batches: not_tracked');
  return next is(tests.tr_written(c), v_w, 'nothing was written by any refused call (no move, no balance, no entry, no audit, no number)');
  return next is(tests.ad_count(c), 0, '... no document');
  return query select * from tests.stk_ties(c, 'validation: ');
end $$;

-- ------------------------------------------------------------------ 03 authorization and branch scope
create or replace function tests.test_adj_03_authorization_and_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb');
  p uuid := tests.tr_k(r, 'piece'); e jsonb; v_w text; v_u uuid; res jsonb; v_pl jsonb;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'wb', 'a', 5, 2.5);
  v_pl := tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 1)));
  v_w := tests.tr_written(c);
  e := tests.ad_err(r, 'cash_u', v_pl);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.adjust')), 'a cashier cannot write off');
  e := tests.ad_err(r, 'km_u', v_pl);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.adjust')), 'a storekeeper does not hold inventory.adjust (checked before the payload)');
  e := tests.ad_err(r, 'km_u', '[]'::jsonb);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... even for a broken payload: the permission first');
  -- a manager of branch B only
  perform tests.as_postgres();
  v_u := tests.create_user('mb.adj03@x.test'); perform tests.add_member(c, v_u, 'branch_manager', array['B']);
  v_w := tests.tr_written(c);
  perform tests.as_user(v_u);
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of branch B cannot write off from a MAIN warehouse');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  res := public.stock_adjustment_post(c, tests.ad_pl(r, 'wb', 'damaged', jsonb_build_array(tests.tr_line(a, p, 2))));
  return next is(res ->> 'number', 'ADJ-B-000001', 'he writes off from the warehouse of his own branch (numbered with the branch code B)');
  return next is(tests.tr_bal(c, wb, a), 3::numeric, '... 5 - 2');
  -- not a member, anonymous
  perform tests.as_postgres();
  perform tests.as_user(tests.create_user('stranger.adj03@x.test'));
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger: NOT_A_MEMBER');
  perform tests.as_anon();
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'permission denied for function stock_adjustment_post', 'anon cannot execute it');
  perform tests.as_postgres();
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'authenticated', true);
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'NOT_AUTHENTICATED', 'no session: NOT_AUTHENTICATED');
  -- a suspended manager
  perform tests.as_postgres();
  update public.company_members set status = 'suspended' where company_id = c and user_id = v_u;
  v_w := tests.tr_written(c);
  perform tests.as_user(v_u);
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, c, tests.ad_pl(r, 'wb', 'lost', jsonb_build_array(tests.tr_line(a, p, 1)))));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a suspended member: NOT_A_MEMBER');
  -- the subscription in read-only mode
  perform tests.as_postgres();
  update public.companies set trial_ends_at = now() - interval '4 days' where id = c;
  v_w := tests.tr_written(c);
  e := tests.ad_err(r, 'user', v_pl);
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a company in read-only mode: SUBSCRIPTION_READ_ONLY');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return query select * from tests.stk_ties(c, 'authorization: ');
end $$;

-- ------------------------------------------------------------------ 04 units: converted to the base unit on the server
create or replace function tests.test_adj_04_units()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj04@x.test'); c uuid := tests.tr_k(r, 'company'); b uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); res jsonb; x uuid; e jsonb;
begin
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.tr_stock(r, 'w', 'bi', 18.5, 2.7777);
  return next is(tests.stk_value(c), 112.39::numeric, 'setup: B1 value 112.39 (Q 48.5)');
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.tr_line(b, k, 1), tests.tr_line(b, p, 2.5))));
  x := (res ->> 'id')::uuid;
  return next is(tests.tr_bal(c, w, b), 34::numeric, 'one carton (12) and 2.5 pieces: 48.5 - 14.5 = 34 (quantities are stored in the base unit)');
  return next is((select string_agg(l.line_no || ':' || l.qty::text || ':' || l.factor::text || ':' || l.base_qty::text, ',' order by l.line_no) from public.stock_adjustment_lines l where l.adjustment_id = x),
                 '1:1.000000:12.000000:12.000000,2:2.500000:1.000000:2.500000', 'the line keeps the unit, the factor at the time and the base quantity');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:33.6:MAIN 1141:C:33.6:MAIN', 'the loss: 27.81 + 5.79 = 33.60');
  return next is(tests.stk_value(c), 78.79::numeric, '... the stock value is 112.39 - 33.60');
  -- half a carton
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(b, k, 0.5))));
  return next is(tests.tr_bal(c, w, b), 28::numeric, 'half a carton is 6 pieces: 34 - 6 = 28');
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(b, k, 0.0000001))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"invalid"}]'::jsonb, 'a quantity with more than 6 decimals is refused');
  return next is((select count(*)::int from public.stock_adjustment_lines l join public.stock_adjustments a on a.id = l.adjustment_id where a.company_id = c), 3, 'only the posted lines exist');
  return query select * from tests.stk_ties(c, 'units: ');
end $$;

-- ------------------------------------------------------------------ 05 the engine's stock rules pass through: negative stock, strict stock, expired batches
create or replace function tests.test_adj_05_negative_stock_default()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  res jsonb; x uuid;
begin
  perform tests.tr_stock_a(r);
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 20))));
  x := (res ->> 'id')::uuid;
  return next is(tests.ad_codes(res), 'NEGATIVE_STOCK', 'more than the stock (setting absent): allowed with the NEGATIVE_STOCK warning');
  return next is((res -> 'warnings' -> 0 ->> 'line'), '1', '... naming the line');
  return next is(tests.tr_bal(c, w, a), -7.5::numeric, '... the balance is 12.5 - 20 = -7.5');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:315.36:MAIN 1141:C:315.36:MAIN', 'the loss is 20 x 15.768 = 315.36 (197.10 + 118.26)');
  return next is(tests.stk_value(c), -118.26::numeric, '... the value is -7.5 x 15.768');
  return query select * from tests.stk_ties(c, 'negative: ');
  -- the warning detail carries no cost
  return next ok(res::text !~ '315\.36|118\.26|15\.768|197\.1', 'no cost figure in the result');
end $$;

create or replace function tests.test_adj_05b_negative_stock_off()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj05b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); res jsonb; e jsonb; v_w text;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 4, 1.1111);
  perform tests.stk_neg_off(c);
  v_w := tests.tr_written(c);
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 13))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', a, 'warehouse_id', w, 'available', 12.5, 'requested', 13)),
                 'allow_negative_stock = false: the engine''s INSUFFICIENT_STOCK passes through unchanged (quantities only)');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  -- the second line fails: the first line''s move is undone with it
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(bi, p, 1), tests.tr_line(a, p, 13))));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'a later line that fails refuses the whole document');
  return next is(tests.tr_written(c), v_w, '... the first line''s move is undone too');
  return next is(tests.ad_count(c), 0, '... and no document exists');
  -- exactly the stock is allowed: the item is emptied
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 12.5))));
  return next is(res ->> 'number', 'ADJ-MAIN-000001', 'the refused calls consumed no number');
  return next is(tests.tr_bal(c, w, a), 0::numeric, 'the exact stock can be written off: balance 0');
  return next is(tests.ib_lines(tests.ad_entry(c, (res ->> 'id')::uuid)), '5113:D:197.1:MAIN 1141:C:197.1:MAIN', '... the whole value 197.10 leaves');
  return next is((select stock_value_base from public.item_costs where item_id = a), 0::numeric, 'Q = 0 => value 0');
  return query select * from tests.stk_ties(c, 'strict: ');
end $$;

create or replace function tests.test_adj_05c_expired_batches_leave_under_both_policies()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj05c@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_old uuid; v_new uuid; res jsonb; e jsonb;
begin
  v_old := tests.stk_batch(c, t, 'OLD', tests.jv_today() - 3);
  v_new := tests.stk_batch(c, t, 'NEW', tests.jv_today() + 90);
  perform tests.tr_stock(r, 'w', 't', 6, 3.3333, v_old);
  perform tests.tr_stock(r, 'w', 't', 8, 4.4444, v_new);
  -- warn (the default)
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.tr_line(t, p, 2, jsonb_build_object('batch_id', v_old)))));
  return next is(tests.ad_codes(res), '', 'policy warn: the expired batch leaves by a write-off with no EXPIRED_BATCH warning');
  return next is(tests.tr_bal(c, w, t, v_old), 4::numeric, '... balance 6 - 2');
  -- block
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -1)$q$, c, tests.tr_k(r, 'main'), w, t, v_old));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'control: with policy block a SALE of the expired batch is refused by the engine');
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.tr_line(t, p, 4, jsonb_build_object('batch_id', v_old)))));
  return next is(res ->> 'status', 'posted', 'policy block: the write-off of the expired batch still goes through');
  return next is(tests.ad_codes(res), '', '... without any warning');
  return next is(tests.tr_bal(c, w, t, v_old), 0::numeric, '... the expired batch is empty');
  -- the batch named is the batch written off: no FEFO redirection
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.tr_line(t, p, 1, jsonb_build_object('batch_id', v_new)))));
  return next is(tests.tr_bal(c, w, t, v_new), 7::numeric, 'a fresh batch named on the line is the one that is reduced (8 - 1)');
  return next is(tests.tr_bal(c, w, t, v_old), 0::numeric, '... the other batch is untouched');
  return query select * from tests.stk_ties(c, 'expired: ');
end $$;

-- ------------------------------------------------------------------ 06 the aggregated entry, zero cost, emptying an item
create or replace function tests.test_adj_06_aggregated_entry_and_money()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj06@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_ids uuid[]; res jsonb; x uuid; m jsonb;
begin
  v_ids := tests.cn_bulk(r, 'w', 'AJ', 150);
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'damaged', (select jsonb_agg(tests.tr_line(v_ids[g], p, 1 + (g % 3) * 0.5 + 0.0007 * g)) from generate_series(1, 150) g)));
  x := (res ->> 'id')::uuid;
  m := tests.ad_money(c, x);
  return next is((m ->> 'moves')::int, 150, '150 lines: 150 write_off moves');
  return next is((m ->> 'lines')::int, 2, '... ONE entry of two lines, not two lines per document line (the journal refuses more than 1000)');
  return next ok((m ->> 'loss_d')::numeric = (m ->> 'engine')::numeric and (m ->> 'inv_c')::numeric = (m ->> 'engine')::numeric and (m ->> 'engine')::numeric > 0,
                 '... Dr inventory_loss and Cr inventory are the exact sum of the engine''s cost_amounts');
  return next is((select count(distinct l.branch_id)::int from public.journal_lines l where l.entry_id = tests.ad_entry(c, x)), 1, '... on the warehouse''s branch');
  return next is(jsonb_array_length(res -> 'lines'), 150, 'the result lists the 150 lines');
  return query select * from tests.stk_ties(c, 'bulk: ');
end $$;

create or replace function tests.test_adj_06b_zero_cost_and_emptying()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj06b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); res jsonb; x uuid;
begin
  -- an item that never had a cost: a write-off of it carries no value (ZERO_COST), and a document of such lines posts no entry
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(ci, p, 2))));
  return next is(tests.ad_codes(res), 'NEGATIVE_STOCK,ZERO_COST', 'an item without a cost: ZERO_COST (and NEGATIVE_STOCK: there was none)');
  return next is(res ->> 'entry_id', null, '... no entry (entry_id null)');
  return next is(tests.ad_entry(c, (res ->> 'id')::uuid), null::uuid, '... none exists');
  return next is(tests.tr_bal(c, w, ci), -2::numeric, '... the quantity still leaves');
  -- a mixed document: only the valued line is in the entry
  perform tests.tr_stock_a(r);
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(ci, p, 1), tests.tr_line(a, p, 2.5))));
  return next is(tests.ib_lines(tests.ad_entry(c, (res ->> 'id')::uuid)), '5113:D:39.42:MAIN 1141:C:39.42:MAIN', 'a mixed document posts the valued part only (2.5 x 15.768 = 39.42)');
  return query select * from tests.stk_ties(c, 'zero cost: ');
  -- emptying an item: V = 0 at Q = 0 and the engine's rounding entry (if any) ties
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 4.5), tests.tr_line(a, p, 5.5), tests.tr_line(a, p, 0.0001))));
  return next is(tests.tr_bal(c, w, a), -0.0001::numeric, 'three lines of one item (allowed: separate reasons or batches): 4.5 + 5.5 + 0.0001 against 10 leaves -0.0001');
  return next is(tests.ad_codes(res), 'NEGATIVE_STOCK', '... the last 0.0001 crosses zero');
  return query select * from tests.stk_ties(c, 'emptied: ');
end $$;

-- ------------------------------------------------------------------ 07 cost confidentiality
create or replace function tests.test_adj_07_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  res jsonb; x uuid; v_all text; v_e uuid; e jsonb;
begin
  perform tests.tr_stock_a(r);
  -- a manager WITHOUT inventory.cost.view (the permission revoked from the role) writes off by quantity and reason
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 2.5, jsonb_build_object('note', 'سرقة')))));
  x := (res ->> 'id')::uuid;
  v_all := res::text;
  return next is(res ->> 'status', 'posted', 'a member without inventory.cost.view posts a write-off');
  return next ok(v_all !~ '39\.42|15\.768|197\.1|157\.68|157\.7|12\.3456|20\.1234', 'no cost figure in the result');
  return next ok(res ? 'entry_id' and res -> 'lines' -> 0 ? 'qty', '... the quantity and the entry id are there (not figures)');
  -- an error carries no figure either: strict stock, too much
  perform tests.stk_neg_off(c);
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 99))));
  return next ok(e::text !~ '15\.768|157\.68|197\.1', 'INSUFFICIENT_STOCK carries quantities only');
  perform tests.stk_neg_off(c, 'true');
  -- reads: the document and its lines are quantities; the entry and the cost rows are restricted
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.stock_adjustments where id = x), 1, 'the manager reads the write-off document');
  return next is((select count(*)::int from public.stock_adjustment_lines where adjustment_id = x), 1, '... and its lines');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_adjustment'), 0, 'the entry is restricted (5113 / 1141): not readable without inventory.cost.view');
  return next is((select count(*)::int from public.stock_move_costs where move_id in (select id from public.stock_moves where source_type = 'stock_adjustment')), 0, 'the cost rows of the moves are not readable either');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_adjustment'), 1, 'the owner (with the permission) reads the entry');
  v_e := tests.ad_entry(c, x);
  return next is(tests.ib_lines(v_e), '5113:D:39.42:MAIN 1141:C:39.42:MAIN', '... a loss of 2.5 x 15.768 = 39.42 (Dr 5113 / Cr 1141)');
  -- the tables carry no cost; the audit carries no amount
  perform tests.as_postgres();
  return next is((select coalesce(string_agg(table_name || '.' || column_name, ', '), '') from information_schema.columns
                   where table_schema = 'public' and table_name in ('stock_adjustments', 'stock_adjustment_lines') and column_name ~ 'cost|amount|value|price|rounding'),
                 '', 'no cost-bearing column in stock_adjustments or stock_adjustment_lines');
  return next ok((select coalesce(string_agg(coalesce(new_data::text, '') || coalesce(old_data::text, ''), ''), '') from audit.log
                   where company_id = c and (action like 'stock_adjustment%' or table_name in ('stock_adjustments', 'stock_adjustment_lines'))) !~ '39\.42|15\.768|197\.1',
                 'no audit row of the document or its event holds an amount');
  return query select * from tests.stk_ties(c, 'confidentiality: ');
end $$;

-- ------------------------------------------------------------------ 08 a closed fiscal period refuses the post, nothing is written
create or replace function tests.test_adj_08_period_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_today date := tests.jv_today(); e jsonb; v_w text; res jsonb; v_pl jsonb;
begin
  perform tests.tr_stock_a(r);
  v_pl := tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 2.5)));
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date <= v_today and end_date >= v_today;
  v_w := tests.tr_written(c);
  e := tests.ad_err(r, 'mgr_u', v_pl);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_today)), 'the period of today is closed: PERIOD_CLOSED for that date');
  return next is(tests.tr_written(c), v_w, '... nothing written (no document, no move, no balance, no entry, no audit)');
  return next is(tests.ad_count(c), 0, '... no document row');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, '... the balance is untouched');
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'open', closed_at = null where company_id = c and status = 'closed';
  res := tests.ad_post(r, 'mgr_u', v_pl);
  return next is(res ->> 'number', 'ADJ-MAIN-000001', 'reopened: the post goes through and the refused call consumed no number');
  return query select * from tests.stk_ties(c, 'period: ');
end $$;

-- ------------------------------------------------------------------ 09 double calls and request_id
create or replace function tests.test_adj_09_request_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_req uuid := gen_random_uuid(); v_pl jsonb; res jsonb; res2 jsonb; e jsonb; v_w text; v_u uuid;
begin
  perform tests.tr_stock_a(r);
  v_pl := tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 2.5)), jsonb_build_object('request_id', v_req));
  res := tests.ad_post(r, 'mgr_u', v_pl);
  return next ok(res ->> 'replayed' is null, 'the first call is not a replay');
  v_w := tests.tr_written(c);
  res2 := tests.ad_post(r, 'mgr_u', v_pl);
  return next is(res2 ->> 'replayed', 'true', 'the second call with the same request_id replays');
  return next is(res2 ->> 'id', res ->> 'id', '... the same document');
  return next is(res2 ->> 'number', res ->> 'number', '... the same number');
  return next is(res2 ->> 'entry_id', res ->> 'entry_id', '... the same entry');
  return next is(res2 -> 'lines', res -> 'lines', '... the same lines');
  return next is(tests.tr_written(c), v_w, '... nothing written by the replay');
  return next is(tests.tr_bal(c, w, a), 10::numeric, '... the stock left once (12.5 - 2.5)');
  -- another payload under the same request_id
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('request_id', v_req)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id with another payload: request_id/conflict');
  -- another user
  e := tests.ad_err(r, 'user', v_pl);
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'the same request_id from another user: DUPLICATE {field: request_id}');
  -- the caller's branch scope is checked before DUPLICATE / conflict
  perform tests.as_postgres();
  v_u := tests.create_user('mb.adj09@x.test'); perform tests.add_member(c, v_u, 'branch_manager', array['B']);
  perform tests.as_user(v_u);
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a user out of the branch scope learns nothing of the stored document (BRANCH_OUT_OF_SCOPE, not DUPLICATE)');
  -- request_id shape
  e := tests.ad_err(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 1)), '{"request_id":"nope"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"invalid"}]'::jsonb, 'a request_id that is not a uuid: request_id/invalid');
  -- without a request_id, two identical calls are two documents (nothing says they are one)
  perform tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.tr_line(a, p, 1))));
  perform tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(tests.ad_count(c), 3, 'without a request_id every call is a new document (3 so far)');
  return next is(tests.tr_bal(c, w, a), 8::numeric, '... 12.5 - 2.5 - 1 - 1');
  return query select * from tests.stk_ties(c, 'request_id: ');
end $$;

-- ------------------------------------------------------------------ 10 audit, schema, RLS
create or replace function tests.test_adj_10_audit_schema_rls()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  res jsonb; x uuid; v_ln uuid;
begin
  perform tests.tr_stock_a(r);
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.tr_line(a, p, 2.5)), '{"note":"سقطت"}'::jsonb));
  x := (res ->> 'id')::uuid;
  perform tests.as_postgres();
  select id into v_ln from public.stock_adjustment_lines where adjustment_id = x;
  return next is((select count(*)::int from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), 1, 'one audit event for the post');
  return next is((select new_data ->> 'reason' from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), 'damaged', '... with the reason');
  return next is((select new_data ->> 'lines' from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), '1', '... the number of lines');
  return next ok((select new_data ? 'entry_id' from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), '... and the entry id');
  return next is((select document_number from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), res ->> 'number', '... under the document number');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_adjustments' and record_id = x) >= 1, 'the table trigger audits the document');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_adjustment_lines') >= 1, '... and its lines');
  -- RLS: forced, select only, the policy follows the branch
  return next is((select string_agg(relname || ':' || relrowsecurity::text || ':' || relforcerowsecurity::text, ',' order by relname) from pg_class
                   where relnamespace = 'public'::regnamespace and relname in ('stock_adjustments', 'stock_adjustment_lines')),
                 'stock_adjustment_lines:true:true,stock_adjustments:true:true', 'RLS enabled and forced on both tables');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_adjustments), 0, 'the storekeeper of branch B does not read a MAIN write-off');
  return next is((select count(*)::int from public.stock_adjustment_lines), 0, '... nor its lines');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_adjustments where id = x), 1, 'the storekeeper of MAIN reads it');
  return next is((select count(*)::int from public.stock_adjustment_lines where adjustment_id = x), 1, '... and its line');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status) values (%L, 'X', %L, %L, 'lost', 'posted')$q$, c, w, tests.tr_k(r, 'main'))) ~ '^42501',
                 'an API role cannot insert a write-off');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_adjustments set reason = 'other' where id = %L$q$, x)) ~ '^42501', '... nor update one');
  return next ok(tests.cn_sqlerr(format($q$delete from public.stock_adjustments where id = %L$q$, x)) ~ '^42501', '... nor delete one');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_adjustment_lines set reason = 'other' where id = %L$q$, v_ln)) ~ '^42501', '... nor a line');
  return next ok(tests.cn_sqlerr(format($q$delete from public.stock_adjustment_lines where id = %L$q$, v_ln)) ~ '^42501', '... nor delete a line');
  -- the database guarantees
  perform tests.as_postgres();
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status) values (%L, 'X1', %L, %L, 'stolen', 'posted')$q$, c, w, tests.tr_k(r, 'main'))) ~ 'check',
                 'a reason outside the list is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status) values (%L, 'X2', %L, %L, 'lost', 'draft')$q$, c, w, tests.tr_k(r, 'main'))) ~ 'check',
                 'a status other than posted is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, unit_id, factor, qty, base_qty, reason) values (%L, %L, 9, %L, %L, 1, 0, 0, 'lost')$q$, c, x, a, p)) ~ 'check',
                 'a line with a zero quantity is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, unit_id, factor, qty, base_qty, reason) values (%L, %L, 1, %L, %L, 1, 1, 1, 'lost')$q$, c, x, a, p)) ~ 'duplicate key|unique',
                 'one line number once per document');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, unit_id, factor, qty, base_qty, reason) values (%L, %L, 9, %L, %L, 1, 1, 1, 'stolen')$q$, c, x, a, p)) ~ 'check',
                 'a line reason outside the list is refused by a check');
  return query select * from tests.stk_ties(c, 'audit: ');
end $$;

-- ------------------------------------------------------------------ 11 a second document, numbering per branch, inactive items
create or replace function tests.test_adj_11_numbering_and_inactive_items()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb');
  p uuid := tests.tr_k(r, 'piece'); res jsonb;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'wb', 'a', 5, 2.5);
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(res ->> 'number', 'ADJ-MAIN-000001', 'MAIN first');
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'wb', 'lost', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(res ->> 'number', 'ADJ-B-000001', 'branch B has its own sequence');
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'other', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(res ->> 'number', 'ADJ-MAIN-000002', 'MAIN second');
  -- the same journal date and branch rules: an entry per document on its own branch
  return next is((select count(*)::int from public.journal_entries e where e.company_id = c and e.source_type = 'stock_adjustment'), 3, 'one entry per document');
  -- an inactive item with stock can still be written off (it is exactly how stock of a retired item leaves)
  perform tests.as_postgres();
  update public.items set is_active = false where id = a;
  res := tests.ad_post(r, 'mgr_u', tests.ad_pl(r, 'w', 'other', jsonb_build_array(tests.tr_line(a, p, 1))));
  return next is(res ->> 'status', 'posted', 'an inactive item with stock can be written off');
  return next is(tests.tr_bal(c, w, a), 9.5::numeric, '... W: 12.5 - 1 - 1 - 1 = 9.5');
  return query select * from tests.stk_ties(c, 'numbering: ');
end $$;
