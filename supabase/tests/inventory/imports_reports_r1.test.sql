-- T003 Task 8, fix round 1 (ruling R39): report_slow_moving, report_count_differences, report_write_offs, unknown filter keys, the transit
-- summary over the whole set, inactive references (item_upsert and the import), case-insensitive unit names, number formats in import files,
-- cycle-safe category queries, the negative-stock warehouse total and the card's cost-difference keys.
-- Uses the helpers of imports_reports.test.sql (ir_*, ii_*), transfers.test.sql (tr_*), counts.test.sql (cn_*), adjustments.test.sql (ad_*) and
-- stock_engine.test.sql (stk_*); every helper is created before any test runs.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the keys that would let a reader derive a value: none may appear for a caller without inventory.cost.view
create or replace function tests.fx_has_value(p jsonb)
returns boolean language plpgsql immutable as $$
begin
  return p::text ~ '"[a-z_]*(value|cost|amount)[a-z_]*"';
end $$;

-- ------------------------------------------------------------------ 01 report_slow_moving: no sale within N days, quantity only
create or replace function tests.test_fx_01_slow_moving()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx01@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; x text;
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w'); m uuid := tests.tr_k(r, 'main');
  v_t0 date := tests.jv_today();
begin
  -- A1 sold 10 days ago, B1 sold 100 days ago (and returned today: a return is not a sale), T1 never sold, C1 has no stock
  perform tests.stk_move(c, m, w, a, null, -1, null, 'sale', tests.ir_ts(v_t0 - 10));
  perform tests.stk_move(c, m, w, bi, null, -1, null, 'sale', tests.ir_ts(v_t0 - 100));
  perform tests.stk_move(c, m, w, bi, null, 1, 2, 'sale_return', now());
  v := tests.ir_call(u, c, 'report_slow_moving');
  return next is(tests.ir_rows(v, array['code']), 'T1,B1', 'the default is 90 days: T1 (never sold) then B1 (sold 100 days ago); A1 sold 10 days ago is not slow, C1 has no stock');
  return next is(v ->> 'days', '90', '... and the result names the default');
  return next is(jsonb_build_array(v -> 'rows' -> 0 ->> 'last_sale_date', (v -> 'rows' -> 0 ->> 'days_since'), v -> 'rows' -> 0 ->> 'qty'),
    jsonb_build_array(null, null, '13.000000'), 'T1: no last sale date, no days_since, quantity on hand 13 (three batches)');
  return next is(jsonb_build_array(v -> 'rows' -> 1 ->> 'last_sale_date', (v -> 'rows' -> 1 ->> 'days_since')::int, (v -> 'rows' -> 1 ->> 'qty')::numeric),
    jsonb_build_array((v_t0 - 100)::text, 100, 48.5), 'B1: last sale 100 days ago (the return today does not count), quantity 48.5');
  return next ok(not tests.fx_has_value(v), 'quantity only: no cost or value key');
  v := tests.ir_call(u, c, 'report_slow_moving', '{"days":5}'::jsonb);
  return next is(tests.ir_rows(v, array['code']), 'T1,B1,A1', 'days 5: A1 joins, ordered never sold first, then the longest unsold');
  return next is(v -> 'rows' -> 2 ->> 'last_sale_date', (v_t0 - 10)::text, '... A1''s last sale date');
  return next is((v -> 'rows' -> 2 ->> 'qty')::numeric, 15.5, '... its quantity in every warehouse (11.5 + 4)');
  return next is(tests.ir_rows(tests.ir_call(u, c, 'report_slow_moving', '{"days":10}'::jsonb), array['code']), 'T1,B1,A1', 'days 10: a sale exactly 10 days ago is not within the last 10 days');
  return next is(tests.ir_rows(tests.ir_call(u, c, 'report_slow_moving', '{"days":11}'::jsonb), array['code']), 'T1,B1', 'days 11: it is within the last 11 days');
  return next is(tests.ir_rows(tests.ir_call(u, c, 'report_slow_moving', '{"days":365}'::jsonb), array['code']), 'T1', 'days 365: only the never sold');
  -- bounds
  foreach x in array array['{"days":0}', '{"days":3651}'] loop
    return next is(tests.ir_err(u, c, 'report_slow_moving', x::jsonb) -> 'detail' -> 'errors', '[{"field":"days","code":"invalid"}]'::jsonb, 'days ' || x || ' is invalid (1..3650)');
  end loop;
  return next ok(tests.ir_call(u, c, 'report_slow_moving', '{"days":1}'::jsonb) ? 'rows' and tests.ir_call(u, c, 'report_slow_moving', '{"days":3650}'::jsonb) ? 'rows', 'days 1 and 3650 are valid');
  v := tests.ir_call(u, c, 'report_slow_moving', '{"days":5,"limit":1}'::jsonb);
  return next is(jsonb_build_array(jsonb_array_length(v -> 'rows'), v ->> 'truncated'), jsonb_build_array(1, 'true'), 'limit 1: one row, truncated');
  v := tests.ir_call(u, c, 'report_slow_moving', jsonb_build_object('days', 5, 'item_id', a));
  return next is(tests.ir_rows(v, array['code']), 'A1', 'the item filter');
  -- the scope: a branch-B manager sees the stock of his warehouses, and a sale elsewhere is not his sale
  v := tests.ir_call(tests.tr_k(r, 'lim_u'), c, 'report_slow_moving', '{"days":5}'::jsonb);
  return next is(tests.ir_rows(v, array['code', 'qty', 'last_sale_date']), 'A1|4.000000|~', 'branch B: only A1 (4 in WB), never sold in his branch');
  -- a key the report does not know is refused
  return next is(tests.ir_err(u, c, 'report_slow_moving', '{"include_zero":true}'::jsonb) -> 'detail' -> 'errors',
    '[{"field":"filters","code":"unknown_key","key":"include_zero"}]'::jsonb, 'a filter key of another report: unknown_key');
