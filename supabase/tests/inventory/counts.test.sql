-- T003 Task 6: stock counts (physical inventory), migration 20261218000009: stock_count_start / stock_count_record / stock_count_submit /
-- stock_count_post / stock_count_cancel. in_progress -> submitted -> posted, cancelled from in_progress or submitted. The difference is
-- computed AT POSTING, under the item locks: counted - (book_qty_at_start + moves of the same warehouse, item and batch created after started_at and up to
-- the moment the LINE was counted; T014, migration 20270127000001: before it, up to the posting). The clock of each kind of move: t14_count/count.test.sql.
-- Uses tests.tr_* (transfers.test.sql: tr_new, tr_k, tr_stock, tr_stock_a, tr_bal, tr_written), tests.stk_* (stock_engine.test.sql), tests.inv_err /
-- inv_item (catalog.test.sql), tests.ib_lines (interbranch.test.sql) and tests.make_approver; every helper is created before any test runs. The
-- helpers here are plpgsql so the file loads before the tables exist (RED run).
--
-- Numbers (non round on purpose). Item A1 in W: 30 x 12.3456 (370.37) then 20 x 20.1234 (402.47): Q 50, V 772.84, A 15.4568. A sale of 5 costs
-- round(5 x 15.4568, 2) = 77.28 (V 695.56, Q 45, A 15.4568888889); a count difference of -1 costs round(15.4568888889, 2) = 15.46.
-- The standard stock (tests.tr_stock_a): A1 7 x 12.3456 + 5.5 x 20.1234: Q 12.5, V 197.10, A 15.768.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- start a count as a user on a warehouse key; returns the count id
create or replace function tests.cn_start(r jsonb, p_user text, p_wh text default 'w', p_scope jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return (public.stock_count_start(tests.tr_k(r, 'company'), tests.tr_k(r, p_wh), p_scope) ->> 'id')::uuid;
end $$;

-- a record line {item_id, batch_id?, counted_qty}
create or replace function tests.cn_l(p_item uuid, p_qty numeric, p_batch uuid default null)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'counted_qty', p_qty) || case when p_batch is null then '{}'::jsonb else jsonb_build_object('batch_id', p_batch) end $$;

-- record lines as a user (stays that user)
create or replace function tests.cn_rec(r jsonb, p_user text, p_count uuid, p_lines jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_count_record(tests.tr_k(r, 'company'), p_count, p_lines);
end $$;

-- a line of a count as jsonb (read as postgres); null when there is none
create or replace function tests.cn_line(p_count uuid, p_item uuid, p_batch uuid default null)
returns jsonb language plpgsql as $$
declare v jsonb; v_role text := current_setting('role'); v_claims text := current_setting('request.jwt.claims', true);
begin
  perform tests.as_postgres();
  select to_jsonb(l) into v from public.stock_count_lines l where l.count_id = p_count and l.item_id = p_item and l.batch_id is not distinct from p_batch;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  perform set_config('role', v_role, true);
  return v;
end $$;

create or replace function tests.cn_status(p_count uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select status into v from public.stock_counts where id = p_count;
  return v;
end $$;

-- the lines of an entry as 'code:D|C:amount', sorted (the line order of a count follows random uuids)
create or replace function tests.cn_entry_lines(p_entry uuid)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(string_agg(a.code || ':' || case when l.debit > 0 then 'D' else 'C' end || ':' || trim(trailing '.' from trim(trailing '0' from (l.debit + l.credit)::text)),
                                     ' ' order by a.code collate "C", l.debit > 0 desc, l.debit + l.credit), '')
            from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = p_entry);
end $$;

-- the entry of the count (source 'stock_count'), null when none was posted
create or replace function tests.cn_entry(p_company uuid, p_count uuid)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  select e.id into v from public.journal_entries e where e.company_id = p_company and e.source_type = 'stock_count' and e.source_id = p_count;
  return v;
end $$;

-- the warning codes of a result, sorted, comma separated
create or replace function tests.cn_codes(p_result jsonb)
returns text language sql immutable as
$$ select coalesce(string_agg(w ->> 'code', ',' order by w ->> 'code' collate "C"), '') from jsonb_array_elements(coalesce(p_result -> 'warnings', '[]'::jsonb)) w $$;

-- a sale of the item in a warehouse through the simulated document (posts Dr cogs / Cr inventory)
create or replace function tests.cn_sale(r jsonb, p_wh text, p_item uuid, p_q numeric, p_batch uuid default null)
returns jsonb language plpgsql as $$
begin
  return tests.stk_doc(tests.tr_k(r, 'company'), (select branch_id from public.warehouses where id = tests.tr_k(r, p_wh)), tests.tr_k(r, p_wh), p_item, - p_q, null, p_batch);
end $$;

-- the SQLSTATE and message of a failing statement (no json detail needed): text, null when it succeeds
create or replace function tests.cn_sqlerr(p_sql text)
returns text language plpgsql as $$
declare v_state text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text;
  return v_state || ': ' || v_msg;
end $$;

-- ------------------------------------------------------------------ 01 the plan's example: book 50, a sale of 5 during the count, counted 44 => -1 only
create or replace function tests.test_cn_01_plan_example()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  x uuid; res jsonb; res_s jsonb; v_e uuid; v_started timestamptz;
begin
  perform tests.tr_stock(r, 'w', 'a', 30, 12.3456);
  perform tests.tr_stock(r, 'w', 'a', 20, 20.1234);
  return next is(tests.stk_avg(a), 15.4568::numeric, 'setup: the average is 15.4568');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res_s := public.stock_count_start(c, w, '{}'::jsonb);
  x := (res_s ->> 'id')::uuid;
  return next is(res_s ->> 'status', 'in_progress', 'start (a storekeeper): in_progress');
  return next ok(res_s ->> 'number' ~ '^CNT-MAIN-[0-9]{6}$', '... numbered CNT-MAIN-nnnnnn');
  return next is((res_s ->> 'lines')::int, 1, '... one line: the one item with stock in the warehouse');
  return next is(tests.cn_line(x, a) ->> 'book_qty_at_start', '50.000000', 'the book quantity at the start is 50');
  return next ok((tests.cn_line(x, a) ->> 'counted_qty') is null, '... not counted yet');
  perform tests.as_postgres();
  select started_at into v_started from public.stock_counts where id = x;
  return next ok(v_started is not null and v_started <= clock_timestamp(), 'started_at is recorded');

  -- a sale of 5 during the count
  perform tests.cn_sale(r, 'w', a, 5);
  return next is(tests.tr_bal(c, w, a), 45::numeric, 'a sale of 5 during the count: the balance is 45');
  -- counted 10 first, then 44 (the last value wins)
  res := tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 10)));
  return next is((res ->> 'recorded')::int, 1, 'record: one line recorded');
  res := tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 44)));
  return next is(tests.cn_line(x, a) ->> 'counted_qty', '44.000000', 'the second record wins: counted 44');
  return next is(tests.cn_line(x, a) ->> 'book_qty_at_start', '50.000000', '... the book quantity at the start does not change');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_submit(c, x);
  return next is(res ->> 'status', 'submitted', 'submit: submitted');
  return next is((res ->> 'counted')::int, 1, '... one line counted');
  return next is(tests.tr_bal(c, w, a), 45::numeric, 'submit moves nothing');

  -- post: 44 - (50 - 5) = -1
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(res ->> 'status', 'posted', 'post: posted');
  return next is((res ->> 'adjusted')::int, 1, '... one line adjusted');
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '-1.000000', 'the difference is -1 (not -6, not +34)');
  return next is(res -> 'lines' -> 0 ->> 'moves_after_qty', '-5.000000', '... moves after the start: -5');
  return next is(tests.tr_bal(c, w, a), 44::numeric, 'the balance is the counted 44');
  perform tests.as_postgres();
  return next is((select string_agg(m.move_type || ':' || m.qty::text, ',') from public.stock_moves m where m.source_type = 'stock_count' and m.source_id = x), 'count_adjust:-1.000000',
                 'one count_adjust move of -1');
  return next is((select m.source_line_id from public.stock_moves m where m.source_type = 'stock_count' and m.source_id = x), (tests.cn_line(x, a) ->> 'id')::uuid, '... pointing at the count line');
  v_e := tests.cn_entry(c, x);
  return next ok(v_e is not null, 'the count posted its entry');
  return next is((res ->> 'entry_id')::uuid, v_e, '... the result names it');
  return next is(tests.ib_lines(v_e), '5114:D:15.46:MAIN 1141:C:15.46:MAIN', 'Dr inventory_adjust (5114) / Cr inventory 15.46 = round(1 x 15.4568888889, 2)');
  return next is((select stock_value_base from public.item_costs where item_id = a), 680.10::numeric, 'the value: 695.56 - 15.46 = 680.10');
  return next is(tests.cn_line(x, a) ->> 'diff_qty', '-1.000000', 'the line keeps the difference (quantity)');
  return next is(tests.cn_status(x), 'posted', 'status posted');
  return query select * from tests.stk_ties(c, 'plan example: ');
