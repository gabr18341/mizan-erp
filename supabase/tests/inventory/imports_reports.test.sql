-- T003 Task 8: item import and the inventory reports (migration 20261218000011).
-- RPCs: import_items_validate / import_items_apply (catalog data only: items, units, barcodes, prices, never stock), item_category_upsert,
-- unit_upsert, report_stock_balances, report_stock_valuation, report_item_card, report_low_stock, report_expiry, report_negative_stock,
-- report_goods_in_transit. report_slow_moving needs sales (T004): blocked, not stubbed.
-- Uses tests.acc_new_company (accounts.test.sql), tests.inv_new / inv_err / inv_verrs / inv_item (catalog.test.sql), tests.stk_* (stock_engine.test.sql),
-- tests.tr_* (transfers.test.sql) and tests.ad_* (adjustments.test.sql); every helper is created before any test runs. The helpers here are
-- plpgsql so the file loads before the functions exist (RED run).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- an import row: code, name, base unit, plus extra keys
create or replace function tests.ii_row(p_code text, p_unit text default 'حبة', p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql immutable as $$
begin
  return jsonb_build_object('code', p_code, 'name_ar', 'صنف ' || p_code, 'base_unit', p_unit) || coalesce(p_extra, '{}'::jsonb);
end $$;

-- n distinct rows of the shape a real file has: a category, units, a barcode, two prices, a tax-less item
create or replace function tests.ii_rows(p_n int, p_prefix text default 'BULK')
returns jsonb language plpgsql immutable as $$
begin
  return (select jsonb_agg(tests.ii_row(p_prefix || lpad(g::text, 5, '0'), 'حبة', jsonb_build_object(
            'category', 'تصنيف ' || (g % 10), 'units', 'كرتونة:12', 'barcodes', '62210' || lpad(g::text, 8, '0'),
            'price_retail', 10 + g, 'price_wholesale', 9 + g, 'min_stock', 5)))
            from generate_series(1, p_n) g);
end $$;

-- a company for the import: the onboarded one (price lists, units) plus the user; {user, company, ...}
create or replace function tests.ii_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.inv_new(p_email);
begin
  return r;
end $$;

-- everything the import must not touch besides the catalog: moves, balances, costs, entries
create or replace function tests.ii_stock_written(p_company uuid)
returns text language plpgsql as $$
declare v text; v_role text := current_setting('role'); v_claims text := current_setting('request.jwt.claims', true);
begin
  perform tests.as_postgres();
  select (select count(*) from public.stock_moves where company_id = p_company)::text || '/'
      || (select count(*) from public.stock_balances where company_id = p_company)::text || '/'
      || (select count(*) from public.item_costs where company_id = p_company)::text || '/'
      || (select count(*) from public.journal_entries where company_id = p_company)::text || '/'
      || (select count(*) from public.batches where company_id = p_company)::text into v;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  perform set_config('role', v_role, true);
  return v;
end $$;

-- the catalog counts: items/units/barcodes/prices/categories/units table/import jobs
create or replace function tests.ii_cat_written(p_company uuid)
returns text language plpgsql as $$
declare v text; v_role text := current_setting('role'); v_claims text := current_setting('request.jwt.claims', true);
begin
  perform tests.as_postgres();
  select (select count(*) from public.items where company_id = p_company)::text || '/'
      || (select count(*) from public.item_units where company_id = p_company)::text || '/'
      || (select count(*) from public.item_barcodes where company_id = p_company)::text || '/'
      || (select count(*) from public.item_prices where company_id = p_company)::text || '/'
      || (select count(*) from public.item_categories where company_id = p_company)::text || '/'
      || (select count(*) from public.units where company_id = p_company)::text || '/'
      || (select count(*) from public.import_jobs where company_id = p_company)::text into v;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  perform set_config('role', v_role, true);
  return v;
end $$;

-- the keys that carry a cost: none may appear anywhere in a result that must not show cost
create or replace function tests.ir_has_cost_key(p jsonb)
returns boolean language plpgsql immutable as $$
begin
  return p::text ~ '"(avg_cost_base|last_cost_base|unit_cost_base|cost_amount|cost_diff_amount|stock_value_base|rounding_amount|value|avg_cost|last_cost|unit_cost|in_transit_value)"';
end $$;

-- a report call as a user, as JSON; p_name is the function, p_filters the filter object
create or replace function tests.ir_call(p_user uuid, p_company uuid, p_name text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(p_user);
  execute format('select public.%I(%L, %L::jsonb)', p_name, p_company, p_filters) into v;
  return v;
end $$;

create or replace function tests.ir_err(p_user uuid, p_company uuid, p_name text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(p_user);
  return tests.inv_err(format('select public.%I(%L, %L::jsonb)', p_name, p_company, p_filters));
end $$;

-- the report fixture (over tests.tr_new): A1 in W (MAIN) 12.5 @ V 197.10 and in WB (B) 4 @ 80; B1 (carton = 12) in W 48.5, V 112.39;
-- T1 (batches) in W: L1 (expires in 20 days) 5, L2 (in 45 days) 6, L3 (3 days ago) 2, all at 3; C1 none.
-- adds: lim_u = a branch manager limited to B (holds inventory.cost.view), lim_m its member. {tr_new..., b1, b2, b3, lim_u, lim_m}
create or replace function tests.ir_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.tr_new(p_email);
  c uuid := tests.tr_k(r, 'company');
  v_b1 uuid; v_b2 uuid; v_b3 uuid; v_lu uuid; v_lm uuid;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'wb', 'a', 4, 20);
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.tr_stock(r, 'w', 'bi', 18.5, 2.7777);
  v_b1 := tests.stk_batch(c, tests.tr_k(r, 't'), 'L1', tests.jv_today() + 20);
  v_b2 := tests.stk_batch(c, tests.tr_k(r, 't'), 'L2', tests.jv_today() + 45);
  v_b3 := tests.stk_batch(c, tests.tr_k(r, 't'), 'L3', tests.jv_today() - 3);
  perform tests.tr_stock(r, 'w', 't', 5, 3, v_b1);
  perform tests.tr_stock(r, 'w', 't', 6, 3, v_b2);
  perform tests.tr_stock(r, 'w', 't', 2, 3, v_b3);
  perform tests.as_postgres();
  v_lu := tests.create_user('lim.' || p_email);
  v_lm := tests.add_member(c, v_lu, 'branch_manager', array['B']);
  return r || jsonb_build_object('b1', v_b1, 'b2', v_b2, 'b3', v_b3, 'lim_u', v_lu, 'lim_m', v_lm);
end $$;

-- a stock move with a date through the simulated document (posts its entry)
create or replace function tests.ir_doc(p_company uuid, p_wh uuid, p_item uuid, p_q numeric, p_cost numeric, p_at timestamptz)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  r := tests.stk_move(p_company, (select branch_id from public.warehouses where id = p_wh), p_wh, p_item, null, p_q, p_cost, null, p_at);
  perform tests.stk_post(p_company, (select branch_id from public.warehouses where id = p_wh), r, case when (r ->> 'cost_amount')::numeric > 0 then 'opening_balance' else 'cogs' end);
  return r;
end $$;

-- the rows of a report result as 'a|b' strings
create or replace function tests.ir_rows(p jsonb, p_keys text[] default array['code', 'warehouse_code', 'batch_no'], p_array text default 'rows')
returns text language plpgsql immutable as $$
begin
  return coalesce((select string_agg(
            (select string_agg(coalesce(e.value ->> k, '~'), '|' order by ord) from unnest(p_keys) with ordinality kk(k, ord)), ',' order by n)
          from jsonb_array_elements(p -> p_array) with ordinality e(value, n)), '');
end $$;

-- ================================================================== IMPORT
-- ------------------------------------------------------------------ 01 three good rows: everything the file describes is created, no stock
create or replace function tests.test_ii_01_three_rows_create_the_catalog()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii01@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  v_res jsonb; v_rows jsonb; v_tax uuid; v_job uuid; v_i1 uuid; v_before text;
begin
  perform tests.as_postgres();
  insert into public.taxes (company_id, name_ar, rate) values (c, 'ضريبة القيمة المضافة', 15) returning id into v_tax;
  v_before := tests.ii_stock_written(c);
  v_rows := jsonb_build_array(
    tests.ii_row('IMP1', 'كيس', jsonb_build_object('category', 'مواد غذائية', 'units', 'كرتونة:24;شوال:50', 'barcodes', '6221000000011;6221000000028',
      'price_currency', 'SDG', 'price_retail', 1500.5, 'price_wholesale', 1400, 'tax', 'ضريبة القيمة المضافة', 'min_stock', 10, 'track_batches', true)),
    tests.ii_row('IMP2', 'كيلو', jsonb_build_object('category', 'مواد غذائية', 'is_weighed', true, 'scale_code', '00042', 'price_currency', 'USD', 'price_retail', '3.25')),
    tests.ii_row('IMP3', 'حبة'));
  perform tests.set_claims(u);
  v_res := public.import_items_apply(c, v_rows);
  v_job := (v_res ->> 'id')::uuid;
  perform tests.as_postgres();
  select id into v_i1 from public.items where company_id = c and code = 'IMP1';

  return next is(v_res - 'id', jsonb_build_object('status', 'applied', 'rows', 3, 'items', 3, 'categories', 1, 'units', 2, 'barcodes', 2, 'prices', 3, 'warnings', '[]'::jsonb),
    'the result counts rows, items, new categories (1), new units (2: كيس, شوال), barcodes (2) and prices (3)');
  return next is((select count(*)::int from public.items where company_id = c), 3, 'three items');
  return next is((select string_agg(code, ',' order by code collate "C") from public.items where company_id = c), 'IMP1,IMP2,IMP3', '... with their codes');
  return next is((select kind from public.items where company_id = c and code = 'IMP1'), 'stock', 'a stock item');
  return next is((select jsonb_build_array(i.track_batches, i.min_stock, i.price_currency, i.tax_id is not null, i.is_active)
                    from public.items i where i.id = v_i1), jsonb_build_array(true, 10, 'SDG', true, true), 'IMP1: batches tracked, min stock 10, SDG, taxed, active');
  return next is((select jsonb_build_array(i.is_weighed, i.scale_code, i.price_currency) from public.items i where i.company_id = c and i.code = 'IMP2'),
    jsonb_build_array(true, '42', 'USD'), 'IMP2: weighed with the canonical scale code (00042 = 42), priced in USD');
  return next is((select count(*)::int from public.item_categories where company_id = c and name_ar = 'مواد غذائية' and parent_id is null), 1,
    'the category was created once (two rows name it), at the top level');
  return next is((select c2.name_ar from public.items i join public.item_categories c2 on c2.company_id = i.company_id and c2.id = i.category_id
                   where i.company_id = c and i.code = 'IMP2'), 'مواد غذائية', 'the items point to it');
  return next is((select category_id from public.items where company_id = c and code = 'IMP3'), null, 'a row without a category has none');
  return next is((select count(*)::int from public.units where company_id = c and name_ar in ('كيس', 'شوال')), 2, 'the missing units were created');
  return next is((select string_agg(u2.name_ar || ':' || iu.factor::numeric(20,2)::text, ',' order by iu.factor, u2.name_ar collate "C")
                    from public.item_units iu join public.units u2 on u2.company_id = iu.company_id and u2.id = iu.unit_id where iu.item_id = v_i1),
    'كيس:1.00,كرتونة:24.00,شوال:50.00', 'IMP1 units: the base unit (factor 1) and the two listed');
  return next is((select u2.name_ar from public.items i join public.units u2 on u2.company_id = i.company_id and u2.id = i.base_unit_id where i.id = v_i1), 'كيس', 'the base unit is كيس');
  return next is((select count(*)::int from public.item_units where company_id = c), 5, 'five item units in all (3 + 1 + 1)');
  return next is((select string_agg(b.barcode, ',' order by b.barcode collate "C") from public.item_barcodes b join public.item_units iu on iu.id = b.item_unit_id
                   where b.item_id = v_i1 and iu.factor = 1), '6221000000011,6221000000028', 'the barcodes belong to the base unit');
  return next is((select string_agg(l.name_ar || ':' || ip.price::text, ',' order by l.name_ar collate "C")
                    from public.item_prices ip join public.price_lists l on l.company_id = ip.company_id and l.id = ip.price_list_id
                   where ip.item_id = v_i1), 'جملة:1400.0000,قطاعي:1500.5000', 'IMP1 prices: retail in the default list, wholesale in جملة');
  return next is((select ip.price from public.item_prices ip where ip.item_id = (select id from public.items where company_id = c and code = 'IMP2')), 3.25::numeric,
    'a numeric string price is accepted (3.25)');
  return next is((select ip.item_unit_id from public.item_prices ip where ip.item_id = v_i1 limit 1),
    (select iu.id from public.item_units iu where iu.item_id = v_i1 and iu.factor = 1), 'prices are of the base unit');

  return next is((select jsonb_build_array(j.kind, j.status, j.row_count, j.created_by) from public.import_jobs j where j.id = v_job),
    jsonb_build_array('items', 'applied', 3, u), 'one import_jobs row: kind items, applied, 3 rows, the user');
  return next is((select count(*)::int from public.import_jobs where company_id = c), 1, '... and only one');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'import_items_apply' and record_id = v_job), 1, 'an audit event import_items_apply');
  return next is((select (new_data ->> 'rows')::int from audit.log where company_id = c and action = 'import_items_apply' and record_id = v_job), 3, '... that names the row count');

  -- the import creates catalog data only: no stock, no cost, no entry
  return next is(tests.ii_stock_written(c), v_before, 'no stock move, balance, cost row, batch or journal entry was written');
  return next is((select count(*)::int from public.item_costs where company_id = c), 0, '... item_costs is empty');
