-- T003 Task 8, fix round 2 (re-review 1): integer and wrongly typed report filters never raise a raw error, scale codes in non-ASCII digits,
-- names and numbers trimmed of every Unicode blank and bidi mark, write-offs pairable with their reversals, the cost difference and rounding of a
-- count line, a base unit the item already holds, the count-difference report's cost lookup (an index-use guard: it must not walk the moves of the
-- whole count for every line), and a guard that the import's FOR SHARE is not filtered below the lock (I-A; the race itself is 13g of
-- scripts/db-concurrency.sh). Uses the helpers of imports_reports.test.sql, counts.test.sql, adjustments.test.sql, stock_engine.test.sql.

-- ------------------------------------------------------------------ 01 integer filters: a JSON integer literal or a validation error, never 22P02
create or replace function tests.test_fx2_01_integer_and_typed_filters()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx2a@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); a uuid := tests.tr_k(r, 'a');
  v_all text[] := array['report_stock_balances', 'report_stock_valuation', 'report_item_card', 'report_low_stock', 'report_expiry', 'report_negative_stock',
                        'report_goods_in_transit', 'report_slow_moving', 'report_count_differences', 'report_write_offs'];
  n text; k text; x text; e jsonb; v_bad text := ''; v_f jsonb;
begin
  foreach n in array v_all loop
    foreach x in array array['10.0', '"10"', 'true', '1.5', '[10]'] loop
      v_f := case when n = 'report_item_card' then jsonb_build_object('item_id', a) else '{}'::jsonb end || jsonb_build_object('limit', x::jsonb);
      e := tests.ir_err(u, c, n, v_f);
      if e -> 'detail' -> 'errors' is distinct from '[{"field":"filters","code":"invalid","key":"limit"}]'::jsonb then
        v_bad := v_bad || n || ' limit ' || x || ' -> ' || coalesce(e::text, 'no error') || E'\n';
      end if;
    end loop;
  end loop;
  return next is(v_bad, '', 'limit 10.0, "10", true, 1.5 and [10]: {field:filters, code:invalid, key:limit} in every report');
  v_bad := '';
  foreach n in array array['report_expiry', 'report_slow_moving'] loop
    foreach x in array array['90.0', '"90"', 'true', '1.5'] loop
      e := tests.ir_err(u, c, n, jsonb_build_object('days', x::jsonb));
      if e -> 'detail' -> 'errors' is distinct from '[{"field":"filters","code":"invalid","key":"days"}]'::jsonb then
        v_bad := v_bad || n || ' days ' || x || ' -> ' || coalesce(e::text, 'no error') || E'\n';
      end if;
    end loop;
  end loop;
  return next is(v_bad, '', 'days 90.0, "90", true, 1.5: {field:filters, code:invalid, key:days} in the expiry and slow-moving reports');
  return next is(tests.ir_err(u, c, 'report_slow_moving', '{"days":0}'::jsonb) -> 'detail' -> 'errors', '[{"field":"days","code":"invalid"}]'::jsonb, 'an integer out of range keeps its own error (days/invalid)');
  return next is(tests.ir_err(u, c, 'report_expiry', '{"limit":5001}'::jsonb) -> 'detail' -> 'errors', '[{"field":"limit","code":"invalid"}]'::jsonb, '... as does limit 5001');
  -- every filter key of every report, with values of the wrong type: a validation error (or accepted), never anything else
  v_bad := '';
  foreach n in array v_all loop
    foreach k in array array['branch_ids', 'warehouse_ids', 'warehouse_id', 'item_id', 'category_id', 'from', 'to', 'include_zero', 'after', 'reason', 'days', 'limit'] loop
      foreach x in array array['5', 'true', '"x"', '[]', '{}', '"2026-13-45"', '[5]', '["x"]', '12.0', '-1'] loop
        v_f := case when k = 'item_id' then '{}'::jsonb else jsonb_build_object('item_id', a) end;
        if n <> 'report_item_card' then v_f := '{}'::jsonb; end if;
        v_f := v_f || jsonb_build_object(k, x::jsonb);
        e := tests.ir_err(u, c, n, v_f);
        if e is not null and e ->> 'code' is distinct from 'VALIDATION_FAILED' then
          v_bad := v_bad || n || ' ' || k || '=' || x || ' -> ' || e::text || E'\n';
        end if;
      end loop;
    end loop;
  end loop;
  return next is(v_bad, '', 'no report raises anything but VALIDATION_FAILED for a wrongly typed filter value');
end $$;