end $$;

-- ------------------------------------------------------------------ 02 permissions, scope, states
create or replace function tests.test_cn_02_authorization_and_states()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb');
  t uuid := tests.tr_k(r, 'transit'); x uuid; e jsonb; v_u uuid; v_m uuid; v_w text; v_xb uuid;
begin
  perform tests.tr_stock_a(r);
  -- start
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, w));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.count')), 'a cashier cannot start a count');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, w));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of branch B cannot count a MAIN warehouse');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, t));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"transit"}]'::jsonb, 'the transit warehouse cannot be counted');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown warehouse: NOT_FOUND');
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = tests.tr_k(r, 'w2');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, tests.tr_k(r, 'w2')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"inactive"}]'::jsonb, 'an inactive warehouse: warehouse_id/inactive');
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = tests.tr_k(r, 'w2');

  x := tests.cn_start(r, 'km_u');
  v_w := tests.tr_written(c);
  -- record: permission and scope
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'record without inventory.count: INSUFFICIENT_PERMISSION');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'record from another branch: BRANCH_OUT_OF_SCOPE');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, gen_random_uuid(), jsonb_build_array(tests.cn_l(a, 1))));
  return next is(e ->> 'code', 'NOT_FOUND', 'record on an unknown count: NOT_FOUND');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 10.5)));

  -- post needs inventory.count.post
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a storekeeper cannot post (checked before the state)');
  return next is(e -> 'detail' ->> 'permission', 'inventory.count.post', '... the permission named');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'in_progress')), 'posting a count that is not submitted: DOCUMENT_NOT_DRAFT {status}');
  -- submit: permission, scope
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_count_submit(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'submit from another branch: BRANCH_OUT_OF_SCOPE');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_count_submit(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'submit without inventory.count: INSUFFICIENT_PERMISSION');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_submit(c, x);
  -- post: a manager restricted to branch B is out of scope of a MAIN warehouse
  perform tests.as_postgres();
  v_u := tests.create_user('mb.cn02@x.test'); v_m := tests.add_member(c, v_u, 'branch_manager', array['B']);
  perform tests.as_user(v_u);
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of branch B cannot post a count of a MAIN warehouse');
  return next is(tests.cn_status(x), 'submitted', '... still submitted');
  -- record after submit
  perform tests.as_user(v_u);
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1))));
  return next ok(e ->> 'code' in ('BRANCH_OUT_OF_SCOPE', 'INSUFFICIENT_PERMISSION'), 'the out-of-scope manager is refused by scope first');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1))));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'submitted')), 'record after submit: DOCUMENT_NOT_DRAFT {status: submitted}');
  e := tests.inv_err(format($q$select public.stock_count_submit(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'submitted', 'a second submit: DOCUMENT_NOT_DRAFT {status: submitted}');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.stock_count_post(c, x);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1))));
  return next is(e -> 'detail' ->> 'status', 'posted', 'record on a posted count: DOCUMENT_NOT_DRAFT {status: posted}');
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'posted', 'a posted count cannot be cancelled: DOCUMENT_NOT_DRAFT {status: posted}');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'posted', 'a second post: DOCUMENT_NOT_DRAFT {status: posted}');
  -- unknown count
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'post of an unknown count: NOT_FOUND');
  -- not a member of the company
  perform tests.as_postgres();
  perform tests.as_user(tests.create_user('stranger.cn02@x.test'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, w));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger: NOT_A_MEMBER');
  perform tests.as_anon();
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, w));
  return next is(e ->> 'code', 'permission denied for function stock_count_start', 'anon cannot execute it');
  return query select * from tests.stk_ties(c, 'authorization: ');
end $$;

-- ------------------------------------------------------------------ 03 scope, the snapshot, one open count per warehouse
create or replace function tests.test_cn_03_scope_snapshot_open_count()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn03@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  ci uuid := tests.tr_k(r, 'ci'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2');
  k1 uuid := gen_random_uuid(); k2 uuid := gen_random_uuid(); l1 uuid; l2 uuid; x uuid; x2 uuid; res jsonb; e jsonb;
begin
  l1 := tests.stk_batch(c, t, 'L1', tests.dd_today() + 90);
  l2 := tests.stk_batch(c, t, 'L2', tests.dd_today() - 1);
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w2', 'a', 3, 14.1);
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.tr_stock(r, 'w', 't', 8, 4.4444, l1);
  perform tests.tr_stock(r, 'w', 't', 5, 4.4444, l2);
  perform tests.as_postgres();
  insert into public.item_categories (id, company_id, parent_id, name_ar) values (k1, c, null, 'ك1');
  insert into public.item_categories (id, company_id, parent_id, name_ar) values (k2, c, k1, 'ك2');
  update public.items set category_id = k1 where id = a;
  update public.items set category_id = k2 where id = bi;

  -- full count: one line per (item, batch) with stock in THIS warehouse (A1 in W2 is not part of it)
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_start(c, w, '{}'::jsonb);
  x := (res ->> 'id')::uuid;
  return next is((res ->> 'lines')::int, 4, 'full count of W: 4 lines (A1, B1, T1/L1, T1/L2)');
  return next is((select scope from public.stock_counts where id = x), '{"kind":"all"}'::jsonb, 'the stored scope: all');
  return next is(tests.cn_line(x, a) ->> 'book_qty_at_start', '12.500000', 'A1 book 12.5 (the W2 stock is not W''s)');
  return next is(tests.cn_line(x, tests.tr_k(r, 't'), l2) ->> 'book_qty_at_start', '5.000000', 'the expired batch is on the sheet too');
  return next is(tests.cn_line(x, ci), null::jsonb, 'an item without stock is not on a full sheet');
  -- (fix round 1, I-1) an item of a warehouse is on at most ONE open count; the first offending item (lowest id) is named
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, w));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'item_in_open_count',
                   'item_id', (select i from unnest(array[a, bi, t]) i order by i limit 1))),
                 'a second count whose sheet holds an item already on an open count: scope/item_in_open_count {item_id} (the lowest id)');
  res := public.stock_count_start(c, w2, '{}'::jsonb);
  x2 := (res ->> 'id')::uuid;
  return next is(tests.cn_status(x2), 'in_progress', 'another warehouse can be counted at the same time');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 12.5)));
  perform public.stock_count_submit(c, x);
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('item_ids', jsonb_build_array(bi))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'item_in_open_count', 'item_id', bi)),
                 'a submitted count still holds its items');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('item_ids', jsonb_build_array(ci, a))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'item_in_open_count', 'item_id', a)),
                 '... also when only one named item is held');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.stock_count_cancel(c, x);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_cancel(c, x2);

  -- category scope: the category and its sub-categories
  x := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('category_id', k1));
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 2, 'category K1 (with K2 below it): A1 and B1');
  return next is((select scope from public.stock_counts where id = x), jsonb_build_object('kind', 'category', 'category_id', k1), 'the stored scope: category');
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, x);
  x := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('category_id', k2));
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 1, 'category K2: B1 only');
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, x);

  -- item_ids: named items are on the sheet even without stock; a tracked item gets a line per batch with stock
  x := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(a, ci, t)));
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 4, 'item_ids [A1, C1, T1]: A1, C1 (book 0), T1/L1, T1/L2');
  return next is(tests.cn_line(x, ci) ->> 'book_qty_at_start', '0.000000', '... C1 has book 0');
  return next is((select scope ->> 'kind' from public.stock_counts where id = x), 'items', 'the stored scope: items');
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, x);

  -- scope shape
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('category_id', k1, 'item_ids', jsonb_build_array(a))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"scope","code":"conflict"}]'::jsonb, 'category_id and item_ids together: scope/conflict');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, '{"item_ids":[]}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"item_ids","code":"invalid"}]'::jsonb, 'an empty item_ids: invalid');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('item_ids', jsonb_build_array(gen_random_uuid()))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"item_ids[0]","code":"not_found"}]'::jsonb, 'an unknown item: item_ids[0]/not_found');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('category_id', gen_random_uuid())));
  return next is(e -> 'detail' -> 'errors', '[{"field":"category_id","code":"not_found"}]'::jsonb, 'an unknown category: not_found');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, '{"bogus":1}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"scope.bogus","code":"unknown"}]'::jsonb, 'an unknown key: scope.bogus/unknown');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, '[]'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"scope","code":"invalid"}]'::jsonb, 'a non-object scope: scope/invalid');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, '{"item_ids":["x"]}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"item_ids[0]","code":"invalid"}]'::jsonb, 'a malformed item id: invalid');
  return next is((select count(*)::int from public.stock_counts where company_id = c and status = 'in_progress'), 0, 'every refused start left nothing open');
  return query select * from tests.stk_ties(c, 'scope: ');