end $$;

-- ------------------------------------------------------------------ 02 validate: same checks, writes nothing
create or replace function tests.test_ii_02_validate_writes_nothing()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii02@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  v jsonb; v_before text;
begin
  v_before := tests.ii_cat_written(c);
  perform tests.set_claims(u);
  v := public.import_items_validate(c, jsonb_build_array(
         tests.ii_row('V1', 'كيس', jsonb_build_object('category', 'جديد', 'units', 'كرتونة:6;علبة:3', 'barcodes', 'V-1;V-2', 'price_retail', 5)),
         tests.ii_row('V2')));
  return next is(v ->> 'valid', 'true', 'valid');
  return next is(v -> 'errors', '[]'::jsonb, 'no errors');
  return next is(jsonb_build_array((v ->> 'rows')::int, (v ->> 'items')::int, (v ->> 'categories')::int, (v ->> 'units')::int, (v ->> 'barcodes')::int, (v ->> 'prices')::int),
    jsonb_build_array(2, 2, 1, 2, 2, 1), 'it reports what apply would create: 2 items, 1 category, 2 units (كيس, علبة), 2 barcodes, 1 price');
  return next is(tests.ii_cat_written(c), v_before, 'validate wrote nothing (items, units, barcodes, prices, categories, units table, jobs)');
  -- a bad row: valid false with the row errors, no raise
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('V1'), tests.ii_row('V1')));
  return next is(v ->> 'valid', 'false', 'a repeated code: valid false');
  return next is(v -> 'errors', '[{"row":2,"field":"code","code":"duplicate_row"}]'::jsonb, '... {row 2, code, duplicate_row}');
end $$;

-- ------------------------------------------------------------------ 03 the row errors, exactly (row numbers from 1)
create or replace function tests.test_ii_03_row_errors()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii03@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  p uuid := (r ->> 'piece')::uuid; v_cat1 uuid; v_cat2 uuid; v_cat3 uuid; v_inactive uuid; v jsonb; v_rows jsonb;
begin
  perform tests.set_claims(u);
  -- existing: item EX (barcode 'EXBAR', scale code 123), two categories named 'مكرر' under different parents, an inactive category
  perform public.item_upsert(c, tests.inv_item('EX', p, jsonb_build_object('is_weighed', true, 'scale_code', '123',
            'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', jsonb_build_array('EXBAR'))))));
  v_cat1 := (public.item_category_upsert(c, '{"name_ar":"أب 1"}'::jsonb) ->> 'id')::uuid;
  v_cat2 := (public.item_category_upsert(c, '{"name_ar":"أب 2"}'::jsonb) ->> 'id')::uuid;
  perform public.item_category_upsert(c, jsonb_build_object('name_ar', 'مكرر', 'parent_id', v_cat1));
  perform public.item_category_upsert(c, jsonb_build_object('name_ar', 'مكرر', 'parent_id', v_cat2));
  v_inactive := (public.item_category_upsert(c, '{"name_ar":"معطل"}'::jsonb) ->> 'id')::uuid;
  perform public.item_category_upsert(c, jsonb_build_object('id', v_inactive, 'is_active', false));
  v_rows := jsonb_build_array(
    tests.ii_row('OK1'),                                                                                                  -- 1: fine
    tests.ii_row('X2', 'حبة', '{"foo":1}'),                                                                               -- 2: unknown key
    '{"name_ar":"بلا رمز","base_unit":"حبة"}'::jsonb,                                                                     -- 3: no code
    tests.ii_row('ex'),                                                                                                   -- 4: the code exists (any case)
    tests.ii_row('ok1'),                                                                                                  -- 5: the code of row 1 (any case)
    tests.ii_row('X6', 'حبة', '{"units":"كرتونة:24;كرتونة:12"}'),                                                         -- 6: a unit twice
    tests.ii_row('X7', 'حبة', '{"units":"كرتونة:0"}'),                                                                    -- 7: factor 0
    tests.ii_row('X8', 'حبة', '{"units":"كرتونة"}'),                                                                      -- 8: no factor
    tests.ii_row('X9', 'حبة', '{"units":"حبة:2"}'),                                                                       -- 9: the base unit with another factor
    tests.ii_row('X10', 'حبة', '{"category":"مكرر"}'),                                                                    -- 10: two categories of that name
    tests.ii_row('X11', 'حبة', '{"category":"معطل"}'),                                                                    -- 11: an inactive category
    tests.ii_row('X12', 'حبة', '{"price_currency":"EUR"}'),                                                               -- 12: currency
    tests.ii_row('X13', 'حبة', '{"barcodes":"EXBAR"}'),                                                                   -- 13: barcode exists
    tests.ii_row('X14', 'حبة', '{"barcodes":"SHARED"}'),                                                                  -- 14: first use of SHARED
    tests.ii_row('X15', 'حبة', '{"barcodes":"SHARED;Q"}'),                                                                -- 15: SHARED again
    tests.ii_row('X16', 'حبة', '{"is_weighed":true}'),                                                                    -- 16: weighed without a scale code
    tests.ii_row('X17', 'حبة', '{"scale_code":"77"}'),                                                                    -- 17: scale code without weighed
    tests.ii_row('X18', 'حبة', '{"is_weighed":true,"scale_code":"00123"}'),                                               -- 18: scale code 123 exists (canonical)
    tests.ii_row('X19', 'حبة', '{"is_weighed":true,"scale_code":"abc"}'),                                                 -- 19: bad scale code
    tests.ii_row('X20', 'حبة', '{"tax":"لا توجد"}'),                                                                      -- 20: unknown tax
    tests.ii_row('X21', 'حبة', '{"track_batches":"maybe"}'),                                                               -- 21: not a boolean
    tests.ii_row('X22', 'حبة', '{"min_stock":-1}'),                                                                       -- 22: negative
    tests.ii_row('X23', 'حبة', '{"price_retail":"abc"}'),                                                                 -- 23: not a number
    '{"code":"X24","base_unit":"حبة"}'::jsonb,                                                                            -- 24: no name
    '{"code":"X25","name_ar":"س"}'::jsonb,                                                                                -- 25: no base unit
    tests.ii_row('X26', 'حبة', '{"is_weighed":true,"scale_code":"5"}'),                                                    -- 26: scale code 5 ...
    tests.ii_row('X27', 'حبة', '{"is_weighed":true,"scale_code":"005"}'),                                                  -- 27: ... and 005 is the same
    '5'::jsonb);                                                                                                          -- 28: not an object
  v := public.import_items_validate(c, v_rows);
  return next is(v ->> 'valid', 'false', 'invalid');
  return next is(v -> 'errors', $j$[
    {"row":2,"field":"foo","code":"unknown"},
    {"row":3,"field":"code","code":"required"},
    {"row":4,"field":"code","code":"duplicate"},
    {"row":5,"field":"code","code":"duplicate_row"},
    {"row":6,"field":"units","code":"duplicate"},
    {"row":7,"field":"units","code":"invalid"},
    {"row":8,"field":"units","code":"invalid"},
    {"row":9,"field":"units","code":"base_factor"},
    {"row":10,"field":"category","code":"ambiguous"},
    {"row":11,"field":"category","code":"inactive"},
    {"row":12,"field":"price_currency","code":"invalid"},
    {"row":13,"field":"barcodes","code":"duplicate"},
    {"row":15,"field":"barcodes","code":"duplicate_row"},
    {"row":16,"field":"scale_code","code":"required"},
    {"row":17,"field":"scale_code","code":"not_allowed"},
    {"row":18,"field":"scale_code","code":"duplicate"},
    {"row":19,"field":"scale_code","code":"invalid"},
    {"row":20,"field":"tax","code":"not_found"},
    {"row":21,"field":"track_batches","code":"invalid"},
    {"row":22,"field":"min_stock","code":"invalid"},
    {"row":23,"field":"price_retail","code":"invalid"},
    {"row":24,"field":"name_ar","code":"required"},
    {"row":25,"field":"base_unit","code":"required"},
    {"row":27,"field":"scale_code","code":"duplicate_row"},
    {"row":28,"field":"row","code":"invalid"}]$j$::jsonb, 'every row error, exactly (row, field, code), ordered by row');
  -- apply of the same payload raises VALIDATION_FAILED with the same list and writes nothing
  return next is(tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, v_rows)) -> 'detail' -> 'errors', v -> 'errors',
    'apply refuses the same payload with the same errors');
  return next is((select count(*)::int from public.items where company_id = c), 1, '... and wrote no item');
  return next is((select count(*)::int from public.import_jobs where company_id = c), 0, '... and no job');