-- ------------------------------------------------------------------ 02 scale codes in non-ASCII digits are invalid_chars
create or replace function tests.test_fx2_02_scale_code_invalid_chars()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('fx2b@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; v jsonb;
begin
  perform tests.set_claims(u);
  v := public.import_items_validate(c, jsonb_build_array(
    tests.ii_row('SC1', 'حبة', '{"is_weighed":true,"scale_code":"٤٢"}'),
    tests.ii_row('SC2', 'حبة', '{"is_weighed":true,"scale_code":"۴۲"}'),
    tests.ii_row('SC3', 'حبة', '{"is_weighed":true,"scale_code":"4a"}'),
    tests.ii_row('SC4', 'حبة', '{"is_weighed":true,"scale_code":"4‏2"}'),
    tests.ii_row('SC5', 'حبة', '{"is_weighed":true,"scale_code":" 42‏"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"scale_code","code":"invalid_chars"},{"row":2,"field":"scale_code","code":"invalid_chars"},{"row":3,"field":"scale_code","code":"invalid"},{"row":4,"field":"scale_code","code":"invalid_chars"}]'::jsonb,
    'Arabic-Indic, Persian digits and a bidi mark inside the code: scale_code/invalid_chars; ASCII garbage stays invalid; blanks around a good code are trimmed');
end $$;

-- ------------------------------------------------------------------ 03 names and numbers are trimmed of every Unicode blank and bidi mark
create or replace function tests.test_fx2_03_unicode_blanks()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('fx2c@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; e jsonb; v jsonb; x text; v_id uuid; v_bad text := '';
  v_marks text[] := array[chr(160), chr(9), chr(8207), chr(8206), chr(8204), chr(8203), chr(1564), chr(65279), chr(8234), chr(8294)];
begin
  perform tests.set_claims(u);
  perform public.unit_upsert(c, '{"name_ar":"Crate2"}'::jsonb);
  perform public.item_category_upsert(c, '{"name_ar":"قسم الأقمشة"}'::jsonb);
  foreach x in array v_marks loop
    e := tests.inv_err(format($q$select public.unit_upsert(%L, jsonb_build_object('name_ar', %L))$q$, c, x || 'crate2' || x));
    if e ->> 'code' is distinct from 'DUPLICATE' then v_bad := v_bad || 'unit U+' || to_hex(ascii(x)) || ' -> ' || coalesce(e::text, 'none') || E'\n'; end if;
    e := tests.inv_err(format($q$select public.item_category_upsert(%L, jsonb_build_object('name_ar', %L))$q$, c, x || 'قسم الأقمشة' || x));
    if e ->> 'code' is distinct from 'DUPLICATE' then v_bad := v_bad || 'category U+' || to_hex(ascii(x)) || ' -> ' || coalesce(e::text, 'none') || E'\n'; end if;
  end loop;
  return next is(v_bad, '', 'a unit or category name that differs only by a no-break space, tab, LRM/RLM, ZWNJ, ZWSP, ALM, BOM or bidi embedding is DUPLICATE');
  v_id := (public.unit_upsert(c, jsonb_build_object('name_ar', chr(160) || 'Zed' || chr(8207))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select name_ar from public.units where id = v_id), 'Zed', 'the stored name is trimmed of the same characters');
  return next is(tests.cn_sqlerr(format($q$insert into public.units (company_id, name_ar) values (%L, %L)$q$, c, chr(8207) || 'ZED' || chr(160))) like '23505:%', true, 'the unique index refuses it too');
  perform tests.set_claims(u);
  -- the import: the unit in a spelling with a blank is the existing unit, not a new look-alike
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('UB1', 'Crate2' || chr(160)), tests.ii_row('UB2', chr(8207) || 'crate2')));
  return next is(jsonb_build_array(v ->> 'valid', v ->> 'units'), jsonb_build_array('true', '0'), 'the import finds the existing unit through the blanks (no new unit)');
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('UB3', 'حبة', jsonb_build_object('units', 'Box3:2;' || chr(160) || 'box3' || chr(8207) || ':3'))));
  return next is(v -> 'errors', '[{"row":1,"field":"units","code":"duplicate"}]'::jsonb, 'a unit twice in a row through blanks: duplicate');
  -- numbers wrapped in blanks and marks are numbers
  v := public.import_items_validate(c, jsonb_build_array(
    tests.ii_row('NB1', 'حبة', jsonb_build_object('price_retail', chr(8207) || '12.5' || chr(160), 'min_stock', chr(9) || '٣' || chr(8206))),
    tests.ii_row('NB2', 'حبة', jsonb_build_object('units', 'كرتونة:' || chr(160) || '12' || chr(8207)))));
  return next is(v ->> 'valid', 'true', 'prices, min_stock and unit factors with blanks and bidi marks around them parse');