end $$;

-- ------------------------------------------------------------------ 04 record: validation, cumulative, last value wins, lines created on the fly
create or replace function tests.test_cn_04_record()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn04@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci');
  t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); l1 uuid; l2 uuid; l3 uuid; l4 uuid; s uuid; x uuid; xs uuid; e jsonb; res jsonb; v_w text; i int;
  v_big jsonb := '[]'::jsonb;
begin
  l1 := tests.stk_batch(c, t, 'L1', tests.dd_today() + 90);
  l2 := tests.stk_batch(c, t, 'L2', tests.dd_today() - 1);
  l3 := tests.stk_batch(c, t, 'L3', tests.dd_today() + 30);
  l4 := tests.stk_batch(c, t, 'L4', tests.dd_today() + 30);
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 't', 8, 4.4444, l1);
  perform tests.tr_stock(r, 'w', 't', 5, 4.4444, l2);
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := (public.item_upsert(c, tests.inv_item('S1', p, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  x := tests.cn_start(r, 'km_u');
  v_w := tests.tr_written(c);
  perform tests.as_user(tests.tr_k(r, 'km_u'));

  -- validation (nothing is written by a refused payload)
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(t, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"BATCH_REQUIRED"}]'::jsonb, 'a tracked item without a batch: BATCH_REQUIRED');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1, l1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_tracked"}]'::jsonb, 'an untracked item with a batch: not_tracked');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(t, 1, gen_random_uuid()))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_found"}]'::jsonb, 'an unknown batch: not_found');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(jsonb_build_object('item_id', gen_random_uuid(), 'counted_qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"not_found"}]'::jsonb, 'an unknown item: not_found');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(s, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"not_stock"}]'::jsonb, 'a service item: not_stock');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(jsonb_build_object('item_id', a))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"counted_qty","code":"required"}]'::jsonb, 'counted_qty missing: required');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, -1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"counted_qty","code":"invalid"}]'::jsonb, 'a negative quantity: invalid');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(jsonb_build_object('item_id', a, 'counted_qty', '1.1234567'))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"counted_qty","code":"invalid"}]'::jsonb, 'seven decimals: invalid');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(jsonb_build_object('item_id', a, 'counted_qty', 'abc'))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"counted_qty","code":"invalid"}]'::jsonb, 'text: invalid');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(jsonb_build_object('item_id', a, 'counted_qty', 1, 'unit_id', p))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_id","code":"unknown"}]'::jsonb, 'a unit is not accepted: counted_qty is in the base unit');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, '[]'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'no lines: lines/invalid');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, '{"x":1}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'an object that is not {request_id, lines}: lines/invalid');
  for i in 1..501 loop v_big := v_big || jsonb_build_array(tests.cn_l(a, 1)); end loop;
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, v_big));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"too_many_lines","max":500}]'::jsonb, 'more than 500 lines: too_many_lines {max: 500}');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x,
         jsonb_build_array(tests.cn_l(a, 2), tests.cn_l(t, 1), jsonb_build_object('item_id', gen_random_uuid(), 'counted_qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"batch_id","code":"BATCH_REQUIRED"},{"line":3,"field":"item_id","code":"not_found"}]'::jsonb,
                 'every error is listed with its line');
  return next is(tests.tr_written(c), v_w, 'no refused payload wrote anything');
  return next ok((tests.cn_line(x, a) ->> 'counted_qty') is null, '... A1 still not counted');
  -- (fix round 1, M-2) the negative quantity inside a payload with other errors: every shape error is listed with its line
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x,
         jsonb_build_array(tests.cn_l(a, 2), tests.cn_l(a, -5), jsonb_build_object('counted_qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"counted_qty","code":"invalid"},{"line":3,"field":"item_id","code":"required"}]'::jsonb,
                 'a negative quantity next to other shape errors: counted_qty/invalid on its line');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 2), tests.cn_l(a, -5))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"counted_qty","code":"invalid"}]'::jsonb, '... and nothing of the valid line is recorded');
  return next is(tests.tr_written(c), v_w, '... nothing written');

  -- cumulative, the last value wins (also inside one payload); a number as a string is accepted
  res := public.stock_count_record(c, x, jsonb_build_array(tests.cn_l(a, 12), tests.cn_l(t, 7, l1)));
  return next is((res ->> 'recorded')::int, 2, 'two lines recorded');
  res := public.stock_count_record(c, x, jsonb_build_array(tests.cn_l(a, 12.25)));
  return next is(tests.cn_line(x, a) ->> 'counted_qty', '12.250000', 'a later call overwrites: 12.25');
  return next is(tests.cn_line(x, t, l1) ->> 'counted_qty', '7.000000', '... a line not mentioned again keeps its value (cumulative)');
  res := public.stock_count_record(c, x, jsonb_build_array(tests.cn_l(a, 3), jsonb_build_object('item_id', a, 'counted_qty', '4.5')));
  return next is(tests.cn_line(x, a) ->> 'counted_qty', '4.500000', 'inside one payload the last value wins');
  return next ok((tests.cn_line(x, a) ->> 'counted_by') is not null and (tests.cn_line(x, a) ->> 'counted_at') is not null, 'counted_by and counted_at are set');
  return next is((res ->> 'lines_counted')::int, 2, 'the result says how many lines are counted so far (2 of 3)');
  return next is((res ->> 'lines_total')::int, 3, '... and how many lines the sheet has');
  -- a quantity of zero is a count of zero (not "not counted")
  perform public.stock_count_record(c, x, jsonb_build_array(tests.cn_l(t, 0, l2)));
  return next is(tests.cn_line(x, t, l2) ->> 'counted_qty', '0.000000', 'zero is recorded as counted zero');

  -- lines created on the fly: C1 had no stock at the start; the receipt after the start is a move after the start
  return next is(tests.cn_line(x, ci), null::jsonb, 'C1 has no line');
  perform tests.tr_stock(r, 'w', 'ci', 4, 3.3333);
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(ci, 4)));
  return next is(tests.cn_line(x, ci) ->> 'book_qty_at_start', '0.000000', 'a new line: the book quantity at the start is 0 (the receipt came after)');
  return next is(tests.cn_line(x, ci) ->> 'counted_qty', '4.000000', '... counted 4');
  perform tests.as_postgres();
  return next is((select count(distinct line_no)::int = count(*)::int and min(line_no) = 1 and max(line_no) = 4 from public.stock_count_lines where count_id = x), true,
                 'line numbers stay unique and consecutive (4 lines)');
  -- a batch that exists but never held stock: found stock, book 0
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_record(c, x, jsonb_build_array(tests.cn_l(t, 3, l4)));
  return next is(tests.cn_line(x, t, l4) ->> 'book_qty_at_start', '0.000000', 'a batch with no stock: a new line with book 0');
  -- the same batch of ANOTHER item is not a batch of this one
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1, l4))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_tracked"}]'::jsonb, 'a batch id on an untracked item');

  -- out of scope: a count of named items only
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, x);
  xs := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(a)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, xs, jsonb_build_array(tests.cn_l(t, 1, l1))));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'item_id', 'code', 'out_of_scope')))),
                 'an item outside the scope: VALIDATION_FAILED {item_id, out_of_scope}');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, xs, jsonb_build_array(tests.cn_l(a, 2), tests.cn_l(ci, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"item_id","code":"out_of_scope"}]'::jsonb, '... and the in-scope lines of the same payload are not recorded either');
  return next ok((tests.cn_line(xs, a) ->> 'counted_qty') is null, 'nothing of the refused payload was recorded');
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, xs);
  -- a submit needs something counted
  x := tests.cn_start(r, 'km_u');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_submit(%L, %L)$q$, c, x));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"nothing_counted"}]'::jsonb, 'submitting a sheet with nothing counted: lines/nothing_counted');
  return next is(tests.cn_status(x), 'in_progress', '... still in progress');
end $$;