end $$;

-- ------------------------------------------------------------------ 04 a unit given twice is a row error (plan test), by name or by english name
create or replace function tests.test_ii_04_duplicate_unit_is_a_row_error()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii04@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; v jsonb;
begin
  perform tests.set_claims(u);
  perform public.unit_upsert(c, '{"name_ar":"صندوق","name_en":"Box"}'::jsonb);
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('D1', 'حبة', '{"units":"صندوق:10;Box:20"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"units","code":"duplicate"}]'::jsonb, 'the same unit by its arabic and its english name: duplicate');
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('D2', 'حبة', '{"units":"صندوق:10;حبة:1"}')));
  return next is(v ->> 'valid', 'true', 'the base unit listed with factor 1 is accepted');
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('D3', 'Box', '{"units":"صندوق:10"}')));
  return next is(v -> 'errors', '[{"row":1,"field":"units","code":"duplicate"}]'::jsonb, 'the base unit named again in the list under its other name: duplicate');
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('D4', 'Box')));
  return next is(v ->> 'valid', 'true', 'a unit found by its english name (case-insensitive) is used, not created');
  return next is((v ->> 'units')::int, 0, '... nothing to create');
end $$;

-- ------------------------------------------------------------------ 05 permissions, subscription, shape
create or replace function tests.test_ii_05_permissions_and_shape()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('ii05@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; v_before text; v_ro uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P1'))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.items.manage')), 'a cashier cannot apply');
  e := tests.inv_err(format($q$select public.import_items_validate(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P1'))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... nor validate');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P1'))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a storekeeper cannot apply');
  perform tests.as_user(gen_random_uuid());
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P1'))));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger is refused');
  -- the owner grants a branch manager inventory.items.manage but not inventory.prices.manage (R8): rows with prices need the second
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.items.manage', true);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P2', 'حبة', '{"price_retail":5}'))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.prices.manage')),
    'a file with prices needs inventory.prices.manage too');
  e := tests.inv_err(format($q$select public.import_items_validate(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P2', 'حبة', '{"price_retail":5}'))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... validate tells the same');
  return next is((public.import_items_apply(c, jsonb_build_array(tests.ii_row('P3'))) ->> 'items')::int, 1, 'a file without prices needs only items.manage');

  -- shape
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"rows","code":"invalid"}]'::jsonb, 'an empty array');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, '{"x":1}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"rows","code":"invalid"}]'::jsonb, 'an object without rows or request_id');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, '"x"'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"rows","code":"invalid"}]'::jsonb, 'a string');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('rows', jsonb_build_array(tests.ii_row('P4')), 'oops', 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"oops","code":"unknown"}]'::jsonb, 'an unknown key of the object form');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('rows', jsonb_build_array(tests.ii_row('P4')), 'request_id', 'nope')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"invalid"}]'::jsonb, 'a bad request_id');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('rows', jsonb_build_array(tests.ii_row('P4')), 'file_name', repeat('x', 201))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"file_name","code":"invalid"}]'::jsonb, 'a file name over 200 characters');
  return next is(public.import_items_apply(c, jsonb_build_object('rows', jsonb_build_array(tests.ii_row('P4')), 'file_name', 'items.xlsx')) ->> 'status', 'applied',
    'the object form with a file name');
  return next is((select file_name from public.import_jobs where company_id = c and row_count = 1 order by created_at desc limit 1), 'items.xlsx', '... the job keeps it');

  -- a read-only company: validate reads, apply is refused
  perform tests.as_postgres();
  update public.companies set status = 'suspended' where id = c;
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('P5'))));
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a read-only company cannot apply');
  return next is(public.import_items_validate(c, jsonb_build_array(tests.ii_row('P5'))) ->> 'valid', 'true', '... validate still reads');
end $$;

-- ------------------------------------------------------------------ 06 a price list that is missing or off
create or replace function tests.test_ii_06_price_lists()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii06@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; v jsonb;
begin
  perform tests.set_claims(u);
  perform public.price_list_upsert(c, jsonb_build_object('id', (r ->> 'wholesale')::uuid, 'is_active', false));
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('L1', 'حبة', '{"price_wholesale":5}'), tests.ii_row('L2', 'حبة', '{"price_retail":5}')));
  return next is(v -> 'errors', '[{"row":1,"field":"price_wholesale","code":"no_price_list"}]'::jsonb, 'an inactive wholesale list: price_wholesale/no_price_list; retail goes to the default list');
  perform public.price_list_upsert(c, jsonb_build_object('id', (r ->> 'wholesale')::uuid, 'is_active', true, 'name_ar', 'جملة الجملة'));
  v := public.import_items_validate(c, jsonb_build_array(tests.ii_row('L1', 'حبة', '{"price_wholesale":5}')));
  return next is(v -> 'errors', '[{"row":1,"field":"price_wholesale","code":"no_price_list"}]'::jsonb, 'a list that is not named جملة: no_price_list');
end $$;

-- ------------------------------------------------------------------ 07 the row cap, before any work; 500 rows well inside 5 seconds
create or replace function tests.test_ii_07_cap_and_speed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii07@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  e jsonb; v_t0 timestamptz; v_ms numeric; v_max int; v_res jsonb; v_before text;
begin
  perform tests.set_claims(u);
  v_before := tests.ii_cat_written(c);
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, tests.ii_rows(2001)));
  v_max := (e -> 'detail' -> 'errors' -> 0 ->> 'max')::int;
  return next is((e -> 'detail' -> 'errors' -> 0) - 'max', '{"field":"rows","code":"too_many_rows"}'::jsonb, 'too many rows: {field rows, code too_many_rows, max}');
  return next is(v_max, 2000, '... the cap is 2000');
  e := tests.inv_err(format($q$select public.import_items_validate(%L, %L::jsonb)$q$, c, tests.ii_rows(2001)));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'too_many_rows', 'validate has the same cap');
  return next is(tests.ii_cat_written(c), v_before, 'nothing was written');

  v_t0 := clock_timestamp();
  v_res := public.import_items_apply(c, tests.ii_rows(500));
  v_ms := extract(epoch from clock_timestamp() - v_t0) * 1000;
  return next is((v_res ->> 'items')::int, 500, '500 rows applied');
  return next ok(v_ms < 5000, format('... in %s ms (< 5000)', round(v_ms)));
  return next is((select count(*)::int from public.item_barcodes where company_id = c), 500, '500 barcodes');
  return next is((select count(*)::int from public.item_prices where company_id = c), 1000, '1000 prices (retail and wholesale)');
  return next is((select count(*)::int from public.item_units where company_id = c), 1000, '1000 item units (base and carton)');
  return next is((select count(*)::int from public.item_categories where company_id = c), 10, 'ten categories, each created once');
end $$;

-- ------------------------------------------------------------------ 08 request_id: replay, other user, other rows
create or replace function tests.test_ii_08_request_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii08@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  v_req uuid := gen_random_uuid(); v_rows jsonb := jsonb_build_array(tests.ii_row('R1'), tests.ii_row('R2'));
  a jsonb; b jsonb; e jsonb; v_before text; v_o2 uuid; v_hits int;
begin
  perform tests.set_claims(u);
  a := public.import_items_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  return next is(a ->> 'items', '2', 'the first call applies');
  v_before := tests.ii_cat_written(c);
  select count(*)::int into v_hits from private.rate_hits where key like '%import_items_apply%';
  b := public.import_items_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  return next is(b, a || '{"replayed":true}'::jsonb, 'the same request_id, rows and user: the stored result with replayed true');
  return next is(tests.ii_cat_written(c), v_before, '... nothing written');
  return next is((select count(*)::int from private.rate_hits where key like '%import_items_apply%'), v_hits, '... and the replay is not counted against the rate limit');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_req, 'rows', jsonb_build_array(tests.ii_row('R1')))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'other rows with that request_id: request_id/conflict');
  perform tests.as_postgres();
  v_o2 := tests.create_user('ii08b@x.test');
  perform tests.add_member(c, v_o2, 'owner', null);
  perform tests.set_claims(v_o2);
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_req, 'rows', v_rows)));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'another user with that request_id: DUPLICATE {field request_id}');
  -- without a request_id a second submit finds the codes taken: nothing doubles
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, v_rows));
  return next is(e -> 'detail' -> 'errors', '[{"row":1,"field":"code","code":"duplicate"},{"row":2,"field":"code","code":"duplicate"}]'::jsonb, 'without a request_id a double submit is refused row by row (duplicate)');
  return next is((select count(*)::int from public.items where company_id = c), 2, '... still two items');
end $$;

-- ------------------------------------------------------------------ 09 RLS and grants of import_jobs
create or replace function tests.test_ii_09_import_jobs_rls()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('ii09@x.test'); c uuid := tests.tr_k(r, 'company'); v_job uuid; e jsonb;
  r2 jsonb := tests.ii_new('ii09b@x.test');
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_job := (public.import_items_apply(c, jsonb_build_array(tests.ii_row('J1'))) ->> 'id')::uuid;
  return next is((select count(*)::int from public.import_jobs where id = v_job), 1, 'the owner reads the job');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.import_jobs), 0, 'a cashier reads no job');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.import_jobs), 0, 'a storekeeper reads no job');
  perform tests.as_user((r2 ->> 'user')::uuid);
  return next is((select count(*)::int from public.import_jobs), 0, 'another company''s owner reads none');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$insert into public.import_jobs (company_id, kind, status, row_count, rows_hash) values (%L, 'items', 'applied', 1, repeat('a', 32))$q$, c));
  return next ok(e is not null, 'no direct insert for an API role');
  e := tests.inv_err(format($q$update public.import_jobs set status = 'failed' where id = %L$q$, v_job));
  return next ok(e is not null, 'no direct update');
  perform tests.as_postgres();
  return next ok(has_function_privilege('authenticated', 'public.import_items_apply(uuid,jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.import_items_apply(uuid,jsonb)', 'execute'), 'import_items_apply: authenticated yes, anon no');
  return next ok(has_function_privilege('authenticated', 'public.import_items_validate(uuid,jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.import_items_validate(uuid,jsonb)', 'execute'), 'import_items_validate: authenticated yes, anon no');
  return next is((select max_hits from private.rate_limit_rules where scope = 'rpc:import_*_apply'), 10, 'the rate rule import_*_apply (10/hour) exists and covers this RPC');
  return next is((select (new_data ? 'rows_hash')::boolean from audit.log where company_id = c and table_name = 'import_jobs' limit 1), false, 'the audit row of the job carries no *_hash column');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'import_jobs' and action = 'insert'), 1, 'the audit trigger is on import_jobs');
end $$;