end $$;

-- ------------------------------------------------------------------ 02 report_count_differences
create or replace function tests.test_fx_02_count_differences()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx02@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; x uuid; y uuid; res jsonb;
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); v_ga numeric; v_lo numeric;
  v_t0 date := tests.jv_today();
begin
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 14), tests.cn_l(bi, 48.5), tests.cn_l(t, 4, tests.tr_k(r, 'b1'))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_submit(c, x);
  -- a second count, submitted and not posted: it is not in the report
  y := tests.cn_start(r, 'km_u', 'w2');
  v := tests.ir_call(u, c, 'report_count_differences');
  return next is(jsonb_array_length(v -> 'rows'), 0, 'a count that is not posted has no differences yet');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  v := tests.ir_call(u, c, 'report_count_differences');
  return next is(tests.ir_rows(v, array['code', 'batch_no', 'status']), 'A1|~|gain,T1|L1|loss', 'two differences: A1 gain, T1 batch L1 loss; B1 (counted = book) is not listed');
  return next is(jsonb_build_array((v -> 'rows' -> 0 ->> 'book_qty')::numeric, (v -> 'rows' -> 0 ->> 'moves_after_qty')::numeric, (v -> 'rows' -> 0 ->> 'counted_qty')::numeric,
                   (v -> 'rows' -> 0 ->> 'diff_qty')::numeric), jsonb_build_array(12.5, 0, 14, 1.5), 'A1: book 12.5, no moves after the start, counted 14, difference +1.5');
  return next is(jsonb_build_array((v -> 'rows' -> 1 ->> 'book_qty')::numeric, (v -> 'rows' -> 1 ->> 'diff_qty')::numeric), jsonb_build_array(5, -1), 'T1 L1: book 5, difference -1');
  return next is(v -> 'rows' -> 0 ->> 'number', res ->> 'number', '... each row names its count');
  return next is(v -> 'rows' -> 0 ->> 'warehouse_code', 'MAIN', '... and its warehouse');
  perform tests.as_postgres();
  select coalesce(sum(k.cost_amount) filter (where k.cost_amount > 0), 0), coalesce(sum(k.cost_amount) filter (where k.cost_amount < 0), 0) into v_ga, v_lo
    from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id where m.source_type = 'stock_count' and m.source_id = x;
  return next ok(v_ga > 0 and v_lo < 0, 'setup: the engine priced the gain (+) and the loss (-)');
  v := tests.ir_call(u, c, 'report_count_differences');
  return next is(jsonb_build_array((v -> 'rows' -> 0 ->> 'value')::numeric, (v -> 'rows' -> 1 ->> 'value')::numeric), jsonb_build_array(v_ga, v_lo),
    'a caller with inventory.cost.view: each row carries its value (the engine''s cost_amount, + gain, - loss)');
  return next is(jsonb_build_object('lines', v -> 'totals' -> 'lines', 'gains', v -> 'totals' -> 'gains', 'losses', v -> 'totals' -> 'losses'),
    '{"lines":2,"gains":1,"losses":1}'::jsonb, 'totals: lines, gains, losses');
  return next is(jsonb_build_array((v -> 'totals' ->> 'gain_value')::numeric, (v -> 'totals' ->> 'loss_value')::numeric, (v -> 'totals' ->> 'net_value')::numeric),
    jsonb_build_array(v_ga, v_lo, v_ga + v_lo), '... and the value totals');
  -- the storekeeper has no cost view: quantities for every row, no value key at all (absent, not null)
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_count_differences');
  return next is(tests.ir_rows(v, array['code', 'diff_qty']), 'A1|1.500000,T1|-1.000000', 'a storekeeper: the same differences');
  return next ok(not tests.fx_has_value(v), '... and no key that carries a value, in rows or totals');
  return next is(v -> 'totals', '{"lines":2,"gains":1,"losses":1}'::jsonb, '... totals are counts only');
  -- filters
  return next is(tests.ir_rows(tests.ir_call(u, c, 'report_count_differences', jsonb_build_object('item_id', a)), array['code']), 'A1', 'the item filter');
  return next is(jsonb_array_length(tests.ir_call(u, c, 'report_count_differences', jsonb_build_object('from', v_t0::text, 'to', v_t0::text)) -> 'rows'), 2, 'from/to: counts posted today');
  return next is(jsonb_array_length(tests.ir_call(u, c, 'report_count_differences', jsonb_build_object('to', (v_t0 - 1)::text)) -> 'rows'), 0, 'to yesterday: none');
  return next is(tests.ir_err(u, c, 'report_count_differences', jsonb_build_object('from', (v_t0 + 1)::text)) -> 'detail' -> 'errors', '[{"field":"from","code":"after_to"}]'::jsonb, 'from after to');
  return next is(tests.ir_err(u, c, 'report_count_differences', '{"reason":"lost"}'::jsonb) -> 'detail' -> 'errors',
    '[{"field":"filters","code":"unknown_key","key":"reason"}]'::jsonb, 'a key of the write-offs report is unknown here');
  v := tests.ir_call(u, c, 'report_count_differences', '{"limit":1}'::jsonb);
  return next is(jsonb_build_array(jsonb_array_length(v -> 'rows'), v ->> 'truncated', v -> 'totals' ->> 'lines'), jsonb_build_array(1, 'true', '2'), 'limit 1: truncated, and the totals still cover both');
  -- the branch scope: a branch-B manager does not see the main branch's counts
  v := tests.ir_call(tests.tr_k(r, 'lim_u'), c, 'report_count_differences');
  return next is(jsonb_build_array(jsonb_array_length(v -> 'rows'), v -> 'totals' ->> 'lines'), jsonb_build_array(0, '0'), 'a branch-B manager: no rows, no totals of the main branch');