-- ------------------------------------------------------------------ 05 post: gains, losses, not counted, unchanged, negative book, zero cost, batches
create or replace function tests.test_cn_05_post_semantics()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn05@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  ci uuid := tests.tr_k(r, 'ci'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); z uuid; n uuid; l1 uuid; l2 uuid; l3 uuid; x uuid; res jsonb; v_e uuid; v_w text;
begin
  l1 := tests.stk_batch(c, t, 'L1', tests.dd_today() + 90);
  l2 := tests.stk_batch(c, t, 'L2', tests.dd_today() - 1);
  l3 := tests.stk_batch(c, t, 'L3', tests.dd_today() + 30);
  z := tests.stk_item(c, tests.tr_k(r, 'user'), p, 'Z1');
  n := tests.stk_item(c, tests.tr_k(r, 'user'), p, 'N1');
  perform tests.tr_stock_a(r);                                    -- A1: Q 12.5, V 197.10, A 15.768
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);               -- B1: 30 x 2.0333 = 61.00
  perform tests.tr_stock(r, 'w', 'bi', 18.5, 2.7777);             -- + 51.39 = 112.39, Q 48.5, A 2.3173195876
  perform tests.tr_stock(r, 'w', 'ci', 3, 3.3333);                -- C1: Q 3, V 10.00
  perform tests.tr_stock(r, 'w', 't', 8, 4.4444, l1);             -- T1: L1 8 (35.56)
  perform tests.tr_stock(r, 'w', 't', 5, 4.4444, l2);             -- L2 5 (22.22) expired yesterday
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, z, 5, null); -- Z1: 5 pieces, no cost known (average 0)
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, n, 2, 5.5555);
  perform tests.cn_sale(r, 'w', n, 5);                            -- N1 sold below zero: Q -3, V -16.67, A 5.5555
  return next is(tests.tr_bal(c, w, n), -3::numeric, 'setup: N1 has a negative book balance (-3)');

  x := tests.cn_start(r, 'km_u');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 7, 'the sheet: A1, B1, C1, Z1, N1, T1/L1, T1/L2');
  return next is(tests.cn_line(x, n) ->> 'book_qty_at_start', '-3.000000', '... N1 with its negative book -3');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 11.25), tests.cn_l(bi, 50.75), tests.cn_l(ci, 3), tests.cn_l(z, 7), tests.cn_l(n, 0),
                                                       tests.cn_l(t, 9, l1), tests.cn_l(t, 2, l3)));
  v_w := tests.tr_written(c);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_submit(c, x);
  return next is((res ->> 'counted')::int, 7, 'submit: 7 lines counted');
  return next is((res ->> 'not_counted')::int, 1, '... 1 not counted (T1/L2, the expired batch)');
  return next is((res ->> 'lines_total')::int, 8, '... of 8 lines (L3 was added while counting)');

  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(res ->> 'status', 'posted', 'posted');
  return next is((res ->> 'lines_total')::int, 8, 'the result says how many lines the count had (8)');
  return next is((res ->> 'counted')::int, 7, '... counted (7)');
  return next is((res ->> 'not_counted')::int, 1, '... not counted, skipped (1)');
  return next is((res ->> 'unchanged')::int, 1, '... unchanged (C1: counted = book)');
  return next is((res ->> 'adjusted')::int, 6, '... adjusted (A1, B1, Z1, N1, T1/L1, T1/L3)');
  return next is(tests.cn_codes(res), 'ZERO_COST', 'the only warning: ZERO_COST (Z1 has no cost yet)');
  return next is((select wn ->> 'line' from jsonb_array_elements(res -> 'warnings') wn limit 1), (tests.cn_line(x, z) ->> 'line_no'), '... naming the line of Z1');
  return next is(tests.tr_bal(c, w, a), 11.25::numeric, 'A1: counted 11.25 (loss 1.25)');
  return next is(tests.tr_bal(c, w, bi), 50.75::numeric, 'B1: counted 50.75 (gain 2.25)');
  return next is(tests.tr_bal(c, w, ci), 3::numeric, 'C1: unchanged');
  return next is(tests.tr_bal(c, w, z), 7::numeric, 'Z1: counted 7 (gain 2 at cost 0)');
  return next is(tests.tr_bal(c, w, n), 0::numeric, 'N1: the negative book -3 and counted 0: a gain of 3, the balance is 0');
  return next is(tests.tr_bal(c, w, t, l1), 9::numeric, 'T1/L1: counted 9');
  return next is(tests.tr_bal(c, w, t, l2), 5::numeric, 'T1/L2: not counted, untouched (no difference, not "counted zero")');
  return next is(tests.tr_bal(c, w, t, l3), 2::numeric, 'T1/L3: a batch not in the book, found 2: a gain');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_moves where source_type = 'stock_count' and source_id = x), 6, 'six moves (none for C1 and none for the line not counted)');
  return next is((select count(*)::int from public.stock_moves where source_type = 'stock_count' and source_id = x and move_type <> 'count_adjust'), 0, '... all count_adjust');
  v_e := tests.cn_entry(c, x);
  return next ok(v_e is not null, 'one entry for the count');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_count' and source_id = x), 1, '... exactly one');
  return next is((res ->> 'entry_id')::uuid, v_e, '... named in the result');
  return next is(tests.cn_entry_lines(v_e), '1141:D:35.21 1141:C:19.71 5114:D:19.71 5114:C:35.21',
                 'the entry (aggregated, R35): one pair for the losses (Dr 5114 / Cr 1141 19.71) and one for the gains (4.44 + 5.21 + 8.89 + 16.67 = 35.21, Dr 1141 / Cr 5114); Z1 (cost 0) posts nothing');
  return next is((select stock_value_base from public.item_costs where item_id = z), 0::numeric, 'Z1 stays at value 0');
  return next is((select stock_value_base from public.item_costs where item_id = n), 0::numeric, 'N1: value 0 at quantity 0');
  return next is(tests.cn_line(x, t, l2) ->> 'diff_qty', null, 'the line not counted has no difference');
  return next is(tests.cn_line(x, ci) ->> 'diff_qty', '0.000000', 'an unchanged line has difference 0');
  return next is(tests.cn_line(x, z) ->> 'moves_after_qty', '0.000000', 'moves after the start: 0 on a quiet line');
  return query select * from tests.stk_ties(c, 'post: ');

  -- the expired batch: counting it is allowed, no EXPIRED_BATCH warning (the rule is for sales and transfers)
  x := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(t)));
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(t, 4, l2)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(tests.cn_codes(res), '', 'counting an expired batch: no warning');
  return next is(tests.tr_bal(c, w, t, l2), 4::numeric, '... 5 -> 4');
  return next is((res ->> 'not_counted')::int, 2, '... L1 and L3 of the sheet were not counted this time (skipped)');
  return next is(tests.tr_bal(c, w, t, l1), 9::numeric, '... and are untouched');
  return query select * from tests.stk_ties(c, 'expired batch: ');

  -- everything matches: posted, nothing moves, no entry
  x := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(ci)));
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(ci, 3)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  v_w := tests.tr_written(c);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(res ->> 'status', 'posted', 'a count without differences posts');
  return next is((res ->> 'adjusted')::int, 0, '... nothing adjusted');
  return next is(res -> 'entry_id', 'null'::jsonb, '... no entry');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_moves where source_type = 'stock_count' and source_id = x), 0, '... no move');
  return query select * from tests.stk_ties(c, 'no differences: ');
end $$;

-- ------------------------------------------------------------------ 06 the formula: moves after started_at up to the counting of the line (this warehouse only), computed at posting
create or replace function tests.test_cn_06_moves_after_the_start()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn06@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2');
  t uuid := tests.tr_k(r, 'transit'); m uuid := tests.tr_k(r, 'main'); x uuid; res jsonb; v_r jsonb; e jsonb;
begin
  perform tests.dd_noon(c);
  perform tests.tr_stock_a(r);                              -- W: 12.5
  perform tests.tr_stock(r, 'w2', 'a', 3, 14.1);            -- W2: 3
  x := tests.cn_start(r, 'km_u');
  return next is(tests.cn_line(x, a) ->> 'book_qty_at_start', '12.500000', 'book 12.5 at the start');
  perform tests.cn_sale(r, 'w', a, 2.5);                    -- -2.5 in W
  perform tests.tr_stock(r, 'w', 'a', 4, 17.5);             -- +4 in W
  perform tests.cn_sale(r, 'w2', a, 1);                     -- another warehouse: not part of this count
  perform tests.stk_move(c, m, t, a, null, 1, null, 'transfer_in');   -- the transit warehouse: not part of this count either
  v_r := tests.stk_move(c, m, w, a, null, -0.25, null, 'sale', now() - interval '3 days');   -- back-dated: dated before the start, CREATED after it
  perform tests.stk_post(c, m, v_r, 'cogs');
  return next is(tests.tr_bal(c, w, a), 13.75::numeric, 'W holds 13.75 (12.5 - 2.5 + 4 - 0.25)');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 14.5)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.cn_sale(r, 'w', a, 1);                      -- a sale AFTER the counting: it leaves the balance, the difference does not see it (T014)
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(res -> 'lines' -> 0 ->> 'book_qty', '12.500000', 'the line in the result: book 12.5');
  return next is(res -> 'lines' -> 0 ->> 'moves_after_qty', '1.250000', 'moves up to the counting: -2.5 + 4 - 0.25 = 1.25, without the later sale of 1 (this warehouse, any move date, not the transit or W2 moves)');
  return next is(res -> 'lines' -> 0 ->> 'counted_qty', '14.500000', '... counted 14.5');
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '0.750000', '... the difference 14.5 - (12.5 + 1.25) = +0.75');
  return next is(tests.tr_bal(c, w, a), 13.5::numeric, 'the balance is the counted quantity less what was sold after it: 14.5 - 1');
  return next is(tests.tr_bal(c, w2, a), 2::numeric, 'W2 untouched by the count');
  return query select * from tests.stk_ties(c, 'formula: ');

  -- allow_negative_stock = false does not stop a count that lowers the balance to the counted quantity
  perform tests.stk_neg_off(c);
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 3)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(tests.tr_bal(c, w, a), 3::numeric, 'allow_negative_stock = false: the count still posts (a loss of 10.5)');
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '-10.500000', '... difference -10.5');
  -- ... and the sale of the whole stock during a count: the count then finds the difference against the real balance
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_sale(r, 'w', a, 3);
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 1)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '1.000000', 'sold 3 of 3 during the count, found 1: +1 (1 - (3 - 3))');
  return next is(tests.tr_bal(c, w, a), 1::numeric, '... balance 1');
  return query select * from tests.stk_ties(c, 'formula strict: ');