-- ------------------------------------------------------------------ 10 items imported are items for every other RPC
create or replace function tests.test_ii_10_imported_items_work_like_any_item()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii10@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; v jsonb; v_id uuid;
begin
  perform tests.set_claims(u);
  perform public.import_items_apply(c, jsonb_build_array(tests.ii_row('LK1', 'حبة', jsonb_build_object('barcodes', '5551234', 'price_retail', 12.5, 'units', 'كرتونة:10'))));
  v := public.item_lookup(c, '5551234', (r ->> 'branch')::uuid);
  return next is(v -> 'items' -> 0 ->> 'code', 'LK1', 'item_lookup finds an imported item by its barcode');
  return next is((v -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 12.5, '... with its retail price');
  select id into v_id from public.items where company_id = c and code = 'LK1';
  v := public.item_upsert(c, jsonb_build_object('id', v_id, 'name_ar', 'معدّل'));
  return next is(v ->> 'created', 'false', 'item_upsert edits it');
  return next is((select count(*)::int from public.item_units where item_id = v_id), 2, '... its units are intact (حبة and كرتونة)');
end $$;

-- ------------------------------------------------------------------ 11 the rate limit: 10 applications an hour per company
create or replace function tests.test_ii_11_rate_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii11@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; i int; e jsonb;
begin
  perform tests.set_claims(u);
  for i in 1..10 loop
    perform public.import_items_apply(c, jsonb_build_array(tests.ii_row('RL' || i)));
  end loop;
  return next is((select count(*)::int from public.items where company_id = c), 10, 'ten applications went through');
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ii_row('RL11'))));
  return next is(e ->> 'code', 'RATE_LIMITED', 'the eleventh in the hour is RATE_LIMITED');
  return next is(public.import_items_validate(c, jsonb_build_array(tests.ii_row('RL11'))) ->> 'valid', 'true', 'validate is not limited');
end $$;

-- ------------------------------------------------------------------ 11b the size of the work, not only the number of rows
-- a row may carry 20 barcodes and 20 units: the cap on rows alone would let 2000 such rows through (about 60 000 audited writes, 6 s)
create or replace function tests.test_ii_12_entry_cap()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('ii12@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  v_big jsonb; v_ok jsonb; e jsonb; v jsonb; v_before text;
begin
  perform tests.set_claims(u);
  v_before := tests.ii_cat_written(c);
  -- 22 entries a row (the item, its base unit, 20 barcodes)
  v_big := (select jsonb_agg(tests.ii_row('E' || g, 'حبة', jsonb_build_object('barcodes', (select string_agg('8' || g || '-' || k, ';') from generate_series(1, 20) k))))
              from generate_series(1, 1600) g);
  v_ok := (select jsonb_agg(tests.ii_row('F' || g, 'حبة', jsonb_build_object('barcodes', (select string_agg('9' || g || '-' || k, ';') from generate_series(1, 20) k))))
              from generate_series(1, 1300) g);
  e := tests.inv_err(format($q$select public.import_items_apply(%L, %L::jsonb)$q$, c, v_big));
  return next is((e -> 'detail' -> 'errors' -> 0) - 'max', '{"field":"rows","code":"too_many_entries"}'::jsonb, 'items + units + barcodes + prices over the cap: {field rows, code too_many_entries, max}');
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'max')::int, 30000, '... the cap is 30000 entries');
  e := tests.inv_err(format($q$select public.import_items_validate(%L, %L::jsonb)$q$, c, v_big));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'too_many_entries', 'validate has the same cap');
  return next is(tests.ii_cat_written(c), v_before, 'nothing was written');
  v := public.import_items_validate(c, v_ok);
  return next is(jsonb_build_array(v ->> 'valid', (v ->> 'items')::int, (v ->> 'barcodes')::int), jsonb_build_array('true', 1300, 26000), '1300 rows of 22 entries (28 600) are within the cap');
end $$;

-- ================================================================== CATEGORIES AND UNITS
-- ------------------------------------------------------------------ 12 item_category_upsert: create, rename, move, clear
create or replace function tests.test_cu_01_category_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('cu01@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  a jsonb; b jsonb; x uuid; y uuid; e jsonb;
begin
  perform tests.set_claims(u);
  a := public.item_category_upsert(c, '{"name_ar":"مواد غذائية","name_en":"Food"}'::jsonb);
  x := (a ->> 'id')::uuid;
  return next is(a - 'id', '{"name_ar":"مواد غذائية","name_en":"Food","parent_id":null,"is_active":true,"created":true}'::jsonb, 'create: {id, name_ar, name_en, parent_id, is_active, created}');
  b := public.item_category_upsert(c, jsonb_build_object('name_ar', 'ألبان', 'parent_id', x));
  y := (b ->> 'id')::uuid;
  return next is(b ->> 'parent_id', x::text, 'a child under a parent');
  -- the same name under another parent is fine, under the same parent it is a duplicate
  return next is((public.item_category_upsert(c, '{"name_ar":"ألبان"}'::jsonb) ->> 'created'), 'true', 'the same name at the top level is another category');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'ألبان', 'parent_id', x)));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'name_ar')), 'the same name under the same parent: DUPLICATE {field name_ar}');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, '{"name_ar":"مواد غذائية"}'::jsonb));
  return next is(e ->> 'code', 'DUPLICATE', 'and at the top level');
  -- rename: free while the category is in use; a key absent keeps its value, json null clears
  perform public.item_upsert(c, tests.inv_item('CI1', (r ->> 'piece')::uuid, jsonb_build_object('category_id', y)));
  a := public.item_category_upsert(c, jsonb_build_object('id', y, 'name_ar', 'منتجات الألبان'));
  return next is(a - 'id', jsonb_build_object('name_ar', 'منتجات الألبان', 'name_en', null, 'parent_id', x, 'is_active', true, 'created', false), 'rename: allowed although an item uses it; the other keys stay');
  a := public.item_category_upsert(c, jsonb_build_object('id', x, 'name_en', null));
  return next is(a ->> 'name_en', null, 'json null clears name_en');
  a := public.item_category_upsert(c, jsonb_build_object('id', y, 'parent_id', null));
  return next is(a ->> 'parent_id', null, 'json null on parent_id moves it to the top level');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', y, 'name_ar', 'ألبان')));
  return next is(e ->> 'code', 'DUPLICATE', 'a rename onto an existing sibling name: DUPLICATE');
  -- validation
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, '{}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_ar","code":"invalid"}]'::jsonb, 'name_ar is required to create');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', repeat('x', 121))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_ar","code":"invalid"}]'::jsonb, 'name_ar over 120 characters');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'س', 'name_en', 5, 'is_active', 'yes', 'parent_id', 7)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_en","code":"invalid"},{"field":"is_active","code":"invalid"},{"field":"parent_id","code":"invalid"}]'::jsonb, 'wrong types are invalid');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, '"x"'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"category","code":"invalid"}]'::jsonb, 'not an object');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'x')));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown id');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', 'zz', 'name_ar', 'x')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"id","code":"invalid"}]'::jsonb, 'a bad id');
end $$;

-- ------------------------------------------------------------------ 13 category tree: no cycles, no inactive parent
create or replace function tests.test_cu_02_category_tree()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('cu02@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  a uuid; b uuid; d uuid; e jsonb; z uuid;
begin
  perform tests.set_claims(u);
  a := (public.item_category_upsert(c, '{"name_ar":"A"}'::jsonb) ->> 'id')::uuid;
  b := (public.item_category_upsert(c, jsonb_build_object('name_ar', 'B', 'parent_id', a)) ->> 'id')::uuid;
  d := (public.item_category_upsert(c, jsonb_build_object('name_ar', 'D', 'parent_id', b)) ->> 'id')::uuid;
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', a, 'parent_id', a)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"cycle"}]'::jsonb, 'a category under itself: parent_id/cycle');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', a, 'parent_id', d)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"cycle"}]'::jsonb, 'a category under its own grandchild: cycle');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', b, 'parent_id', d)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"cycle"}]'::jsonb, '... under its child');
  return next is((public.item_category_upsert(c, jsonb_build_object('id', d, 'parent_id', a)) ->> 'parent_id'), a::text, 'a legal move (D under A)');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'X', 'parent_id', gen_random_uuid())));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"not_found"}]'::jsonb, 'an unknown parent');
  z := (public.item_category_upsert(c, '{"name_ar":"Z"}'::jsonb) ->> 'id')::uuid;
  -- inactive parents
  perform public.item_category_upsert(c, jsonb_build_object('id', z, 'is_active', false));
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', 'Under Z', 'parent_id', z)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"inactive"}]'::jsonb, 'a new category under an inactive parent: parent_id/inactive');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', b, 'parent_id', z)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"inactive"}]'::jsonb, 'a move under an inactive parent');
end $$;

-- ------------------------------------------------------------------ 14 deactivating a category in use is IN_USE
create or replace function tests.test_cu_03_category_deactivate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('cu03@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  a uuid; b uuid; e jsonb; v_item uuid;
begin
  perform tests.set_claims(u);
  a := (public.item_category_upsert(c, '{"name_ar":"A"}'::jsonb) ->> 'id')::uuid;
  b := (public.item_category_upsert(c, jsonb_build_object('name_ar', 'B', 'parent_id', a)) ->> 'id')::uuid;
  v_item := (public.item_upsert(c, tests.inv_item('IT1', p, jsonb_build_object('category_id', b))) ->> 'id')::uuid;
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', b, 'is_active', false)));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'has_items')), 'a category with an active item: IN_USE {is_active, has_items}');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', a, 'is_active', false)));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'has_children')), 'a category with an active child: has_children');
  perform public.item_upsert(c, jsonb_build_object('id', v_item, 'is_active', false));
  return next is(public.item_category_upsert(c, jsonb_build_object('id', b, 'is_active', false)) ->> 'is_active', 'false', 'only inactive items: it can be deactivated');
  return next is(public.item_category_upsert(c, jsonb_build_object('id', a, 'is_active', false)) ->> 'is_active', 'false', '... and then its parent (the only child is inactive)');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', b, 'is_active', true)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"is_active","code":"parent_inactive"}]'::jsonb, 'a child cannot be reactivated under an inactive parent');
  perform public.item_category_upsert(c, jsonb_build_object('id', a, 'is_active', true));
  return next is(public.item_category_upsert(c, jsonb_build_object('id', b, 'is_active', true)) ->> 'is_active', 'true', 'parent first, then the child');
end $$;