end $$;

-- ------------------------------------------------------------------ 04 write-offs and their reversals are pairable
create or replace function tests.test_fx2_04_write_off_pairs()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx2d@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; x uuid; z uuid; res jsonb;
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece');
begin
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2), tests.ad_l(bi, p, 3, '{"reason":"lost"}'::jsonb))));
  x := (res ->> 'id')::uuid;
  perform tests.ad_rev(r, 'mgr2_u', x, 'خطأ');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(a, p, 1))));
  z := (res ->> 'id')::uuid;
  v := tests.ir_call(u, c, 'report_write_offs');
  return next is(jsonb_array_length(v -> 'rows'), 5, 'five rows');
  return next ok((select bool_and(e ? 'pair_move_id' and e ? 'pair_number') from jsonb_array_elements(v -> 'rows') e), 'every row carries pair_move_id and pair_number (null when there is no counterpart)');
  return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') e where e ->> 'pair_move_id' is null), 1, 'exactly one row has no counterpart: the write-off that was not reversed');
  return next is((select string_agg(e ->> 'kind' || ':' || (e ->> 'reason'), ',') from jsonb_array_elements(v -> 'rows') e where e ->> 'pair_move_id' is null), 'write_off:expired', '... the expired one');
  return next ok((select bool_and(o ->> 'pair_move_id' = e ->> 'move_id' and o ->> 'move_id' = e ->> 'pair_move_id' and o ->> 'number' = e ->> 'pair_number' and e ->> 'number' = o ->> 'pair_number' and o ->> 'kind' <> e ->> 'kind')
                    from jsonb_array_elements(v -> 'rows') e join jsonb_array_elements(v -> 'rows') o on o ->> 'move_id' = e ->> 'pair_move_id'),
    'the pairing is symmetric: each row names the move and the document number of its counterpart, and they are of opposite kinds');
  return next ok((select bool_and(e ->> 'kind' = 'reversal' and e ->> 'pair_number' like 'ADJ-%' or e ->> 'kind' = 'write_off' and e ->> 'pair_number' like 'ADR-%')
                    from jsonb_array_elements(v -> 'rows') e where e ->> 'pair_number' is not null), 'a reversal names the ADJ number it reverses, a write-off the ADR number that reversed it');
  -- a window that holds only the reversals: the counterpart is still named (it is outside the window)
  v := tests.ir_call(u, c, 'report_write_offs', jsonb_build_object('reason', 'lost'));
  return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') e where e ->> 'pair_move_id' is not null), 2, 'filtered by reason: both halves of the pair still name each other');
  -- no cost view: the pair keys are quantities' bookkeeping, not values
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_write_offs');
  return next ok((select bool_and(e ? 'pair_move_id') from jsonb_array_elements(v -> 'rows') e) and not tests.fx_has_value(v), 'a storekeeper sees the pairing too, and still no value key');
end $$;

-- ------------------------------------------------------------------ 05 count differences: the cost difference and rounding of a line (cost view only)
create or replace function tests.test_fx2_05_count_cost_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('fx2e@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; x uuid; res jsonb;
  a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't');
begin
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 14), tests.cn_l(t, 4, tests.tr_k(r, 'b1'))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_count_post(c, x);
  v := tests.ir_call(u, c, 'report_count_differences');
  return next ok((select bool_and(e ? 'value' and e ? 'cost_diff_amount' and e ? 'rounding_amount') from jsonb_array_elements(v -> 'rows') e), 'a caller with inventory.cost.view: each row has value, cost_diff_amount and rounding_amount');
  perform tests.as_postgres();
  return next is((select jsonb_agg(jsonb_build_array(kc.cost_amount, kc.cost_diff_amount, kc.rounding_amount) order by i.code collate "C")
                    from public.stock_moves m join public.stock_move_costs kc on kc.company_id = m.company_id and kc.move_id = m.id
                    join public.items i on i.id = m.item_id where m.source_type = 'stock_count' and m.source_id = x and m.move_type = 'count_adjust'),
                  (select jsonb_agg(jsonb_build_array((e ->> 'value')::numeric, (e ->> 'cost_diff_amount')::numeric, (e ->> 'rounding_amount')::numeric) order by e ->> 'code' collate "C")
                     from jsonb_array_elements(v -> 'rows') e),
    '... and they are the engine''s figures of the line''s count_adjust move');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_count_differences');
  return next ok(jsonb_array_length(v -> 'rows') = 2 and not tests.fx_has_value(v), 'a storekeeper: the same rows, none of the keys');