end $$;

-- ------------------------------------------------------------------ 03 report_write_offs: the write-offs and their reversals
create or replace function tests.test_fx_03_write_offs()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx03@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; x uuid; z uuid; res jsonb;
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece'); v_last numeric;
begin
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2), tests.ad_l(bi, p, 3, '{"reason":"lost"}'::jsonb))));
  x := (res ->> 'id')::uuid;
  perform tests.ad_rev(r, 'mgr2_u', x, 'خطأ');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(a, p, 1))));
  z := (res ->> 'id')::uuid;
  perform tests.as_postgres();
  select - k.cost_amount into v_last from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
   where m.source_type = 'stock_adjustment' and m.source_id = z;
  v := tests.ir_call(u, c, 'report_write_offs');
  return next is(jsonb_array_length(v -> 'rows'), 5, 'five rows: three write-off lines, and the reversal of two of them');
  return next is((select string_agg(e ->> 'kind' || ':' || (e ->> 'reason') || ':' || (e ->> 'code'), ',' order by e ->> 'kind' collate "C", e ->> 'reason' collate "C", e ->> 'code' collate "C") from jsonb_array_elements(v -> 'rows') e),
    'reversal:damaged:A1,reversal:lost:B1,write_off:damaged:A1,write_off:expired:A1,write_off:lost:B1', 'kind, reason (of the line) and item of each');
  return next is((select string_agg(e ->> 'qty', ',' order by e ->> 'kind' collate "C", e ->> 'code' collate "C", e ->> 'reason' collate "C") from jsonb_array_elements(v -> 'rows') e),
    '2.000000,3.000000,2.000000,1.000000,3.000000', 'quantities are base quantities, positive in both kinds');
  return next ok((select bool_and(e ->> 'number' ~ '^AD[JR]-MAIN-[0-9]{6}$' and e ->> 'warehouse_code' = 'MAIN') from jsonb_array_elements(v -> 'rows') e), 'each row names its document number and warehouse');
  return next is(v -> 'totals' -> 'written_off', '3', 'totals: three lines written off');
  return next is(v -> 'totals' -> 'reversed', '2', '... two reversed');
  return next is((select jsonb_agg(jsonb_build_object('reason', e ->> 'reason', 'written_off', e -> 'written_off', 'reversed', e -> 'reversed') order by e ->> 'reason' collate "C")
                    from jsonb_array_elements(v -> 'totals' -> 'by_reason') e),
    '[{"reason":"damaged","written_off":1,"reversed":1},{"reason":"expired","written_off":1,"reversed":0},{"reason":"lost","written_off":1,"reversed":1}]'::jsonb, 'by reason');
  return next is((v -> 'totals' ->> 'value')::numeric, v_last, 'a caller with inventory.cost.view: the net value is what is still written off (the reversal returns the exact amount)');
  return next ok((select bool_and(e ? 'value') from jsonb_array_elements(v -> 'rows') e) and (select bool_and(e ? 'value') from jsonb_array_elements(v -> 'totals' -> 'by_reason') e), 'value on every row and every reason');
  return next ok((select bool_and(((e ->> 'value')::numeric > 0) = (e ->> 'kind' = 'write_off')) from jsonb_array_elements(v -> 'rows') e), 'a write-off value is positive, a reversal''s negative');
  -- no cost view: no value key anywhere
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_write_offs');
  return next is(jsonb_array_length(v -> 'rows'), 5, 'a storekeeper: the same five rows');
  return next ok(not tests.fx_has_value(v), '... with no key that carries a value, in rows, totals or by_reason');
  -- filters
  v := tests.ir_call(u, c, 'report_write_offs', '{"reason":"lost"}'::jsonb);
  return next is(jsonb_array_length(v -> 'rows'), 2, 'reason lost: the write-off and its reversal');
  return next is(tests.ir_err(u, c, 'report_write_offs', '{"reason":"theft"}'::jsonb) -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'an unknown reason is invalid');
  return next is(jsonb_array_length(tests.ir_call(u, c, 'report_write_offs', jsonb_build_object('item_id', bi)) -> 'rows'), 2, 'the item filter');
  return next is(jsonb_array_length(tests.ir_call(u, c, 'report_write_offs', jsonb_build_object('to', (tests.jv_today() - 1)::text)) -> 'rows'), 0, 'to yesterday: none');
  v := tests.ir_call(u, c, 'report_write_offs', '{"limit":2}'::jsonb);
  return next is(jsonb_build_array(jsonb_array_length(v -> 'rows'), v ->> 'truncated', v -> 'totals' -> 'written_off'), jsonb_build_array(2, 'true', 3), 'limit 2: truncated and the totals cover the whole set');
  return next is(tests.ir_err(u, c, 'report_write_offs', '{"days":5}'::jsonb) -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"days"}]'::jsonb, 'a key of another report');
  -- the scope
  v := tests.ir_call(tests.tr_k(r, 'lim_u'), c, 'report_write_offs');
  return next is(jsonb_build_array(jsonb_array_length(v -> 'rows'), v -> 'totals' -> 'written_off'), jsonb_build_array(0, 0), 'a branch-B manager: nothing of the main branch');