-- ------------------------------------------------------------------ 15 category and unit RPCs: permission, company scope, audit, subscription
create or replace function tests.test_cu_04_permissions_scope_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('cu04@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; r2 jsonb := tests.ii_new('cu04b@x.test');
  v_cat uuid; v_unit uuid; v_before bigint;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_cat := (public.item_category_upsert(c, '{"name_ar":"A"}'::jsonb) ->> 'id')::uuid;
  v_unit := (public.unit_upsert(c, '{"name_ar":"U"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, '{"name_ar":"B"}'::jsonb)$q$, c));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.items.manage')), 'a storekeeper cannot write a category');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"B"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... nor a unit');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"B"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier neither');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"B"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a branch manager has no inventory.items.manage by default');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.items.manage', true);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(public.unit_upsert(c, '{"name_ar":"B"}'::jsonb) ->> 'created', 'true', 'once the owner grants it (R8) the manager may');
  -- another company's rows are invisible
  perform tests.as_user((r2 ->> 'user')::uuid);
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, (r2 ->> 'company')::uuid, jsonb_build_object('id', v_cat, 'name_ar', 'hack')));
  return next is(e ->> 'code', 'NOT_FOUND', 'another company''s category id: NOT_FOUND');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, %L::jsonb)$q$, (r2 ->> 'company')::uuid, jsonb_build_object('id', v_unit, 'name_ar', 'hack')));
  return next is(e ->> 'code', 'NOT_FOUND', '... and unit id');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, %L::jsonb)$q$, (r2 ->> 'company')::uuid, jsonb_build_object('name_ar', 'x', 'parent_id', v_cat)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"parent_id","code":"not_found"}]'::jsonb, '... and as a parent');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"x"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a member of another company cannot write into this one');
  -- audit
  perform tests.as_postgres();
  select coalesce(max(id), 0) into v_before from audit.log;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.item_category_upsert(c, jsonb_build_object('id', v_cat, 'name_ar', 'A2'));
  perform public.unit_upsert(c, jsonb_build_object('id', v_unit, 'name_ar', 'U2'));
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where id > v_before and company_id = c and table_name = 'item_categories' and action = 'update'), 1, 'a category change is audited (trigger)');
  return next is((select count(*)::int from audit.log where id > v_before and company_id = c and table_name = 'units' and action = 'update'), 1, 'a unit change is audited');
  -- a read-only company
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = c;
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"RO"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a read-only company: SUBSCRIPTION_READ_ONLY');
  e := tests.inv_err(format($q$select public.item_category_upsert(%L, '{"name_ar":"RO"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', '... for categories too');
  return next ok(has_function_privilege('authenticated', 'public.item_category_upsert(uuid,jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.item_category_upsert(uuid,jsonb)', 'execute')
                 and has_function_privilege('authenticated', 'public.unit_upsert(uuid,jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.unit_upsert(uuid,jsonb)', 'execute'), 'authenticated yes, anon no');
end $$;

-- ------------------------------------------------------------------ 16 unit_upsert
create or replace function tests.test_cu_05_unit_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ii_new('cu05@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  a jsonb; x uuid; e jsonb; v_item uuid;
begin
  perform tests.set_claims(u);
  a := public.unit_upsert(c, '{"name_ar":"صندوق","name_en":"Box"}'::jsonb);
  x := (a ->> 'id')::uuid;
  -- migration 12 (O22) adds allows_fractions to the answer (false by default)
  return next is(a - 'id', '{"name_ar":"صندوق","name_en":"Box","is_active":true,"allows_fractions":false,"created":true}'::jsonb, 'create: {id, name_ar, name_en, is_active, allows_fractions, created}');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"صندوق"}'::jsonb)$q$, c));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'name_ar')), 'a second unit with that name: DUPLICATE {name_ar}');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"name_ar":"حبة"}'::jsonb)$q$, c));
  return next is(e ->> 'code', 'DUPLICATE', '... also against the seeded units');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{}'::jsonb)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_ar","code":"invalid"}]'::jsonb, 'name_ar is required to create');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('name_ar', repeat('x', 61), 'name_en', repeat('y', 61), 'is_active', 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_ar","code":"invalid"},{"field":"name_en","code":"invalid"},{"field":"is_active","code":"invalid"}]'::jsonb, 'lengths and types');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'x')));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown id');
  -- a unit an item uses: rename is allowed (the documents hold ids and factors, a unit is only a label); deactivation is IN_USE
  v_item := (public.item_upsert(c, tests.inv_item('UI1', x, jsonb_build_object('units', jsonb_build_array(
              jsonb_build_object('unit_id', x, 'factor', 1, 'barcodes', '[]'::jsonb), jsonb_build_object('unit_id', p, 'factor', 6, 'barcodes', '[]'::jsonb))))) ->> 'id')::uuid;
  a := public.unit_upsert(c, jsonb_build_object('id', x, 'name_ar', 'صندوق كبير'));
  return next is(a ->> 'name_ar', 'صندوق كبير', 'renaming a unit that item_units reference is allowed');
  return next is(a ->> 'name_en', 'Box', '... the english name stays (a key not sent)');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', x, 'is_active', false)));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'has_items')), 'deactivating the base unit of an active item: IN_USE {is_active, has_items}');
  e := tests.inv_err(format($q$select public.unit_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', p, 'is_active', false)));
  return next is(e ->> 'code', 'IN_USE', '... and a non-base unit of an active item');
  perform public.item_upsert(c, jsonb_build_object('id', v_item, 'is_active', false));
  return next is(public.unit_upsert(c, jsonb_build_object('id', x, 'is_active', false)) ->> 'is_active', 'false', 'only an inactive item uses it: it can be deactivated');
  return next is(public.unit_upsert(c, jsonb_build_object('id', x, 'is_active', true)) ->> 'is_active', 'true', '... and reactivated');
  return next is((select count(*)::int from public.units where company_id = c and name_ar = 'صندوق كبير'), 1, 'the rename kept one row');
end $$;

-- ================================================================== REPORTS
-- noon of a company-local day (Africa/Khartoum, no daylight saving)
create or replace function tests.ir_ts(p_day date)
returns timestamptz language sql immutable as $$ select (p_day::timestamp + interval '12 hours') at time zone 'Africa/Khartoum' $$;

-- ------------------------------------------------------------------ 17 report_stock_balances
create or replace function tests.test_rep_01_stock_balances()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep01@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; v1 jsonb; v2 jsonb; v3 jsonb;
begin
  v := tests.ir_call(u, c, 'report_stock_balances');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'batch_no', 'qty']),
    'A1|MAIN|~|12.500000,A1|WB|~|4.000000,B1|MAIN|~|48.500000,T1|MAIN|L1|5.000000,T1|MAIN|L2|6.000000,T1|MAIN|L3|2.000000',
    'the balances of every warehouse, by item code, warehouse code, batch');
  return next is(v ->> 'truncated', 'false', 'not truncated');
  return next is((select (e ->> 'display_unit') || ':' || (e ->> 'display_qty') from jsonb_array_elements(v -> 'rows') e where e ->> 'code' = 'B1'), 'كرتونة:4.041667',
    'B1: 48.5 base units shown as 4.041667 cartons (the largest unit not above the quantity)');
  return next is((select (e ->> 'display_unit') || ':' || (e ->> 'display_qty') || ':' || (e ->> 'base_unit') from jsonb_array_elements(v -> 'rows') e where e ->> 'code' = 'A1' and e ->> 'warehouse_code' = 'MAIN'),
    'حبة:12.5:حبة', 'A1: the base unit only');
  return next is((select (e ->> 'expiry_date')::date from jsonb_array_elements(v -> 'rows') e where e ->> 'batch_no' = 'L1'), tests.jv_today() + 20, 'a batch row carries its expiry');
  return next ok(not tests.ir_has_cost_key(v), 'no cost key anywhere in the result');

  -- filters
  v1 := tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'wb')));
  return next is(tests.ir_rows(v1, array['code', 'warehouse_code', 'qty']), 'A1|WB|4.000000', 'filter warehouse_ids');
  v1 := tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b')));
  return next is(tests.ir_rows(v1, array['code', 'warehouse_code', 'qty']), 'A1|WB|4.000000', 'filter branch_ids');
  v1 := tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('item_id', r ->> 'bi'));
  return next is(tests.ir_rows(v1, array['code', 'qty']), 'B1|48.500000', 'filter item_id');
  -- categories: an item in a sub-category is found under the parent
  perform tests.as_user(u);
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'bi', 'category_id', (public.item_category_upsert(c, '{"name_ar":"أب"}'::jsonb) ->> 'id')));
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'a', 'category_id', (public.item_category_upsert(c, jsonb_build_object('name_ar', 'ابن',
            'parent_id', (select id from public.item_categories where company_id = c and name_ar = 'أب'))) ->> 'id')));
  v1 := tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('category_id', (select id from public.item_categories where company_id = c and name_ar = 'أب')));
  return next is(tests.ir_rows(v1, array['code', 'warehouse_code']), 'A1|MAIN,A1|WB,B1|MAIN', 'filter category_id: the category and its sub-categories');
  v1 := tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('category_id', (select id from public.item_categories where company_id = c and name_ar = 'ابن')));
  return next is(tests.ir_rows(v1, array['code']), 'A1,A1', '... a leaf category');

  -- zero balances only on request
  perform tests.tr_stock(r, 'w2', 'ci', 3, 5);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w2'), tests.tr_k(r, 'ci'), -3);
  v1 := tests.ir_call(u, c, 'report_stock_balances');
  return next ok(not exists (select 1 from jsonb_array_elements(v1 -> 'rows') e where e ->> 'code' = 'C1'), 'a zero balance is not listed');
  v1 := tests.ir_call(u, c, 'report_stock_balances', '{"include_zero":true}'::jsonb);
  return next is((select (e ->> 'qty') from jsonb_array_elements(v1 -> 'rows') e where e ->> 'code' = 'C1'), '0.000000', 'include_zero lists it');

  -- paging (keyset)
  v1 := tests.ir_call(u, c, 'report_stock_balances', '{"limit":4}'::jsonb);
  return next is(jsonb_array_length(v1 -> 'rows'), 4, 'limit 4: four rows');
  return next is(v1 ->> 'truncated', 'true', '... truncated');
  v2 := tests.ir_call(u, c, 'report_stock_balances', jsonb_build_object('limit', 4, 'after', v1 -> 'next'));
  return next is(jsonb_array_length(v2 -> 'rows'), 2, 'the next page has the other two');
  return next is(v2 ->> 'truncated', 'false', '... and is the last');
  return next is(tests.ir_rows(v1) || ',' || tests.ir_rows(v2) , tests.ir_rows(tests.ir_call(u, c, 'report_stock_balances')),
    'the pages put together are the whole report');
  v3 := tests.ir_call(u, c, 'report_stock_balances', '{"limit":6}'::jsonb);
  return next is(v3 ->> 'truncated', 'false', 'exactly limit rows: not truncated');
end $$;

-- ------------------------------------------------------------------ 18 branch scope of the quantity reports
create or replace function tests.test_rep_02_branch_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep02@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb;
begin
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_stock_balances');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code']), 'A1|MAIN,B1|MAIN,T1|MAIN,T1|MAIN,T1|MAIN', 'a storekeeper of MAIN sees the MAIN warehouses only');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_stock_balances', jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b')));
  return next is(v -> 'rows', '[]'::jsonb, 'asking for another branch returns nothing (silently dropped, as in the accounting reports)');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_stock_balances', jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'wb')));
  return next is(v -> 'rows', '[]'::jsonb, '... and a warehouse of another branch too');
  v := tests.ir_call(tests.tr_k(r, 'kb_u'), c, 'report_stock_balances');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'qty']), 'A1|WB|4.000000', 'a storekeeper of B sees B');
  v := tests.ir_call(tests.tr_k(r, 'lim_u'), c, 'report_stock_balances');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code']), 'A1|WB', 'a manager limited to B: B only');
  v := tests.ir_call(tests.tr_k(r, 'cash_u'), c, 'report_stock_balances');
  return next is(jsonb_array_length(v -> 'rows'), 6, 'a cashier (every branch, no inventory permission) reads the quantities, as RLS already lets him');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'from', tests.jv_today() - 1));
  return next is((v -> 'totals' ->> 'closing'), '12.500000', 'the stock card of A1 for MAIN''s storekeeper: only the W balance');