end $$;

-- ------------------------------------------------------------------ 07 cost confidentiality
create or replace function tests.test_cn_07_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  x uuid; res jsonb; v_all text; v_n int; v_e uuid;
begin
  perform tests.tr_stock_a(r);
  -- a storekeeper (no inventory.cost.view) counts by quantity
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_start(c, w, '{}'::jsonb);
  x := (res ->> 'id')::uuid;
  v_all := res::text;
  v_all := v_all || public.stock_count_record(c, x, jsonb_build_array(tests.cn_l(a, 10)))::text;
  v_all := v_all || public.stock_count_submit(c, x)::text;
  -- a manager WITHOUT the permission posts (the permission revoked from the role)
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  v_all := v_all || res::text;
  return next is(res ->> 'status', 'posted', 'a poster without inventory.cost.view posts');
  return next ok(v_all !~ '39\.42|15\.768|197\.1|157\.68|157\.7|12\.3456|20\.1234', 'no cost figure in any result (start, record, submit, post)');
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '-2.500000', '... the quantity difference is there (-2.5)');
  return next ok(res ? 'entry_id', '... and the entry id (not a figure)');
  -- reads
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_counts where id = x), 1, 'the storekeeper reads the count');
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 1, '... and its lines (quantities)');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_count'), 0, 'the count entry is restricted: not readable without inventory.cost.view');
  return next is((select count(*)::int from public.stock_move_costs where move_id in (select id from public.stock_moves where source_type = 'stock_count')), 0, 'the cost rows of the count moves are not readable either');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_count'), 0, 'a manager without the permission does not read it');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_count'), 1, 'the owner (with the permission) reads the entry');
  v_e := tests.cn_entry(c, x);
  return next is(tests.ib_lines(v_e), '5114:D:39.42:MAIN 1141:C:39.42:MAIN', '... a loss of 2.5 x 15.768 = 39.42 (Dr 5114 / Cr 1141)');
  -- no cost column in the count tables
  perform tests.as_postgres();
  return next is((select coalesce(string_agg(table_name || '.' || column_name, ', '), '') from information_schema.columns
                   where table_schema = 'public' and table_name in ('stock_counts', 'stock_count_lines', 'stock_count_record_requests')
                     and column_name ~ 'cost|amount|value|price|rounding'), '', 'no cost-bearing column in stock_counts, stock_count_lines or stock_count_record_requests');
  -- audit: no amount
  return next ok((select coalesce(string_agg(coalesce(new_data::text, '') || coalesce(old_data::text, ''), ''), '') from audit.log
                   where company_id = c and (action like 'stock_count%' or table_name in ('stock_counts', 'stock_count_lines', 'stock_count_record_requests'))) !~ '39\.42|15\.768|197\.1',
                 'no audit row of the count documents or events holds an amount');
  return query select * from tests.stk_ties(c, 'confidentiality: ');
end $$;

-- ------------------------------------------------------------------ 08 a closed fiscal period refuses the post, nothing is written
create or replace function tests.test_cn_08_period_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); x uuid; x2 uuid; e jsonb; v_w text;
  v_today date := tests.jv_today();
begin
  perform tests.tr_stock_a(r);
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date <= v_today and end_date >= v_today;
  v_w := tests.tr_written(c);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_today)), 'the period of today is closed: PERIOD_CLOSED for that date');
  return next is(tests.tr_written(c), v_w, '... nothing written (no move, no balance, no entry, no audit)');
  return next is(tests.cn_status(x), 'submitted', '... the count is still submitted');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, '... the balance is untouched');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.stock_count_cancel(c, x);
  return next is(tests.cn_status(x), 'cancelled', 'a count can be cancelled in a closed period (nothing is posted by a cancel)');
  -- a count with no differences also needs the period open
  x2 := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x2, jsonb_build_array(tests.cn_l(a, 12.5)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x2);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x2));
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a count without differences in a closed period: PERIOD_CLOSED too');
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'open', closed_at = null where company_id = c and status = 'closed';
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(public.stock_count_post(c, x2) ->> 'status', 'posted', 'reopened: the post goes through');
  return query select * from tests.stk_ties(c, 'period: ');
end $$;

-- ------------------------------------------------------------------ 09 double calls and request_id
create or replace function tests.test_cn_09_double_calls_and_request_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2');
  x uuid; x2 uuid; res jsonb; res2 jsonb; e jsonb; v_w text; v_req uuid := gen_random_uuid(); v_req2 uuid := gen_random_uuid(); v_e uuid;
begin
  perform tests.tr_stock_a(r);
  -- start with a request_id
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_start(c, w, jsonb_build_object('request_id', v_req));
  x := (res ->> 'id')::uuid;
  v_w := tests.tr_written(c);
  res2 := public.stock_count_start(c, w, jsonb_build_object('request_id', v_req));
  return next is(res2 ->> 'id', res ->> 'id', 'the same request_id and scope: the same count (although the warehouse holds an open count)');
  return next is((res2 ->> 'replayed')::boolean, true, '... replayed: true');
  return next is(tests.tr_written(c), v_w, '... nothing written, not even audit');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('request_id', v_req, 'item_ids', jsonb_build_array(a))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id with another scope: request_id/conflict');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w2, jsonb_build_object('request_id', v_req)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, '... or for another warehouse');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('request_id', v_req)));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'another user''s request_id: DUPLICATE {field: request_id}');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('request_id', v_req)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a user out of the branch gets BRANCH_OUT_OF_SCOPE (before DUPLICATE and the replay)');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, '{"request_id":"nope"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"invalid"}]'::jsonb, 'a malformed request_id: invalid');

  -- record with a request_id
  res := public.stock_count_record(c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 5))));
  v_w := tests.tr_written(c);
  res2 := public.stock_count_record(c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 5))));
  return next is((res2 ->> 'replayed')::boolean, true, 'record: the same request_id by the same user replays');
  return next is(res2 - 'replayed', res, '... the same result');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  -- another device records a newer value; the old request is retried: it must not overwrite it
  perform tests.cn_rec(r, 'mgr_u', x, jsonb_build_array(tests.cn_l(a, 7)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res2 := public.stock_count_record(c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 5))));
  return next is(tests.cn_line(x, a) ->> 'counted_qty', '7.000000', 'a retried request does not overwrite a newer value (7 stays)');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 6)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id with other lines: conflict');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 5)))));
  return next is(e ->> 'code', 'DUPLICATE', 'another user with the request_id: DUPLICATE');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 5)))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a user out of the branch: BRANCH_OUT_OF_SCOPE before DUPLICATE');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  x2 := tests.cn_start(r, 'km_u', 'w2');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x2, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.cn_l(a, 5)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the request_id of another count: conflict');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_object('request_id', v_req2, 'bogus', 1, 'lines', jsonb_build_array(tests.cn_l(a, 5)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"bogus","code":"unknown"}]'::jsonb, 'an unknown key in the object form');
  perform public.stock_count_cancel(c, x2);

  -- submit, post, cancel twice: each acts once
  perform public.stock_count_submit(c, x);
  v_w := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_count_submit(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'submit, second call: DOCUMENT_NOT_DRAFT');
  return next is(tests.tr_written(c), v_w, '... nothing written by the second call');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  v_w := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'post, second call: DOCUMENT_NOT_DRAFT {status: posted}');
  return next is(tests.tr_written(c), v_w, '... nothing written by the second call (it never posts twice)');
  return next is((select count(*)::int from public.stock_moves where source_type = 'stock_count' and source_id = x), 1, 'one count_adjust move');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_count' and source_id = x), 1, 'one entry');
  return next is(tests.tr_bal(c, w, a), 7::numeric, 'balance 7: counted 7');
  -- a replay of start after the count was posted returns the stored count, it opens nothing
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res2 := public.stock_count_start(c, w, jsonb_build_object('request_id', v_req));
  return next is(res2 ->> 'id', x::text, 'start replayed after the post: the same count');
  return next is(res2 ->> 'status', 'posted', '... with its current status');
  return next is((select count(*)::int from public.stock_counts where company_id = c and status in ('in_progress', 'submitted')), 0, '... and no new count is open');
  return query select * from tests.stk_ties(c, 'double calls: ');