end $$;

-- ------------------------------------------------------------------ 04 unknown filter keys, every report
create or replace function tests.test_fx_04_unknown_filter_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx04@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); n text; e jsonb;
  v_all text[] := array['report_stock_balances', 'report_stock_valuation', 'report_low_stock', 'report_expiry', 'report_negative_stock', 'report_goods_in_transit',
                        'report_slow_moving', 'report_count_differences', 'report_write_offs'];
begin
  foreach n in array v_all loop
    e := tests.ir_err(u, c, n, '{"zzz":1}'::jsonb);
    return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"zzz"}]'::jsonb, n || ': an unknown key is a validation error');
    e := tests.ir_err(u, c, n, '{"aaa":1,"zzz":2}'::jsonb);
    return next is(jsonb_array_length(e -> 'detail' -> 'errors'), 2, n || ': every unknown key is named');
  end loop;
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'category_id', r ->> 'a'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"category_id"}]'::jsonb, 'report_item_card: category_id is not one of its keys');
  e := tests.ir_err(u, c, 'report_stock_balances', '{"days":3}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"days"}]'::jsonb, 'report_stock_balances: days belongs to the expiry and slow-moving reports');
  e := tests.ir_err(u, c, 'report_goods_in_transit', jsonb_build_object('item_id', r ->> 'a'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"item_id"}]'::jsonb, 'report_goods_in_transit has no item filter');
  -- the keys each report documents still work
  return next ok(tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('item_id', r ->> 'a', 'include_zero', true, 'limit', 10, 'branch_ids', jsonb_build_array(r ->> 'branch'))) ? 'rows', 'balances: item_id, include_zero, limit, branch_ids');
  return next ok(tests.ir_call(u, c, 'report_expiry', '{"days":10,"limit":5}'::jsonb) ? 'rows', 'expiry: days, limit');
  return next ok(tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'warehouse_id', r ->> 'w', 'from', '2020-01-01', 'to', '2030-01-01', 'limit', 5)) ? 'rows', 'card: item_id, warehouse_id, from, to, limit');
  return next ok(tests.ir_call(u, c, 'report_goods_in_transit', jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'w'), 'limit', 3)) ? 'transfers', 'transit: warehouse_ids, limit');