end $$;

-- ------------------------------------------------------------------ 19 the valuation ties to the ledger
create or replace function tests.test_rep_03_valuation_ties_to_the_ledger()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep03@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; v_before numeric; v_tr uuid; v_x numeric;
begin
  v := tests.ir_call(u, c, 'report_stock_valuation');
  return next is(v ->> 'exact', 'true', 'the whole company: the exact (ledger) valuation');
  return next is(tests.ir_rows(v, array['code', 'qty', 'value']), 'A1|16.500000|277.10,B1|48.500000|112.39,T1|13.000000|39.00', 'per item: quantity and value');
  return next is((v -> 'totals' ->> 'value')::numeric, 428.49, 'the total is 428.49');
  return next is((v -> 'totals' ->> 'value')::numeric, tests.stk_ledger(c), 'INVARIANT: the total = the balance of the inventory account in the ledger');
  return next is((v -> 'totals' ->> 'value')::numeric, tests.stk_value(c), '... = the sum of item_costs.stock_value_base');
  return next is((v -> 'totals' ->> 'items')::int, 3, 'three items');
  return next is((select (e ->> 'avg_cost_base') from jsonb_array_elements(v -> 'rows') e where e ->> 'code' = 'A1'), '16.7939393939', 'the average cost of A1 (277.10 / 16.5, ten decimals)');
  return next is(v -> 'totals' ->> 'in_transit_value', '0', 'nothing in transit');
  v_before := (v -> 'totals' ->> 'value')::numeric;

  -- a staged transfer: the goods leave the item value and sit in goods_in_transit
  v_tr := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'a'), tests.tr_k(r, 'piece'), 5)));
  perform public.stock_transfer_send(c, v_tr);
  v := tests.ir_call(u, c, 'report_stock_valuation');
  v_x := (v -> 'totals' ->> 'in_transit_value')::numeric;
  return next ok(v_x > 0, 'in_transit_value shows the goods on the road');
  return next is(v_x, tests.tr_open(c), '... = the amount the open transfer lines carry');
  return next is((v -> 'totals' ->> 'value')::numeric + v_x, v_before, 'value + in transit = the value before the send: goods in transit are outside the item value');
  return next is((v -> 'totals' ->> 'value')::numeric, tests.stk_ledger(c), 'the total still = the inventory ledger');
  return next is((select (e ->> 'qty') from jsonb_array_elements(v -> 'rows') e where e ->> 'code' = 'A1'), '11.500000', 'A1 quantity: the 5 on the road are in no warehouse');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_receive(c, v_tr, jsonb_build_array(tests.tr_rl(v_tr, 1, 5)));
  v := tests.ir_call(u, c, 'report_stock_valuation');
  return next is(jsonb_build_array((v -> 'totals' ->> 'value')::numeric, (v -> 'totals' ->> 'in_transit_value')::numeric), jsonb_build_array(v_before, 0::numeric), 'received: back to the full value, nothing in transit');

  -- filters narrow the items, not the exactness of an item's value
  v := tests.ir_call(u, c, 'report_stock_valuation', jsonb_build_object('item_id', r ->> 'bi'));
  return next is(jsonb_build_array(v ->> 'exact', (v -> 'totals' ->> 'value')::numeric, (v -> 'totals' ->> 'items')::int), jsonb_build_array('true', 112.39, 1), 'one item: 112.39');
  -- a warehouse filter is not the whole company: value at the average cost
  v := tests.ir_call(u, c, 'report_stock_valuation', jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'wb')));
  return next is(v ->> 'exact', 'false', 'a warehouse filter: not exact');
  return next is(tests.ir_rows(v, array['code', 'qty', 'value']),
    'A1|9.000000|' || round(9 * (select avg_cost_base from public.item_costs where item_id = tests.tr_k(r, 'a')), 2)::text,
    '... WB holds 4 + the 5 received: the value is quantity x the average cost');
  return next ok(not (v -> 'totals' ? 'in_transit_value'), '... and no in-transit figure (a company figure)');
  -- paging
  v := tests.ir_call(u, c, 'report_stock_valuation', '{"limit":2}'::jsonb);
  return next is(jsonb_array_length(v -> 'rows'), 2, 'limit 2');
  return next is(jsonb_build_array(v ->> 'truncated', (v -> 'totals' ->> 'value')::numeric, (v -> 'totals' ->> 'items')::int), jsonb_build_array('true', v_before, 3),
    '... the totals still cover every item, not the page');
  v := tests.ir_call(u, c, 'report_stock_valuation', jsonb_build_object('limit', 2, 'after', v -> 'next'));
  return next is(tests.ir_rows(v, array['code']), 'T1', 'the next page');
end $$;

-- ------------------------------------------------------------------ 20 cost confidentiality of the valuation
create or replace function tests.test_rep_04_valuation_needs_cost_view()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep04@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; v jsonb; v_au uuid; v_am uuid;
begin
  e := tests.ir_err(tests.tr_k(r, 'km_u'), c, 'report_stock_valuation');
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('code', 'cost_restricted')), 'a storekeeper: INSUFFICIENT_PERMISSION {code cost_restricted}, nothing else');
  e := tests.ir_err(tests.tr_k(r, 'cash_u'), c, 'report_stock_valuation');
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier too');
  -- the accountant holds inventory.cost.view by role; the owner revokes it
  perform tests.as_postgres();
  v_au := tests.create_user('rep04acc@x.test'); v_am := tests.add_member(c, v_au, 'accountant', null);
  v := tests.ir_call(v_au, c, 'report_stock_valuation');
  return next is((v -> 'totals' ->> 'value')::numeric, 428.49, 'an accountant (holds inventory.cost.view) reads the valuation');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  e := tests.ir_err(v_au, c, 'report_stock_valuation');
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'code'), 'INSUFFICIENT_PERMISSION:cost_restricted', 'once the owner revokes it from the accountant: refused');
  -- no number of the refusal is a cost figure
  return next ok(not (e::text ~ '[0-9]{2,}\.[0-9]'), 'the refusal carries no figure');
  -- a branch manager limited to B holds the permission: a branch valuation at average cost, never the company figures
  v := tests.ir_call(tests.tr_k(r, 'lim_u'), c, 'report_stock_valuation');
  return next is(v ->> 'exact', 'false', 'a branch-limited holder: not exact');
  return next is(tests.ir_rows(v, array['code', 'qty']), 'A1|4.000000', '... only his branch''s stock');
  return next ok(not (v -> 'totals' ? 'in_transit_value'), '... no company-wide in-transit figure');
  return next is((v -> 'totals' ->> 'value')::numeric, round(4 * (select avg_cost_base from public.item_costs where item_id = tests.tr_k(r, 'a')), 2), '... his total is his quantity at the average cost');
end $$;

-- ------------------------------------------------------------------ 21 the stock card: opening, running balance, windows, order
create or replace function tests.test_rep_05_item_card()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep05@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); d date := tests.jv_today();
  w uuid := tests.tr_k(r, 'w'); ci uuid := tests.tr_k(r, 'ci'); v jsonb; v1 jsonb; v2 jsonb; pg1 jsonb;
begin
  -- C1 in W: d-10 +10 @5; d-5 +5 @6 then -3 (a sale); d-2 +1 @7; today -2 (a sale). Quantity now 11.
  perform tests.ir_doc(c, w, ci, 10, 5, tests.ir_ts(d - 10));
  perform tests.ir_doc(c, w, ci, 5, 6, tests.ir_ts(d - 5));
  perform tests.ir_doc(c, w, ci, -3, null, tests.ir_ts(d - 5) + interval '1 hour');
  perform tests.ir_doc(c, w, ci, 1, 7, tests.ir_ts(d - 2));
  perform tests.ir_doc(c, w, ci, -2, null, tests.ir_ts(d));
  v := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 6, 'to', d));
  return next is(v -> 'opening' ->> 'qty', '10.000000', 'from d-6: the opening quantity is what stood at the start of the window (10)');
  return next is(tests.ir_rows(v, array['move_type', 'qty', 'balance']), 'purchase_receipt|5.000000|15.000000,sale|-3.000000|12.000000,purchase_receipt|1.000000|13.000000,sale|-2.000000|11.000000',
    'the moves of the window with the running balance');
  return next is(jsonb_build_array(v -> 'totals' ->> 'in', v -> 'totals' ->> 'out', v -> 'totals' ->> 'closing'), jsonb_build_array('6.000000', '5.000000', '11.000000'), 'totals: in 6, out 5, closing 11');
  return next is((v -> 'totals' ->> 'closing')::numeric, (select sum(qty) from public.stock_balances where company_id = c and item_id = ci), 'the closing quantity = the stock balance now');
  return next is(v #>> '{item,code}', 'C1', 'the item header');
  v1 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 4, 'to', d));
  return next is(v1 -> 'opening' ->> 'qty', '12.000000', 'from d-4: opening 12 (10 + 5 - 3)');
  return next is(tests.ir_rows(v1, array['qty', 'balance']), '1.000000|13.000000,-2.000000|11.000000', '... two moves');
  v1 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 20, 'to', d - 5));
  return next is(tests.ir_rows(v1, array['qty', 'balance']), '10.000000|10.000000,5.000000|15.000000,-3.000000|12.000000', 'a window ending on d-5 includes that whole day');
  return next is(v1 -> 'opening' ->> 'qty', '0.000000', '... and starts from nothing');
  v1 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 3, 'to', d - 3));
  return next is(jsonb_build_array(jsonb_array_length(v1 -> 'rows'), v1 -> 'opening' ->> 'qty', v1 -> 'totals' ->> 'closing'), jsonb_build_array(0, '12.000000', '12.000000'), 'an empty window: opening = closing = 12');

  -- cost columns for a holder of inventory.cost.view, none for the others
  return next ok((v -> 'rows' -> 0) ? 'unit_cost_base' and (v -> 'rows' -> 0) ? 'cost_amount' and v ->> 'cost_visible' = 'true', 'the owner sees unit_cost_base and cost_amount per move');
  return next is((select cost_amount from public.v_stock_moves_costed where id = ((v -> 'rows' -> 0) ->> 'move_id')::uuid), ((v -> 'rows' -> 0) ->> 'cost_amount')::numeric, '... they are the cost rows of the moves');
  v2 := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 6, 'to', d));
  return next is(tests.ir_rows(v2, array['qty', 'balance']), tests.ir_rows(v, array['qty', 'balance']), 'a storekeeper sees the same quantities');
  return next ok(not tests.ir_has_cost_key(v2) and v2 ->> 'cost_visible' = 'false', '... with no cost key at all (the columns are left out, not blanked)');
  return next ok(not exists (select 1 from jsonb_array_elements(v2 -> 'rows') e where e ? 'cost_amount' or e ? 'unit_cost_base'), '... in any row');

  -- paging carries the running balance
  pg1 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 20, 'to', d, 'limit', 2));
  return next is(tests.ir_rows(pg1, array['qty', 'balance']), '10.000000|10.000000,5.000000|15.000000', 'page 1 of the whole card');
  return next is(pg1 ->> 'truncated', 'true', '... truncated');
  v2 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 20, 'to', d, 'limit', 2, 'after', pg1 -> 'next'));
  return next is(tests.ir_rows(v2, array['qty', 'balance']), '-3.000000|12.000000,1.000000|13.000000', 'page 2 continues the running balance');
  v2 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 20, 'to', d, 'limit', 2, 'after', v2 -> 'next'));
  return next is(tests.ir_rows(v2, array['qty', 'balance']), '-2.000000|11.000000', 'page 3');
  return next is(v2 ->> 'truncated', 'false', '... the last');

  -- a warehouse filter; the other warehouse has none of it
  v1 := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', ci, 'from', d - 20, 'to', d, 'warehouse_id', r ->> 'wb'));
  return next is(jsonb_array_length(v1 -> 'rows'), 0, 'warehouse_id: WB holds no move of C1');