end $$;

-- ------------------------------------------------------------------ 06 the base unit moves to a unit the item already holds
create or replace function tests.test_fx2_06_base_unit_already_held()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('fx2f@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  un uuid; un2 uuid; i1 uuid; e jsonb;
begin
  perform tests.set_claims(u);
  un := (public.unit_upsert(c, '{"name_ar":"وحدة أ"}'::jsonb) ->> 'id')::uuid;
  un2 := (public.unit_upsert(c, '{"name_ar":"وحدة ب"}'::jsonb) ->> 'id')::uuid;
  i1 := (public.item_upsert(c, tests.inv_item('BU1', p, jsonb_build_object('units', jsonb_build_array(
           jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', '[]'::jsonb), jsonb_build_object('unit_id', un, 'factor', 1, 'barcodes', '[]'::jsonb))))) ->> 'id')::uuid;
  perform public.item_upsert(c, jsonb_build_object('id', i1, 'is_active', false));
  perform public.unit_upsert(c, jsonb_build_object('id', un, 'is_active', false));
  -- the item holds the (now inactive) unit: making it the base unit is not a new reference
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', i1, 'base_unit_id', un, 'units', jsonb_build_array(
         jsonb_build_object('unit_id', un, 'factor', 1, 'barcodes', '[]'::jsonb), jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', '[]'::jsonb)))));
  return next ok(e is null, 'the base unit moves to an inactive unit the item already holds (not a new reference)');
  -- a unit the item does not hold is still refused
  perform public.unit_upsert(c, jsonb_build_object('id', un2, 'is_active', false));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', i1, 'base_unit_id', un2, 'units', jsonb_build_array(
         jsonb_build_object('unit_id', un2, 'factor', 1, 'barcodes', '[]'::jsonb)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"base_unit_id","code":"inactive"},{"field":"units[0].unit_id","code":"inactive"}]'::jsonb, 'an inactive unit the item does not hold is refused as before');
end $$;

-- ------------------------------------------------------------------ 07 the count-difference report's cost lookup is one join, not a walk of the count's moves per line
create or replace function tests.test_fx2_07_count_cost_lookup_is_set_based()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('fx2g@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); u uuid := tests.tr_k(r, 'user');
  v_ids uuid[]; x uuid; v jsonb; m jsonb; v_src bigint; v_line bigint; t_src oid := 'public.stock_moves_source_idx'::regclass; t_line oid;
begin
  return next ok(to_regclass('public.stock_moves_line_idx') is not null, 'the index on (company_id, source_line_id) for the count, write-off and reversal moves exists');
  v_ids := tests.cn_bulk(r, 'w', 'QL', 600);
  x := tests.cn_start(r, 'km_u', 'w');
  perform tests.cn_record_all(r, x, v_ids);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.stock_count_post(c, x);
  m := tests.cn_money(c, x);
  perform tests.as_postgres();
  analyze public.stock_moves; analyze public.stock_move_costs;
  perform tests.as_user(u);
  v_src := pg_stat_get_xact_tuples_returned(t_src);
  v := public.report_count_differences(c, '{}'::jsonb);
  v_src := pg_stat_get_xact_tuples_returned(t_src) - v_src;
  return next is(jsonb_array_length(v -> 'rows'), 600, '600 differences in the report');
  return next is((v -> 'totals' ->> 'gain_value')::numeric, (m ->> 'gains')::numeric, 'the gain value is the engine''s sum');
  return next is(- (v -> 'totals' ->> 'loss_value')::numeric, (m ->> 'losses')::numeric, '... and so is the loss value');
  return next ok(v_src < 1200, format('the report did not read the count''s moves once per line through stock_moves_source_idx (%s tuples; a per-line walk reads about 180000)', v_src));
end $$;

-- ------------------------------------------------------------------ 08 the import's lock: the inactive rows are counted ABOVE the FOR SHARE (I-A)
create or replace function tests.test_fx2_08_import_lock_not_filtered_below()
returns setof text language plpgsql as $$
declare v_src text;
begin
  select p.prosrc into v_src from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'import_items_apply';
  return next ok(v_src ~* 'for share', 'import_items_apply locks the referenced categories and units FOR SHARE');
  return next ok(v_src !~* 'for\s+share\)\s*s\s+where', 'no filter on the locked rows outside the locked subquery (the planner would push it below the lock: no active row would be locked)');
  return next ok(v_src ~* 'filter\s*\(\s*where\s+not\s+s\.is_active', 'the inactive rows are counted by an aggregate FILTER above the lock');
end $$;