end $$;

-- ------------------------------------------------------------------ 05 the transit summary covers every listed-set transfer, not the page
create or replace function tests.test_fx_05_transit_summary_is_whole()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx05@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; k int; v_tr uuid;
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece');
begin
  for k in 1..3 loop
    v_tr := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(case when k < 3 then a else bi end, p, k)));
    perform tests.as_user(tests.tr_k(r, 'km_u'));
    perform public.stock_transfer_send(c, v_tr);
  end loop;
  v := tests.ir_call(u, c, 'report_goods_in_transit', '{"limit":2}'::jsonb);
  return next is(jsonb_build_array(jsonb_array_length(v -> 'transfers'), v ->> 'truncated'), jsonb_build_array(2, 'true'), 'limit 2: two transfers, truncated');
  return next is(tests.ir_rows(v, array['code', 'qty'], 'items'), 'A1|3.000000,B1|3.000000', 'the by-item summary covers all three transfers (A1 1 + 2, B1 3), not the two listed');
end $$;

-- ------------------------------------------------------------------ 06 inactive references: item_upsert and the import refuse NEW ones
create or replace function tests.test_fx_06_inactive_references()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('fx06@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid; carton uuid := (r ->> 'carton')::uuid;
  k uuid; k2 uuid; un uuid; un2 uuid; i1 uuid; e jsonb; v jsonb;
begin
  perform tests.set_claims(u);
  k := (public.item_category_upsert(c, '{"name_ar":"قديم"}'::jsonb) ->> 'id')::uuid;
  k2 := (public.item_category_upsert(c, '{"name_ar":"قديم 2"}'::jsonb) ->> 'id')::uuid;
  un := (public.unit_upsert(c, '{"name_ar":"وحدة قديمة"}'::jsonb) ->> 'id')::uuid;
  un2 := (public.unit_upsert(c, '{"name_ar":"وحدة قديمة 2"}'::jsonb) ->> 'id')::uuid;
  -- an item that uses them, made inactive so that they can be deactivated
  i1 := (public.item_upsert(c, tests.inv_item('INA1', un, jsonb_build_object('category_id', k, 'units', jsonb_build_array(
           jsonb_build_object('unit_id', un, 'factor', 1, 'barcodes', '[]'::jsonb), jsonb_build_object('unit_id', un2, 'factor', 6, 'barcodes', '[]'::jsonb))))) ->> 'id')::uuid;
  perform public.item_upsert(c, jsonb_build_object('id', i1, 'is_active', false));
  perform public.item_category_upsert(c, jsonb_build_object('id', k, 'is_active', false));
  perform public.item_category_upsert(c, jsonb_build_object('id', k2, 'is_active', false));
  perform public.unit_upsert(c, jsonb_build_object('id', un, 'is_active', false));
  perform public.unit_upsert(c, jsonb_build_object('id', un2, 'is_active', false));
  -- item_upsert: a NEW reference is refused
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('INA2', p, jsonb_build_object('category_id', k))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"category_id","code":"inactive"}]'::jsonb, 'a new item in an inactive category: category_id/inactive');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('INA3', un)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"base_unit_id","code":"inactive"},{"field":"units[0].unit_id","code":"inactive"}]'::jsonb, 'a new item with an inactive base unit: base_unit_id and its list entry');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('INA4', p, jsonb_build_object('units', jsonb_build_array(
         jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', '[]'::jsonb), jsonb_build_object('unit_id', un2, 'factor', 4, 'barcodes', '[]'::jsonb))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"units[1].unit_id","code":"inactive"}]'::jsonb, 'a new item with an inactive extra unit: units[1].unit_id/inactive');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', i1, 'category_id', k2)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"category_id","code":"inactive"}]'::jsonb, 'an existing item moved to another inactive category: refused');
  -- an item that already references them keeps saving unchanged
  return next is(public.item_upsert(c, jsonb_build_object('id', i1, 'is_active', true)) ->> 'created', 'false', 'an item that already uses them saves again (reactivated), the references untouched');
  return next is(public.item_upsert(c, jsonb_build_object('id', i1, 'category_id', k, 'name_ar', 'اسم جديد')) ->> 'created', 'false', '... also when the payload repeats the same category');
  return next is(public.item_upsert(c, tests.inv_item('INA1', un, jsonb_build_object('id', i1, 'category_id', k, 'units', jsonb_build_array(
           jsonb_build_object('unit_id', un, 'factor', 1, 'barcodes', '[]'::jsonb), jsonb_build_object('unit_id', un2, 'factor', 6, 'barcodes', '[]'::jsonb))))) ->> 'created', 'false',
    '... and the full payload with the same units');
  -- the import: a unit that is inactive is a row error, as an inactive category is
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('IMPX1', 'وحدة قديمة'), tests.ii_row('IMPX2', 'حبة', '{"units":"وحدة قديمة 2:5"}'), tests.ii_row('IMPX3', 'حبة', '{"category":"قديم"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"base_unit","code":"inactive"},{"row":2,"field":"units","code":"inactive"},{"row":3,"field":"category","code":"inactive"}]'::jsonb,
    'the import: an inactive base unit, an inactive unit in the list and an inactive category are row errors (inactive)');
end $$;

-- ------------------------------------------------------------------ 07 unit names: unique per company, case-insensitive and trimmed
create or replace function tests.test_fx_07_unit_names_case_insensitive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('fx07@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; e jsonb; v jsonb; v_n int;
begin
  perform tests.set_claims(u);
  perform public.unit_upsert(c, '{"name_ar":"Crate"}'::jsonb);
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"crate"}'::jsonb)$q$, c));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'name_ar')), 'unit_upsert: "crate" after "Crate" is DUPLICATE {name_ar}');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"  CRATE "}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'DUPLICATE', '... also trimmed and in capitals');
  perform tests.as_postgres();
  return next is(tests.cn_sqlerr(format($q$insert into public.units (company_id, name_ar) values (%L, 'cRaTe')$q$, c)) like '23505:%', true, 'the database refuses it too (a unique index, not only the function)');
  perform tests.set_claims(u);
  -- the import: the same unit in two spellings is ONE unit; a listed unit that is the base in another case is the base
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('U1', 'Pallet'), tests.ii_row('U2', 'pallet'), tests.ii_row('U3', 'crate')));
  return next is(jsonb_build_array(v ->> 'valid', v ->> 'units'), jsonb_build_array('true', '1'), 'Pallet and pallet are one new unit; crate is the existing Crate');
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('U4', 'Foo', '{"units":"foo:12"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"units","code":"base_factor"}]'::jsonb, 'the base unit listed in another case with another factor: base_factor');
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('U5', 'حبة', '{"units":"Box:2;box:3"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"units","code":"duplicate"}]'::jsonb, 'a unit twice in a row in two spellings: duplicate');
  perform public.import_items_apply(c, jsonb_build_array(tests.ii_row('U6', 'Pallet'), tests.ii_row('U7', 'pallet')));
  perform tests.as_postgres();
  select count(*) into v_n from public.units where company_id = c and lower(btrim(name_ar)) = 'pallet';
  return next is(v_n, 1, 'apply created one unit for both spellings');
  return next is((select count(distinct i.base_unit_id)::int from public.items i where i.company_id = c and i.code in ('U6', 'U7')), 1, '... and both items use it');