end $$;

-- ------------------------------------------------------------------ 22 stock card order: a reversal sorts after what it reverses
create or replace function tests.test_rep_06_card_order_of_reversals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep06@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); op uuid; v jsonb; v_doc uuid; v_wh text; v_adj uuid; d date := tests.jv_today();
begin
  -- an opening and its undo: the undo is dated like the opening (same move_date), so only created_at orders them
  op := tests.stk_item(c, u, p, 'OP1');
  select code into v_wh from public.warehouses where id = w;
  perform tests.as_user(u);
  v_doc := (public.opening_stock_apply(c, jsonb_build_array(tests.os_row(v_wh, 'OP1', 'حبة', 4, 2.5))) ->> 'id')::uuid;
  perform public.opening_stock_undo(c, v_doc, 'خطأ');
  v := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', op, 'from', d - 400, 'to', d));
  return next is(tests.ir_rows(v, array['move_type', 'qty', 'balance']), 'opening|4.000000|4.000000,opening_reversal|-4.000000|0.000000', 'an opening and its undo: opening first, then the reversal, balance 4 then 0');
  return next is((select count(distinct (e ->> 'move_date')) from jsonb_array_elements(v -> 'rows') e)::int, 1, '... on the SAME move_date (the undo is dated like the opening)');
  return next ok((v -> 'rows' -> 0 ->> 'created_at')::timestamptz < (v -> 'rows' -> 1 ->> 'created_at')::timestamptz, '... told apart by created_at');
  return next is(v -> 'totals' ->> 'closing', '0.000000', 'closing 0');

  -- a write-off and its reversal: the reversal is dated the day it is made
  perform tests.as_user(u);
  v_adj := (tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'a'), p, 1))), 'user', 'user') ->> 'id')::uuid;
  perform tests.ad_rev(r, 'user', v_adj, 'تراجع');
  v := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'from', d, 'to', d, 'warehouse_id', w));
  return next is(tests.ir_rows(v, array['move_type', 'qty']), 'purchase_receipt|7.000000,purchase_receipt|5.500000,write_off|-1.000000,write_off_reversal|1.000000',
    'after the two receipts: a write-off and its reversal, the write-off first (all of one move_date, told apart by created_at)');
  return next is(v -> 'totals' ->> 'closing', '12.500000', '... the balance is back to 12.5');
end $$;

-- ------------------------------------------------------------------ 23 the stock card: defaults and validation
create or replace function tests.test_rep_07_card_arguments()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep07@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); e jsonb; v jsonb;
begin
  e := tests.ir_err(u, c, 'report_item_card', '{}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"item_id","code":"required"}]'::jsonb, 'item_id is required');
  e := tests.ir_err(u, c, 'report_item_card', '{"item_id":"x"}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"item_id","code":"invalid"}]'::jsonb, 'a bad item_id');
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', gen_random_uuid()));
  return next is(e -> 'detail' -> 'errors', '[{"field":"item_id","code":"not_found"}]'::jsonb, 'an unknown item');
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'from', '2026-02-01', 'to', '2026-01-01'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"from","code":"after_to"}]'::jsonb, 'from after to');
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'from', 'tomorrow'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"from","code":"invalid"}]'::jsonb, 'a bad date');
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'warehouse_id', r ->> 'transit'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'the transit warehouse is not a stock warehouse here');
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'after', '{"id":"x"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"after","code":"invalid"}]'::jsonb, 'a bad cursor');
  e := tests.ir_err(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a', 'limit', 0));
  return next is(e -> 'detail' -> 'errors', '[{"field":"limit","code":"invalid"}]'::jsonb, 'limit 0');
  -- the default window: the fiscal year of today up to today
  v := tests.ir_call(u, c, 'report_item_card', jsonb_build_object('item_id', r ->> 'a'));
  return next is(jsonb_array_length(v -> 'rows'), 3, 'without dates: this fiscal year to today (the 3 receipts of A1 made today)');
  return next is(v ->> 'to', tests.jv_today()::text, '... to is today (company time)');
  return next is(v ->> 'from', (select f.start_date::text from public.fiscal_years f where f.company_id = c and tests.jv_today() between f.start_date and f.end_date), '... from is the start of the fiscal year');
end $$;

-- ------------------------------------------------------------------ 24 low stock
create or replace function tests.test_rep_08_low_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep08@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb;
begin
  perform tests.as_user(u);
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'a', 'min_stock', 20));    -- 16.5 < 20
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'bi', 'min_stock', 40));   -- 48.5 >= 40
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'ci', 'min_stock', 5));    -- 0 < 5
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 't', 'min_stock', 13));    -- 13 is not below 13
  perform tests.as_postgres();
  insert into public.item_warehouse_settings (company_id, item_id, warehouse_id, min_stock) values (c, tests.tr_k(r, 'a'), tests.tr_k(r, 'wb'), 10);   -- 4 < 10
  v := tests.ir_call(u, c, 'report_low_stock');
  return next is(tests.ir_rows(v, array['code', 'level', 'warehouse_code', 'min_stock', 'qty', 'shortage']),
    'A1|item|~|20.000000|16.500000|3.500000,A1|warehouse|WB|10.000000|4.000000|6.000000,C1|item|~|5.000000|0.000000|5.000000',
    'below the minimum: the company minimum of an item against its stock in every warehouse, and a warehouse minimum against that warehouse');
  return next ok(not tests.ir_has_cost_key(v), 'no cost key');
  -- the company minimum is a company figure: only a caller who sees the whole company gets it
  v := tests.ir_call(u, c, 'report_low_stock', jsonb_build_object('warehouse_ids',
            (select jsonb_agg(w.id) from public.warehouses w where w.company_id = c and w.kind = 'normal')));   -- W, W2, WB and the default warehouse of branch B
  return next is(tests.ir_rows(v, array['code', 'level']), 'A1|item,A1|warehouse,C1|item', 'every normal warehouse named = the whole company: the same');
  v := tests.ir_call(u, c, 'report_low_stock', jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'wb')));
  return next is(tests.ir_rows(v, array['code', 'level', 'warehouse_code']), 'A1|warehouse|WB', 'a narrowed view: only warehouse minimums (a company minimum cannot be judged by part of the stock)');
  v := tests.ir_call(tests.tr_k(r, 'lim_u'), c, 'report_low_stock');
  return next is(tests.ir_rows(v, array['code', 'level', 'warehouse_code']), 'A1|warehouse|WB', 'a manager limited to B: the same, his own warehouse');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_low_stock');
  return next is(v -> 'rows', '[]'::jsonb, 'MAIN''s storekeeper: no warehouse minimum there, and no company figure');
  -- inactive items and a zero minimum are left out
  perform tests.as_user(u);
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'ci', 'is_active', false));
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 'a', 'min_stock', 0));
  v := tests.ir_call(u, c, 'report_low_stock');
  return next is(tests.ir_rows(v, array['code', 'level']), 'A1|warehouse', 'an inactive item and a zero minimum do not appear');
  v := tests.ir_call(u, c, 'report_low_stock', '{"limit":1}'::jsonb);
  return next is(jsonb_array_length(v -> 'rows'), 1, 'limit');
end $$;

-- ------------------------------------------------------------------ 25 expiry
create or replace function tests.test_rep_09_expiry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep09@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; d date := tests.jv_today();
begin
  perform tests.stk_batch(c, tests.tr_k(r, 't'), 'L4', d + 5);      -- no stock: never listed
  v := tests.ir_call(u, c, 'report_expiry', '{"days":30}'::jsonb);
  return next is(tests.ir_rows(v, array['batch_no', 'qty', 'status', 'days_left']), 'L3|2.000000|expired|-3,L1|5.000000|near|20',
    'days 30: the batch expiring in 20 days and the one expired 3 days ago, earliest first; the one in 45 days and the empty one are not');
  return next is(v ->> 'days', '30', 'the horizon is echoed');
  v := tests.ir_call(u, c, 'report_expiry', '{"days":10}'::jsonb);
  return next is(tests.ir_rows(v, array['batch_no']), 'L3', 'days 10: only the expired');
  v := tests.ir_call(u, c, 'report_expiry', '{"days":60}'::jsonb);
  return next is(tests.ir_rows(v, array['batch_no']), 'L3,L1,L2', 'days 60: all three');
  v := tests.ir_call(u, c, 'report_expiry');
  return next is(tests.ir_rows(v, array['batch_no']), 'L3,L1', 'no days: each item''s own alert period (30 days by default)');
  perform tests.as_user(u);
  perform public.item_upsert(c, jsonb_build_object('id', r ->> 't', 'expiry_alert_days', 50));
  v := tests.ir_call(u, c, 'report_expiry');
  return next is(tests.ir_rows(v, array['batch_no']), 'L3,L1,L2', '... with the alert period 50: the batch in 45 days is in');
  return next is(v -> 'days', 'null'::jsonb, '... and no single horizon is echoed');
  return next is((select (e ->> 'warehouse_code') || ':' || (e ->> 'code') || ':' || (e ->> 'expiry_date') from jsonb_array_elements(v -> 'rows') e where e ->> 'batch_no' = 'L1'),
    'MAIN:T1:' || (d + 20)::text, 'a row names the warehouse, the item and the date');
  -- a batch in two warehouses is two rows; scope follows the warehouses
  perform tests.tr_stock(r, 'wb', 't', 3, 3, tests.tr_k(r, 'b1'));
  v := tests.ir_call(u, c, 'report_expiry', '{"days":30}'::jsonb);
  return next is(tests.ir_rows(v, array['batch_no', 'warehouse_code', 'qty']), 'L3|MAIN|2.000000,L1|MAIN|5.000000,L1|WB|3.000000', 'L1 in MAIN and in WB');
  v := tests.ir_call(tests.tr_k(r, 'kb_u'), c, 'report_expiry', '{"days":30}'::jsonb);
  return next is(tests.ir_rows(v, array['batch_no', 'warehouse_code', 'qty']), 'L1|WB|3.000000', 'a storekeeper of B sees only B''s share');
  v := tests.ir_call(u, c, 'report_expiry', jsonb_build_object('days', 30, 'warehouse_ids', jsonb_build_array(r ->> 'wb')));
  return next is(tests.ir_rows(v, array['batch_no']), 'L1', 'a warehouse filter');
  v := tests.ir_call(u, c, 'report_expiry', jsonb_build_object('days', 30, 'item_id', r ->> 'a'));
  return next is(v -> 'rows', '[]'::jsonb, 'an item filter');
  v := tests.ir_call(u, c, 'report_expiry', '{"days":30}'::jsonb);
  return next ok(not tests.ir_has_cost_key(v), 'no cost key');
  return next is(tests.inv_err(format($q$select public.report_expiry(%L, '{"days":-1}'::jsonb)$q$, c)) -> 'detail' -> 'errors', '[{"field":"days","code":"invalid"}]'::jsonb, 'days must be 0..3650');