end $$;

-- ------------------------------------------------------------------ 10 cancel
create or replace function tests.test_cn_10_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); x uuid; x2 uuid; e jsonb; res jsonb; v_w text;
begin
  perform tests.tr_stock_a(r);
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 9)));
  v_w := tests.tr_written(c);
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot cancel a count');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of branch B cannot cancel a MAIN count');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L, %L)$q$, c, x, repeat('x', 401)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a reason of more than 400 characters: invalid');
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown count: NOT_FOUND');
  res := public.stock_count_cancel(c, x, '  أُلغي لخطأ في الورقة  ');
  return next is(res ->> 'status', 'cancelled', 'cancel (the storekeeper who counts may cancel): cancelled');
  perform tests.as_postgres();
  return next is((select cancel_reason from public.stock_counts where id = x), 'أُلغي لخطأ في الورقة', '... the reason is kept, trimmed');
  return next ok((select cancelled_at is not null and cancelled_by is not null from public.stock_counts where id = x), '... who and when');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, 'a cancel moves nothing');
  return next is((select count(*)::int from public.stock_moves where source_type = 'stock_count' and source_id = x), 0, '... no move');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_count' and source_id = x), 0, '... no entry');
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 1, 'the lines stay as a record');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, x));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'cancelled')), 'a second cancel: DOCUMENT_NOT_DRAFT {status: cancelled}');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.cn_l(a, 1))));
  return next is(e -> 'detail' ->> 'status', 'cancelled', 'record on a cancelled count: DOCUMENT_NOT_DRAFT');
  e := tests.inv_err(format($q$select public.stock_count_submit(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'cancelled', 'submit on a cancelled count: DOCUMENT_NOT_DRAFT');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_count_post(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'cancelled', 'post on a cancelled count: DOCUMENT_NOT_DRAFT');
  -- the warehouse is free again; a submitted count can be cancelled too
  x2 := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x2, jsonb_build_array(tests.cn_l(a, 9)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x2);
  v_w := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, x2));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '(fix round 1, M-4) the storekeeper cannot cancel a count that is waiting for review (submitted)');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(tests.cn_status(x2), 'submitted', '... it is still submitted (the refused cancel was rolled back)');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_cancel(c, x2);
  return next is(res ->> 'status', 'cancelled', 'a submitted count can be cancelled by a member with inventory.count.post');
  perform tests.as_postgres();
  return next ok((select cancel_reason is null from public.stock_counts where id = x2), '... the reason is optional');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, '... and moves nothing');
  return query select * from tests.stk_ties(c, 'cancel: ');
end $$;

-- ------------------------------------------------------------------ 11 audit, schema, RLS
create or replace function tests.test_cn_11_audit_schema_rls()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); x uuid; x2 uuid; e jsonb;
  v_ev text;
begin
  perform tests.tr_stock_a(r);
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u')); perform public.stock_count_post(c, x);
  perform tests.as_postgres();
  return next is((select string_agg(action, ',' order by occurred_at, id) from audit.log where company_id = c and action like 'stock_count%' and record_id = x),
                 'stock_count_start,stock_count_record,stock_count_submit,stock_count_post', 'one audit event per step, in order');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_counts' and record_id = x) >= 3, 'the table trigger audits the count document');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_count_lines') >= 2, '... and its lines');
  return next is((select new_data ->> 'adjusted' from audit.log where company_id = c and action = 'stock_count_post' and record_id = x), '1', 'the post event: the number of lines adjusted');
  return next ok((select new_data ? 'entry_id' from audit.log where company_id = c and action = 'stock_count_post' and record_id = x), '... and the entry id');
  return next is((select document_number from audit.log where company_id = c and action = 'stock_count_post' and record_id = x), (select number from public.stock_counts where id = x), '... under the document number');

  -- RLS: forced; select only; the policy follows the branch
  return next is((select string_agg(relname || ':' || relrowsecurity::text || ':' || relforcerowsecurity::text, ',' order by relname collate "C") from pg_class
                   where relnamespace = 'public'::regnamespace and relname in ('stock_counts', 'stock_count_lines', 'stock_count_record_requests', 'stock_count_open_items')),
                 'stock_count_lines:true:true,stock_count_open_items:true:true,stock_count_record_requests:true:true,stock_counts:true:true', 'RLS enabled and forced on the four tables');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_counts), 0, 'the storekeeper of branch B does not read a MAIN count');
  return next is((select count(*)::int from public.stock_count_lines), 0, '... nor its lines');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_counts where id = x), 1, 'the storekeeper of MAIN reads it');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_counts (company_id, number, warehouse_id, branch_id, scope, status, started_at) values (%L, 'X', %L, %L, '{}', 'in_progress', now())$q$, c, w, tests.tr_k(r, 'main'))) ~ '^42501',
                 'an API role cannot insert a count');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_counts set status = 'posted' where id = %L$q$, x)) ~ '^42501', '... nor update one');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_count_lines set counted_qty = 1 where count_id = %L$q$, x)) ~ '^42501', '... nor a line');
  return next ok(tests.cn_sqlerr(format($q$delete from public.stock_count_lines where count_id = %L$q$, x)) ~ '^42501', '... nor delete a line');
  -- the database guarantees: one open count per warehouse, one line per (item, batch), a counted quantity >= 0
  perform tests.as_postgres();
  x2 := gen_random_uuid();
  insert into public.stock_counts (id, company_id, number, warehouse_id, branch_id, scope, status, started_at)
    values (x2, c, 'T-1', w, tests.tr_k(r, 'main'), '{"kind":"all"}', 'in_progress', now());
  insert into public.stock_count_open_items (company_id, warehouse_id, item_id, count_id) values (c, w, a, x2);
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_count_open_items (company_id, warehouse_id, item_id, count_id) values (%L, %L, %L, %L)$q$, c, w, a, x2)) ~ 'duplicate key|unique',
                 '(fix round 1, I-1) an item of a warehouse on two open counts is impossible at the database level (primary key of the open items)');
  insert into public.stock_count_lines (company_id, count_id, line_no, item_id, book_qty_at_start) values (c, x2, 1, a, 5);
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_count_lines (company_id, count_id, line_no, item_id, book_qty_at_start) values (%L, %L, 2, %L, 5)$q$, c, x2, a)) ~ 'duplicate key|unique',
                 'one line per (item, batch)');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_count_lines (company_id, count_id, line_no, item_id, book_qty_at_start, counted_qty) values (%L, %L, 3, %L, 5, -1)$q$, c, x2, tests.tr_k(r, 'bi'))) ~ 'check',
                 'a negative counted quantity is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_counts set status = 'posted' where id = %L$q$, x2)) ~ 'check', 'a posted count must have posted_at (check)');
end $$;

-- ================================================================== fix round 1 (rulings R35, controller review of Task 6)
-- C-1: the entry of a count is AGGREGATED: per branch at most one Dr/Cr pair for the total of the gains and one for the total of the losses, each
-- amount = the exact sum of the engine's cost_amounts; so a count of 2000 valued differences posts (post_journal refuses more than 1000 lines).
-- A count is on ONE warehouse and a warehouse belongs to ONE branch: a count cannot span branches (two branches = two counts = two entries).
-- I-1: no (warehouse, item) on two open counts (in_progress or submitted): item_in_open_count {item_id}; a sheet over 2000 lines is refused first.

-- n stocked items of a warehouse (bulk, no RPC per item): 10 each at a non round cost through the engine, and ONE document entry for the
-- engine's exact amounts. Returns the item ids in code order.
create or replace function tests.cn_bulk(r jsonb, p_wh text, p_prefix text, p_n int)
returns uuid[] language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, p_wh); p uuid := tests.tr_k(r, 'piece');
  v_b uuid; v_ids uuid[]; v_i uuid; n int := 0; v_mv jsonb; v_sum numeric := 0;