end $$;

-- ------------------------------------------------------------------ 08 numbers in import files: Arabic-Indic digits, the Arabic decimal separator, a decimal comma
create or replace function tests.test_fx_08_number_formats()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('fx08@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; v jsonb; v_job jsonb; i1 uuid;
begin
  perform tests.set_claims(u);
  v_job := public.import_items_apply(c, jsonb_build_array(
    tests.ii_row('NF1', 'حبة', jsonb_build_object('price_retail', '١٢٫٥', 'min_stock', '٣', 'units', 'كرتونة:١٢', 'price_wholesale', '۱۱٫۲۵')),
    tests.ii_row('NF2', 'حبة', jsonb_build_object('price_retail', '٠٫٥٠'))));
  perform tests.as_postgres();
  select id into i1 from public.items where company_id = c and code = 'NF1';
  return next is(v_job ->> 'items', '2', 'Arabic-Indic and Persian digits and ٫ are accepted');
  return next is((select ip.price from public.item_prices ip join public.price_lists l on l.id = ip.price_list_id and l.name_ar = 'قطاعي' where ip.item_id = i1), 12.5::numeric, 'price ١٢٫٥ = 12.5');
  return next is((select ip.price from public.item_prices ip join public.price_lists l on l.id = ip.price_list_id and l.name_ar = 'جملة' where ip.item_id = i1), 11.25::numeric, 'price ۱۱٫۲۵ (Persian digits) = 11.25');
  return next is((select min_stock from public.items where id = i1), 3::numeric, 'min_stock ٣ = 3');
  return next is((select iu.factor from public.item_units iu join public.units un on un.id = iu.unit_id where iu.item_id = i1 and un.name_ar = 'كرتونة'), 12::numeric, 'unit factor ١٢ = 12');
  perform tests.set_claims(u);
  v := public.import_items_validate(c, jsonb_build_array(
    tests.ii_row('NF3', 'حبة', '{"price_retail":"1,5"}'),
    tests.ii_row('NF4', 'حبة', '{"min_stock":"1,000"}'),
    tests.ii_row('NF5', 'حبة', '{"units":"كرتونة:1,5"}'),
    tests.ii_row('NF6', 'حبة', '{"price_wholesale":"1٬500"}'),
    tests.ii_row('NF7', 'حبة', '{"price_retail":"abc"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"price_retail","code":"number_format"},{"row":2,"field":"min_stock","code":"number_format"},{"row":3,"field":"units","code":"number_format"},{"row":4,"field":"price_wholesale","code":"number_format"},{"row":5,"field":"price_retail","code":"invalid"}]'::jsonb,
    'a decimal comma (and the Arabic thousands mark) is number_format, never guessed; other garbage stays invalid');
  v := public.import_items_validate(c, jsonb_build_array(
    tests.ii_row('NF8', 'حبة', '{"barcodes":"٦٢٢١٠٠٠"}'),
    tests.ii_row('NF9', 'حبة', '{"barcodes":"AB-12;62210009"}'),
    tests.ii_row('NF10', 'حبة', '{"is_weighed":true,"scale_code":"٤٢"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"barcodes","code":"invalid_chars"},{"row":3,"field":"scale_code","code":"invalid_chars"}]'::jsonb,
    'a barcode with a non-ASCII character is barcodes/invalid_chars (ASCII letters and digits stay valid, as item_upsert accepts them); so is a scale code with Arabic digits (round 2)');
end $$;

-- ------------------------------------------------------------------ 09 a corrupted category tree cannot hang a report or the cycle check
create or replace function tests.test_fx_09_cycle_safe_category_queries()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx09@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); a uuid; b uuid; d uuid; v jsonb; e jsonb;
begin
  perform tests.set_claims(u);
  a := (public.item_category_upsert(c, '{"name_ar":"A"}'::jsonb) ->> 'id')::uuid;
  b := (public.item_category_upsert(c, jsonb_build_object('name_ar', 'B', 'parent_id', a)) ->> 'id')::uuid;
  d := (public.item_category_upsert(c, '{"name_ar":"D"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.item_categories set parent_id = b where id = a;          -- the corruption: A -> B -> A
  perform tests.as_user(u);
  perform set_config('statement_timeout', '4s', true);
  v := public.report_stock_balances(c, jsonb_build_object('category_id', a));
  return next ok(v ? 'rows', 'a category filter on a cyclic tree returns (no endless recursion)');
  v := public.item_category_upsert(c, jsonb_build_object('id', d, 'parent_id', a));
  return next is(v ->> 'parent_id', a::text, 'a move under a node of the cycle completes');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', a, 'parent_id', d)));
  return next ok(e is null or e ->> 'code' <> '57014', 'the cycle check terminates on a cyclic tree (not a statement timeout)');
  perform set_config('statement_timeout', '0', true);
end $$;

-- ------------------------------------------------------------------ 10 negative stock: the warehouse total beside the batch quantity
create or replace function tests.test_fx_10_negative_stock_warehouse_total()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx10@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; t uuid := tests.tr_k(r, 't');
  w uuid := tests.tr_k(r, 'w'); m uuid := tests.tr_k(r, 'main');
begin
  perform tests.stk_move(c, m, w, t, tests.tr_k(r, 'b1'), -8, null, 'sale');             -- L1 5 -> -3, L2 6, L3 2: the item holds 5 in W
  v := tests.ir_call(u, c, 'report_negative_stock');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'batch_no', 'qty', 'warehouse_qty']), 'T1|MAIN|L1|-3.000000|5.000000',
    'a batch oversold: the row carries the batch quantity (-3) and the item''s quantity in that warehouse (5)');
  perform tests.stk_move(c, tests.tr_k(r, 'b'), tests.tr_k(r, 'wb'), tests.tr_k(r, 'a'), null, -6, null, 'sale');   -- A1 in WB: 4 -> -2
  v := tests.ir_call(u, c, 'report_negative_stock');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'warehouse_qty']), 'A1|WB|-2.000000,T1|MAIN|5.000000', 'a plain negative balance: the warehouse total is the balance');
end $$;

-- ------------------------------------------------------------------ 11 the item card: the cost keys are complete for a cost viewer
create or replace function tests.test_fx_11_card_cost_difference_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx11@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; a uuid := tests.tr_k(r, 'a');
begin
  v := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', a, 'from', '2020-01-01'));
  return next ok((select bool_and(e ? 'unit_cost_base' and e ? 'cost_amount' and e ? 'cost_diff_amount' and e ? 'rounding_amount') from jsonb_array_elements(v -> 'rows') e),
    'a caller with inventory.cost.view: every move carries unit_cost_base, cost_amount, cost_diff_amount and rounding_amount (the four amounts that move the stock value)');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_item_card', jsonb_build_object('item_id', a, 'from', '2020-01-01'));
  return next ok(jsonb_array_length(v -> 'rows') > 0 and (select bool_and(not (e ? 'unit_cost_base' or e ? 'cost_amount' or e ? 'cost_diff_amount' or e ? 'rounding_amount')) from jsonb_array_elements(v -> 'rows') e), 'without it: none of the four');
end $$;