end $$;

-- ------------------------------------------------------------------ 26 negative stock
create or replace function tests.test_rep_10_negative_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep10@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb;
begin
  v := tests.ir_call(u, c, 'report_negative_stock');
  return next is(v -> 'rows', '[]'::jsonb, 'nothing negative to begin with');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w2'), tests.tr_k(r, 'ci'), -2);
  perform tests.stk_doc(c, tests.tr_k(r, 'b'), tests.tr_k(r, 'wb'), tests.tr_k(r, 'a'), -6);   -- WB holds 4: 4 - 6 = -2
  v := tests.ir_call(u, c, 'report_negative_stock');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'qty']), 'A1|WB|-2.000000,C1|W2|-2.000000', 'the (item, warehouse) balances below zero, by item code');
  v := tests.ir_call(tests.tr_k(r, 'kb_u'), c, 'report_negative_stock');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'qty']), 'A1|WB|-2.000000', 'a storekeeper of B sees B''s');
  v := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_negative_stock');
  return next is(tests.ir_rows(v, array['code', 'warehouse_code', 'qty']), 'C1|W2|-2.000000', '... and of MAIN''s');
  v := tests.ir_call(u, c, 'report_negative_stock', jsonb_build_object('item_id', r ->> 'ci'));
  return next is(tests.ir_rows(v, array['code']), 'C1', 'an item filter');
  return next ok(not tests.ir_has_cost_key(tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_negative_stock')), 'no cost key');
end $$;

-- ------------------------------------------------------------------ 27 goods in transit
create or replace function tests.test_rep_11_goods_in_transit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep11@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v jsonb; v_tr uuid; v_tr2 uuid;
  v_cu uuid; p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
begin
  perform tests.as_user(u);
  perform public.branch_upsert(c, '{"code":"C3","name_ar":"فرع ج"}'::jsonb);
  perform tests.as_postgres();
  v_cu := tests.create_user('rep11c@x.test'); perform tests.add_member(c, v_cu, 'storekeeper', array['C3']);
  v := tests.ir_call(u, c, 'report_goods_in_transit');
  return next is(v -> 'transfers', '[]'::jsonb, 'nothing in transit');
  v_tr := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 5)));
  v_tr2 := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'bi'), tests.tr_k(r, 'carton'), 2)));    -- never sent: a draft
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, v_tr);
  v := tests.ir_call(u, c, 'report_goods_in_transit');
  return next is(jsonb_array_length(v -> 'transfers'), 1, 'one sent transfer (the draft is not in transit)');
  return next is(tests.ir_rows(v, array['number', 'source_warehouse_code', 'dest_warehouse_code'], 'transfers'), 'TRF-MAIN-000001|MAIN|WB', 'its number and its two warehouses');
  return next is(tests.ir_rows(v -> 'transfers' -> 0, array['code', 'base_qty'], 'lines'), 'A1|5.000000', 'the line: item and base quantity');
  return next is(tests.ir_rows(v, array['code', 'qty'], 'items'), 'A1|5.000000', 'the by-item summary');
  return next ok(not tests.ir_has_cost_key(v), 'quantities only: no cost key');
  return next ok((v -> 'transfers' -> 0 ->> 'sent_at') is not null and (v -> 'transfers' -> 0 ->> 'days_in_transit') is not null, 'sent_at and days_in_transit');
  -- who sees it: the source branch, the destination branch (once sent), not a third branch
  return next is(jsonb_array_length(tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_goods_in_transit') -> 'transfers'), 1, 'the source branch''s storekeeper');
  return next is(jsonb_array_length(tests.ir_call(tests.tr_k(r, 'kb_u'), c, 'report_goods_in_transit') -> 'transfers'), 1, 'the destination branch''s storekeeper');
  return next is(tests.ir_call(v_cu, c, 'report_goods_in_transit') -> 'transfers', '[]'::jsonb, 'a member of a third branch sees none, and no company total');
  return next ok(not (tests.ir_call(v_cu, c, 'report_goods_in_transit') ? 'total'), '... no total key');
  -- the transit warehouse is not a place stock sits in the balances report
  return next ok(not exists (select 1 from jsonb_array_elements(tests.ir_call(u, c, 'report_stock_balances') -> 'rows') e where e ->> 'warehouse_code' = 'TRANSIT'), 'the balances report has no TRANSIT rows');
  -- received: gone
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_receive(c, v_tr, jsonb_build_array(tests.tr_rl(v_tr, 1, 5)));
  return next is(tests.ir_call(u, c, 'report_goods_in_transit') -> 'transfers', '[]'::jsonb, 'received: nothing in transit');
  -- cancelled after sending: gone too
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, v_tr2);
  return next is(jsonb_array_length(tests.ir_call(u, c, 'report_goods_in_transit') -> 'transfers'), 1, 'the second transfer is on the road');
  perform public.stock_transfer_cancel(c, v_tr2);
  return next is(tests.ir_call(u, c, 'report_goods_in_transit') -> 'transfers', '[]'::jsonb, 'cancelled: gone');
end $$;

-- ------------------------------------------------------------------ 28 every report: identity, subscription, filters, settings
create or replace function tests.test_rep_12_all_reports_authorization_and_filters()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('rep12@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); n text; e jsonb; v jsonb;
  v_all text[] := array['report_stock_balances', 'report_stock_valuation', 'report_low_stock', 'report_expiry', 'report_negative_stock', 'report_goods_in_transit',
                        'report_slow_moving', 'report_count_differences', 'report_write_offs'];
begin
  foreach n in array v_all || 'report_item_card'::text loop
    perform tests.set_claims(null);
    e := tests.inv_err(format('select public.%I(%L, %L::jsonb)', n, c, jsonb_build_object('item_id', r ->> 'a')));
    return next is(e ->> 'code', 'NOT_AUTHENTICATED', n || ': no session');
    perform tests.as_user(gen_random_uuid());
    e := tests.inv_err(format('select public.%I(%L, %L::jsonb)', n, c, jsonb_build_object('item_id', r ->> 'a')));
    return next is(e ->> 'code', 'NOT_A_MEMBER', n || ': a stranger');
    return next ok(has_function_privilege('authenticated', format('public.%I(uuid,jsonb)', n), 'execute') and not has_function_privilege('anon', format('public.%I(uuid,jsonb)', n), 'execute'),
      n || ': authenticated yes, anon no');
  end loop;
  -- every report refuses a bad filter object and a bad branch list
  foreach n in array v_all loop
    e := tests.ir_err(u, c, n, '"x"'::jsonb);
    return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"invalid"}]'::jsonb, n || ': filters must be an object');
    e := tests.ir_err(u, c, n, '{"branch_ids":"B1"}'::jsonb);
    return next is(e -> 'detail' -> 'errors', '[{"field":"branch_ids","code":"invalid"}]'::jsonb, n || ': branch_ids must be an array of ids');
    e := tests.ir_err(u, c, n, '{"warehouse_ids":["x"]}'::jsonb);
    return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_ids","code":"invalid"}]'::jsonb, n || ': warehouse_ids must hold ids');
  end loop;
  e := tests.ir_err(u, c, 'report_stock_balances', '{"limit":5001}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"limit","code":"invalid"}]'::jsonb, 'limit above 5000');
  e := tests.ir_err(u, c, 'report_stock_balances', '{"category_id":"x"}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"category_id","code":"invalid"}]'::jsonb, 'a bad category_id');
  e := tests.ir_err(u, c, 'report_stock_balances', jsonb_build_object('category_id', gen_random_uuid()));
  return next is(e -> 'detail' -> 'errors', '[{"field":"category_id","code":"not_found"}]'::jsonb, 'an unknown category');
  e := tests.ir_err(u, c, 'report_stock_balances', '{"after":{"code":1}}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"after","code":"invalid"}]'::jsonb, 'a bad cursor');
  e := tests.ir_err(u, c, 'report_stock_balances', '{"include_zero":"yes"}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"include_zero","code":"invalid"}]'::jsonb, 'include_zero must be a boolean');
  -- a read-only company still reads its reports
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = c;
  v := tests.ir_call(u, c, 'report_stock_balances');
  return next ok(jsonb_array_length(v -> 'rows') > 0, 'a read-only company reads its reports');
  -- the quantity reports hold no cost for a caller without inventory.cost.view
  foreach n in array array['report_stock_balances', 'report_low_stock', 'report_expiry', 'report_negative_stock', 'report_goods_in_transit', 'report_slow_moving', 'report_count_differences', 'report_write_offs'] loop
    return next ok(not tests.ir_has_cost_key(tests.ir_call(tests.tr_k(r, 'km_u'), c, n)), n || ': no cost key for a storekeeper');
  end loop;
end $$;

-- ------------------------------------------------------------------ 29 settings of the functions: volatile, definer, timeout
create or replace function tests.test_rep_13_function_settings()
returns setof text language plpgsql as $$
declare n text;
begin
  perform tests.as_postgres();
  foreach n in array array['report_stock_balances', 'report_stock_valuation', 'report_item_card', 'report_low_stock', 'report_expiry', 'report_negative_stock',
                           'report_goods_in_transit', 'report_slow_moving', 'report_count_differences', 'report_write_offs', 'import_items_validate', 'import_items_apply'] loop
    return next is((select jsonb_build_array(p.prosecdef, p.provolatile, p.proconfig @> array['statement_timeout=15s'], p.proconfig @> array['search_path=""'])
                      from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and p.proname = n),
      jsonb_build_array(true, 'v', true, true), n || ': security definer, volatile (rate limited), statement_timeout 15s, empty search_path');
  end loop;
end $$;