begin
  perform tests.as_postgres();
  select branch_id into v_b from public.warehouses where id = w;
  insert into public.items (company_id, code, name_ar, base_unit_id) select c, p_prefix || g, p_prefix || g, p from generate_series(1, p_n) g;
  insert into public.item_units (company_id, item_id, unit_id, factor) select c, i.id, p, 1 from public.items i where i.company_id = c and i.code ~ ('^' || p_prefix || '[0-9]+$');
  select array_agg(i.id order by substring(i.code from char_length(p_prefix) + 1)::int) into v_ids from public.items i where i.company_id = c and i.code ~ ('^' || p_prefix || '[0-9]+$');
  foreach v_i in array v_ids loop
    n := n + 1;
    v_mv := private.apply_stock_move(c, v_b, w, v_i, null, 10, 1 + (n % 7) * 0.3333 + n * 0.0001, 'purchase_receipt', 'test_doc', gen_random_uuid(), null, now(), null);
    v_sum := v_sum + (v_mv ->> 'cost_amount')::numeric;
  end loop;
  perform private.post_journal(c, v_b, tests.jv_today(), 'test_doc', gen_random_uuid(), 'bulk receipt',
    jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', v_sum), jsonb_build_object('account_key', 'opening_balance', 'credit', v_sum)));
  return v_ids;
end $$;

-- record the counted quantities of the items (index g: 1 -> gain, 2 -> loss, 0 -> counted zero: every difference is non zero) in calls of 500 lines
create or replace function tests.cn_record_all(r jsonb, p_count uuid, p_ids uuid[])
returns void language plpgsql as $$
declare v_from int := 1; v_to int;
begin
  while v_from <= cardinality(p_ids) loop
    v_to := least(v_from + 499, cardinality(p_ids));
    perform tests.cn_rec(r, 'km_u', p_count, (select jsonb_agg(tests.cn_l(p_ids[g], case g % 3 when 1 then 10 + (g % 5) + 1 when 2 then 10 - (g % 9) - 1 else 0 end) order by g)
                                               from generate_series(v_from, v_to) g));
    v_from := v_to + 1;
  end loop;
end $$;

-- the money of a posted count: the engine's cost_amounts of its moves (gains, losses) against the lines of its entry
create or replace function tests.cn_money(p_company uuid, p_count uuid)
returns jsonb language plpgsql as $$
declare v_e uuid := tests.cn_entry(p_company, p_count);
begin
  perform tests.as_postgres();
  return jsonb_build_object(
    'gains', (select coalesce(sum(k.cost_amount) filter (where k.cost_amount > 0), 0) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_type = 'stock_count' and m.source_id = p_count),
    'losses', (select coalesce(- sum(k.cost_amount) filter (where k.cost_amount < 0), 0) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_type = 'stock_count' and m.source_id = p_count),
    'inv_d', (select coalesce(sum(l.debit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory'),
    'inv_c', (select coalesce(sum(l.credit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory'),
    'adj_d', (select coalesce(sum(l.debit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory_adjust'),
    'adj_c', (select coalesce(sum(l.credit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory_adjust'),
    'lines', (select count(*) from public.journal_lines l where l.entry_id = v_e),
    'branches', (select count(distinct l.branch_id) from public.journal_lines l where l.entry_id = v_e));
end $$;

-- ------------------------------------------------------------------ 12 C-1: the aggregated entry (600 valued differences; mixed gains and losses; the other branch)
create or replace function tests.test_cn_12_aggregated_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn12@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb');
  v_ids uuid[]; x uuid; res jsonb; m jsonb; v_t0 timestamptz; v_e uuid; v_ib uuid[]; xb uuid;
begin
  v_ids := tests.cn_bulk(r, 'w', 'BG', 600);
  x := tests.cn_start(r, 'km_u', 'w');
  perform tests.cn_record_all(r, x, v_ids);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_submit(c, x);
  return next is((res ->> 'counted')::int, 600, 'a sheet of 600 lines, all counted');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v_t0 := clock_timestamp();
  res := public.stock_count_post(c, x);
  return next ok(clock_timestamp() - v_t0 < interval '8 seconds', '600 valued differences post as authenticated within the 8 s limit');
  return next is((res ->> 'adjusted')::int, 600, '... all 600 differences adjusted');
  return next is(jsonb_array_length(res -> 'lines'), 600, '... the result lists the 600 adjusted lines (quantities)');
  m := tests.cn_money(c, x);
  return next is((m ->> 'lines')::int, 4, 'the entry has four lines: one pair of gains and one pair of losses (not one pair per difference)');
  return next is((m ->> 'branches')::int, 1, '... on one branch');
  return next ok((m ->> 'gains')::numeric > 0 and (m ->> 'losses')::numeric > 0, '... with gains and losses both valued');
  return next is((m ->> 'inv_d')::numeric, (m ->> 'gains')::numeric, 'Dr inventory = the sum of the gains'' cost_amounts, to the cent');
  return next is((m ->> 'adj_c')::numeric, (m ->> 'gains')::numeric, 'Cr inventory_adjust = the same');
  return next is((m ->> 'adj_d')::numeric, (m ->> 'losses')::numeric, 'Dr inventory_adjust = the sum of the losses'' cost_amounts, to the cent');
  return next is((m ->> 'inv_c')::numeric, (m ->> 'losses')::numeric, 'Cr inventory = the same');
  return next is(tests.ib_lines(tests.cn_entry(c, x), true), '', '(no inter-branch lines)');
  return next is((select count(*)::int from public.stock_moves where source_type = 'stock_count' and source_id = x), 600, 'the per-item detail stays in the stock moves: 600 count_adjust moves');
  return next is((select count(*)::int from public.stock_count_lines where count_id = x and diff_qty is not null), 600, '... and in the count lines (diff_qty)');
  return query select * from tests.stk_ties(c, '600 differences: ');

  -- a count is on one warehouse and a warehouse belongs to one branch: the other branch's count posts its own entry on that branch
  v_ib := tests.cn_bulk(r, 'wb', 'BH', 4);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  xb := (public.stock_count_start(c, wb, '{}'::jsonb) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_count_record(c, xb, jsonb_build_array(tests.cn_l(v_ib[1], 14), tests.cn_l(v_ib[2], 3), tests.cn_l(v_ib[3], 11), tests.cn_l(v_ib[4], 0)));
  perform public.stock_count_submit(c, xb);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, xb);
  m := tests.cn_money(c, xb);
  return next is((m ->> 'lines')::int, 4, 'two gains and two losses in branch B: still four lines');
  return next is((m ->> 'branches')::int, 1, '... all on branch B');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_lines l where l.entry_id = tests.cn_entry(c, xb) and l.branch_id = tests.tr_k(r, 'b')), 4, '... (not on MAIN)');
  return next is((m ->> 'inv_d')::numeric, (m ->> 'gains')::numeric, 'branch B: Dr inventory = the gains');
  return next is((m ->> 'inv_c')::numeric, (m ->> 'losses')::numeric, 'branch B: Cr inventory = the losses');
  return query select * from tests.stk_ties(c, 'two branches: ');
end $$;

-- ------------------------------------------------------------------ 13 C-1 and I-1 at the cap: 2000 valued differences; the cap before any lock; two counts of one warehouse in parallel
create or replace function tests.test_cn_13_cap_2000_and_parallel_counts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn13@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w');
  v_ids uuid[]; v_first uuid[]; v_last uuid; x uuid; x2 uuid; res jsonb; m jsonb; e jsonb; v_t0 timestamptz; v_w text;
begin
  perform tests.dd_noon(c);
  v_ids := tests.cn_bulk(r, 'w', 'BK', 2001);
  v_first := v_ids[1:2000]; v_last := v_ids[2001];
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v_w := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, '{}'::jsonb)$q$, c, w));
  return next is(e -> 'detail' -> 'errors', '[{"field":"scope","code":"too_many_lines","max":2000}]'::jsonb, 'a start whose sheet would exceed 2000 lines is refused: too_many_lines {max: 2000}');
  return next is(tests.tr_written(c), v_w, '... nothing written (no count, no line, no number)');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  x := (public.stock_count_start(c, w, jsonb_build_object('item_ids', to_jsonb(v_first))) ->> 'id')::uuid;
  return next is((select count(*)::int from public.stock_count_lines where count_id = x), 2000, 'a count of the first 2000 items: 2000 lines');
  -- parallel: the 2001st item is counted at the same time by another count of the SAME warehouse
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_start(c, w, jsonb_build_object('item_ids', jsonb_build_array(v_last)));
  x2 := (res ->> 'id')::uuid;
  return next is(tests.cn_status(x2), 'in_progress', 'a second open count of the same warehouse with other items: allowed');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('item_ids', jsonb_build_array(v_last, v_ids[5]))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'item_in_open_count', 'item_id', (select i from unnest(array[v_last, v_ids[5]]) i order by i limit 1))),
                 'an overlap with either open count is refused, naming the lowest offending item');
  perform tests.cn_rec(r, 'km_u', x2, jsonb_build_array(tests.cn_l(v_last, 9)));
  perform tests.cn_sale(r, 'w', v_last, 3);
  perform tests.cn_record_all(r, x, v_first);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_submit(c, x);
  perform public.stock_count_submit(c, x2);
  return next is((res ->> 'counted')::int, 2000, '2000 lines counted and submitted');
  -- post the big one as authenticated: the 8 s limit
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v_t0 := clock_timestamp();
  res := public.stock_count_post(c, x);
  return next ok(clock_timestamp() - v_t0 < interval '8 seconds', '2000 valued differences post as authenticated within the 8 s limit');
  return next is((res ->> 'adjusted')::int, 2000, '... all 2000 adjusted');
  m := tests.cn_money(c, x);
  return next is((m ->> 'lines')::int, 4, 'the entry has four lines');
  return next ok((m ->> 'inv_d')::numeric = (m ->> 'gains')::numeric and (m ->> 'adj_c')::numeric = (m ->> 'gains')::numeric
                 and (m ->> 'adj_d')::numeric = (m ->> 'losses')::numeric and (m ->> 'inv_c')::numeric = (m ->> 'losses')::numeric, 'the entry ties to the sum of the engine''s cost_amounts to the cent');
  -- the other count is untouched by that post and posts its own difference: counted 9 of 10, then 3 were sold: -1 (T014)
  return next is(tests.cn_status(x2), 'submitted', 'the other count is still submitted');
  return next ok((tests.cn_line(x2, v_last) ->> 'diff_qty') is null and (tests.cn_line(x2, v_last) ->> 'moves_after_qty') is null, '... its line is untouched (no difference stored yet)');
  return next is(tests.tr_bal(c, w, v_last), 7::numeric, '... and its item still has the sold balance 7');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x2);
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '-1.000000', 'the second count: 9 - 10 = -1, the 3 sold after the counting are not in it (the first post did not disturb it)');
  return next is(tests.tr_bal(c, w, v_last), 6::numeric, '... balance = counted 9 - the 3 sold after');
  return next is(tests.tr_bal(c, w, v_first[3]), 0::numeric, 'item 3 of the first count (counted 0): balance 0');
  return query select * from tests.stk_ties(c, '2000 differences: ');
end $$;

-- ------------------------------------------------------------------ 14 I-1: disjoint counts in parallel, the formula and the claims
create or replace function tests.test_cn_14_parallel_counts_and_claims()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn14@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci');
  w uuid := tests.tr_k(r, 'w'); kc uuid := gen_random_uuid(); x1 uuid; x2 uuid; x3 uuid; xc uuid; e jsonb; res jsonb;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.as_postgres();
  insert into public.item_categories (id, company_id, parent_id, name_ar) values (kc, c, null, 'كج');
  update public.items set category_id = kc where id = ci;
  x1 := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(a)));
  x2 := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(bi)));
  return next ok(tests.cn_status(x1) = 'in_progress' and tests.cn_status(x2) = 'in_progress', 'two counts of one warehouse with disjoint items are open together');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_count_open_items where company_id = c and warehouse_id = w), 2, 'each holds its item (open items)');
  perform tests.cn_sale(r, 'w', a, 2);
  perform tests.cn_sale(r, 'w', bi, 3);
  perform tests.cn_rec(r, 'km_u', x1, jsonb_build_array(tests.cn_l(a, 10)));
  perform tests.cn_rec(r, 'km_u', x2, jsonb_build_array(tests.cn_l(bi, 25)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_submit(c, x1);
  perform public.stock_count_submit(c, x2);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x1);
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '-0.500000', 'count 1: 10 - (12.5 - 2) = -0.5');
  return next is(tests.tr_bal(c, w, a), 10::numeric, '... balance = counted 10');
  return next is(tests.cn_status(x2), 'submitted', 'posting count 1 leaves count 2 submitted');
  return next is(tests.tr_bal(c, w, bi), 27::numeric, '... and its item untouched (30 - 3)');
  return next ok((tests.cn_line(x2, bi) ->> 'diff_qty') is null, '... and its line');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_count_open_items where count_id = x1), 0, 'a posted count releases its items');
  return next is((select count(*)::int from public.stock_count_open_items where count_id = x2), 1, '... the other count keeps its own');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x2);
  return next is(res -> 'lines' -> 0 ->> 'diff_qty', '-2.000000', 'count 2: 25 - (30 - 3) = -2');
  return next is(tests.tr_bal(c, w, bi), 25::numeric, '... balance = counted 25');

  -- a released item can be counted again; a cancel releases too
  x3 := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(a)));
  return next is(tests.cn_status(x3), 'in_progress', 'after the post the item is free for a new count');
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, x3);
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_count_open_items where count_id = x3), 0, 'a cancelled count releases its items');

  -- a line created on the fly claims its item too: held by another open count => item_in_open_count on that line
  x3 := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('item_ids', jsonb_build_array(ci)));
  xc := tests.cn_start(r, 'km_u', 'w', jsonb_build_object('category_id', kc));
  return next is((select count(*)::int from public.stock_count_lines where count_id = xc), 0, 'a category count whose only item has no stock: an empty sheet');
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, c, xc, jsonb_build_array(tests.cn_l(ci, 3))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'item_id', 'code', 'item_in_open_count', 'item_id', ci)),
                 'recording an item that another open count holds: item_in_open_count on its line');
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_cancel(c, x3);
  res := public.stock_count_record(c, xc, jsonb_build_array(tests.cn_l(ci, 3)));
  return next is((res ->> 'recorded')::int, 1, 'once the other count is cancelled the item can be recorded');
  e := tests.inv_err(format($q$select public.stock_count_start(%L, %L, %L::jsonb)$q$, c, w, jsonb_build_object('item_ids', jsonb_build_array(ci))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'item_in_open_count', 'item_id', ci)), '... and then it is held by that count');
  return query select * from tests.stk_ties(c, 'parallel: ');
end $$;

-- ------------------------------------------------------------------ 15 M-1: the snapshot holds the items it locked only
-- A fixture: the lock of the start is wrapped so that, right after it, a receipt of an item that was NOT locked (it had no balance row when the
-- candidates were read) appears, created after the clock the start is about to take. That quantity is a "move after started_at"; it must not
-- also be in book_qty_at_start. Rolled back with the test; the wrapper is removed explicitly as well.
create or replace function tests.test_cn_15_snapshot_only_locked_items()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn15@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); w uuid := tests.tr_k(r, 'w');
  x uuid; res jsonb; v_b uuid := tests.tr_k(r, 'main');
begin
  perform tests.tr_stock_a(r);
  perform tests.as_postgres();
  alter function private.lock_items(uuid[]) rename to lock_items_orig;
  execute format($f$create function private.lock_items(p_items uuid[]) returns void language plpgsql security definer set search_path = '' as $b$
    begin
      perform private.lock_items_orig(p_items);
      if current_setting('tests.cn_inject', true) = 'on' then
        perform set_config('tests.cn_inject', 'off', true);
        insert into public.stock_moves (company_id, branch_id, warehouse_id, item_id, move_date, created_at, qty, move_type, source_type, source_id)
          values (%L, %L, %L, %L, now(), clock_timestamp() + interval '1 second', 5, 'purchase_receipt', 'test_doc', gen_random_uuid());
        insert into public.stock_balances (company_id, warehouse_id, item_id, qty) values (%L, %L, %L, 5);
      end if;
    end $b$ $f$, c, v_b, w, ci, c, w, ci);
  perform set_config('tests.cn_inject', 'on', true);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_count_start(c, w, '{}'::jsonb);
  x := (res ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((res ->> 'lines')::int, 1, 'the snapshot holds the one item it locked (A1); the receipt that appeared after the lock is not on the sheet');
  return next is(tests.cn_line(x, ci), null::jsonb, '... C1 has no line');
  -- counted through the lazy line: book = balance now (5) - moves after the start (5) = 0, so counting 5 is no difference
  res := tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(ci, 5)));
  return next is(tests.cn_line(x, ci) ->> 'book_qty_at_start', '0.000000', 'recorded on the fly: book 0 (the 5 received are a move after the start)');
  perform tests.as_postgres();
  drop function private.lock_items(uuid[]);
  alter function private.lock_items_orig(uuid[]) rename to lock_items;
  return next is((select count(*)::int from pg_proc where pronamespace = 'private'::regnamespace and proname = 'lock_items_orig'), 0, 'the fixture wrapper is removed');
end $$;

-- ------------------------------------------------------------------ 16 M-4: who may cancel a count
create or replace function tests.test_cn_16_cancel_permission_by_state()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('cn16@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); x uuid; e jsonb;
begin
  perform tests.tr_stock_a(r);
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 9)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_submit(c, x);
  e := tests.inv_err(format($q$select public.stock_count_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a submitted count (waiting for review): the storekeeper who counted cannot cancel it');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((public.stock_count_cancel(c, x) ->> 'status'), 'cancelled', 'a member with inventory.count.post can');
  x := tests.cn_start(r, 'km_u');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((public.stock_count_cancel(c, x) ->> 'status'), 'cancelled', 'while it is still in the counting state the storekeeper may cancel it');
end $$;
