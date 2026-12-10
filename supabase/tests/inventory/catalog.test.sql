-- T003 Task 1: the item catalog, units, barcodes and price lists (item_upsert, price_list_upsert, branch_price_set,
-- item_prices_bulk_update, barcode_generate, item_lookup) and the onboarding / backfill of the price lists and units.
-- Uses tests.acc_new_company (accounts.test.sql); every helper is created before any test runs.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a new onboarded company: {user, company, branch, retail, wholesale, piece, carton, kg}
create or replace function tests.inv_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company(p_email);
  c uuid := (r ->> 'company')::uuid;
begin
  -- O22 (migration 12): a piece and a carton do not allow fractions; the quantities of the stock fixtures are fractional on purpose (cost rounding),
  -- so their piece and carton units allow them. The rule itself is tested in ui_reads.test.sql, which sets the flag explicitly.
  if exists (select 1 from pg_attribute a where a.attrelid = 'public.units'::regclass and a.attname = 'allows_fractions' and not a.attisdropped) then
    execute 'update public.units set allows_fractions = true where company_id = $1 and name_ar in (''حبة'', ''كرتونة'')' using c;
  end if;
  return r || jsonb_build_object(
    'retail', (select id from public.price_lists where company_id = c and name_ar = 'قطاعي'),
    'wholesale', (select id from public.price_lists where company_id = c and name_ar = 'جملة'),
    'piece', (select id from public.units where company_id = c and name_ar = 'حبة'),
    'carton', (select id from public.units where company_id = c and name_ar = 'كرتونة'),
    'kg', (select id from public.units where company_id = c and name_ar = 'كيلو'));
end $$;

-- {code, detail} of the exception a statement raises (null when it raises none)
create or replace function tests.inv_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

-- the validation errors ([{field, code}]) of a failing statement
create or replace function tests.inv_verrs(p_sql text)
returns jsonb language sql as $$ select tests.inv_err(p_sql) -> 'detail' -> 'errors' $$;

-- an item payload: code, name, base unit (factor 1) plus extra keys
create or replace function tests.inv_item(p_code text, p_base uuid, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('code', p_code, 'name_ar', 'صنف ' || p_code, 'kind', 'stock', 'base_unit_id', p_base,
                            'price_currency', 'SDG', 'track_batches', false, 'is_weighed', false,
                            'units', jsonb_build_array(jsonb_build_object('unit_id', p_base, 'factor', 1, 'barcodes', '[]'::jsonb)))
         || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.inv_upsert(p_company uuid, p_item jsonb)
returns jsonb language sql as $$ select public.item_upsert(p_company, p_item) $$;

-- the item_unit id of an item and unit
create or replace function tests.inv_iu(p_company uuid, p_item uuid, p_unit uuid)
returns uuid language sql as
$$ select id from public.item_units where company_id = p_company and item_id = p_item and unit_id = p_unit $$;

-- EAN-13 validity: 13 digits and a correct check digit
create or replace function tests.inv_ean_ok(p text)
returns boolean language plpgsql immutable as $$
declare s int := 0; k int;
begin
  if p !~ '^[0-9]{13}$' then return false; end if;
  for k in 1..12 loop
    s := s + substr(p, k, 1)::int * case when k % 2 = 1 then 1 else 3 end;
  end loop;
  return (10 - s % 10) % 10 = substr(p, 13, 1)::int;
end $$;

-- the backfill block of migration 20261218000001, as a function (the drift test compares the text from `declare` to `end $$;`)
-- ==== BEGIN BACKFILL T003-1 ====
create or replace function tests.inv_run_backfill()
returns void language plpgsql as $$
declare
  r record;
begin
  for r in select c.id from public.companies c order by c.created_at, c.id loop
    if not exists (select 1 from public.price_lists l where l.company_id = r.id) then
      insert into public.price_lists (company_id, name_ar, name_en, is_default)
      values (r.id, 'قطاعي', 'Retail', true), (r.id, 'جملة', 'Wholesale', false);
    end if;
    if not exists (select 1 from public.units u where u.company_id = r.id) then
      insert into public.units (company_id, name_ar, name_en)
      values (r.id, 'حبة', 'Piece'), (r.id, 'كرتونة', 'Carton'), (r.id, 'كيلو', 'Kilogram'),
             (r.id, 'جرام', 'Gram'), (r.id, 'لتر', 'Liter');
    end if;
  end loop;
end $$;
-- ==== END BACKFILL T003-1 ====

-- ------------------------------------------------------------------ onboarding: price lists and units
create or replace function tests.test_catalog_01_onboarding_lists_and_units()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat1@x.test'); c uuid := (r ->> 'company')::uuid;
begin
  return next is((select count(*)::int from public.price_lists where company_id = c), 2, 'onboarding creates two price lists');
  return next is((select name_ar from public.price_lists where company_id = c and is_default), 'قطاعي', 'قطاعي is the default list');
  return next is((select count(*)::int from public.price_lists where company_id = c and is_default), 1, 'exactly one default');
  return next is((select is_default from public.price_lists where company_id = c and name_ar = 'جملة'), false, 'جملة is not the default');
  return next is((select string_agg(name_ar, ',' order by name_ar collate "C") from public.units where company_id = c),
                 (select string_agg(n, ',' order by n collate "C") from unnest(array['حبة', 'كرتونة', 'كيلو', 'جرام', 'لتر']) n),
                 'the five starting units');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'price_lists' and action = 'insert'), 2,
                 'the list inserts are audited');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'units' and action = 'insert'), 5,
                 'the unit inserts are audited');
  return next throws_ok(format($q$insert into public.price_lists (company_id, name_ar, is_default) values (%L, 'ثانية', true)$q$, c),
    '23505', null, 'the database allows only one default list per company');
end $$;

-- ------------------------------------------------------------------ item_upsert: create with two units and two barcodes; lookup by the carton barcode
create or replace function tests.test_catalog_02_create_and_lookup_by_barcode()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat2@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid;
  v_retail uuid := (r ->> 'retail')::uuid; v_wh uuid := (r ->> 'wholesale')::uuid;
  v_res jsonb; v_id uuid; v_ipiece uuid; v_icarton uuid; v_look jsonb; v_item jsonb;
begin
  perform tests.set_claims(v_o);
  v_res := public.item_upsert(c, tests.inv_item('SUG', v_piece, jsonb_build_object(
    'name_en', 'Sugar', 'min_stock', 10, 'expiry_alert_days', 45,
    'units', jsonb_build_array(
      jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('6001')),
      jsonb_build_object('unit_id', v_carton, 'factor', 24, 'barcodes', jsonb_build_array('6024'))),
    'prices', jsonb_build_array(
      jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 500),
      jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 11000),
      jsonb_build_object('price_list_id', v_wh, 'unit_id', v_carton, 'price', 10000.5)))));
  v_id := (v_res ->> 'id')::uuid;
  return next ok(v_id is not null and (v_res ->> 'created')::boolean, 'created');
  return next is((v_res ->> 'code'), 'SUG', 'code returned');
  return next is(jsonb_array_length(v_res -> 'units'), 2, 'two units returned');
  return next is(jsonb_array_length(v_res -> 'warnings'), 0, 'no warnings');
  v_ipiece := tests.inv_iu(c, v_id, v_piece); v_icarton := tests.inv_iu(c, v_id, v_carton);
  return next is((select factor from public.item_units where id = v_icarton), 24::numeric, 'carton factor 24');
  return next is((select factor from public.item_units where id = v_ipiece), 1::numeric, 'base factor 1');
  return next is((select count(*)::int from public.item_barcodes where item_id = v_id), 2, 'two barcodes');
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 3, 'three prices');
  return next is((select min_stock from public.items where id = v_id), 10::numeric, 'min_stock');
  return next is((select expiry_alert_days from public.items where id = v_id), 45, 'expiry_alert_days');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'items' and action = 'insert' and record_id = v_id),
                 1, 'the item insert is audited');

  -- lookup by the carton barcode returns the carton unit
  v_look := public.item_lookup(c, '6024', v_b);
  return next is(jsonb_array_length(v_look -> 'items'), 1, 'one item found by barcode');
  v_item := v_look -> 'items' -> 0;
  return next is((v_item ->> 'match'), 'barcode', 'matched by barcode');
  return next is((v_item ->> 'matched_item_unit_id')::uuid, v_icarton, 'the matched unit is the carton');
  return next is((select (u -> 'price' ->> 'amount')::numeric from jsonb_array_elements(v_item -> 'units') u
                   where (u ->> 'item_unit_id')::uuid = v_icarton), 11000::numeric, 'the carton price (default list)');
  return next is((select (u -> 'price' ->> 'amount')::numeric from jsonb_array_elements(v_item -> 'units') u
                   where (u ->> 'item_unit_id')::uuid = v_ipiece), 500::numeric, 'the piece price (default list)');
  return next is((v_look ->> 'price_list_id')::uuid, v_retail, 'the default list was used');
  v_look := public.item_lookup(c, '6001', v_b);
  return next is((v_look -> 'items' -> 0 ->> 'matched_item_unit_id')::uuid, v_ipiece, 'the piece barcode returns the piece');
  v_look := public.item_lookup(c, '6024', v_b, v_wh);
  return next is((select (u -> 'price' ->> 'amount')::numeric from jsonb_array_elements(v_look -> 'items' -> 0 -> 'units') u
                   where (u ->> 'item_unit_id')::uuid = v_icarton), 10000.5::numeric, 'the wholesale list price when asked for');
  return next is((select u -> 'price' from jsonb_array_elements(v_look -> 'items' -> 0 -> 'units') u
                   where (u ->> 'item_unit_id')::uuid = v_ipiece), 'null'::jsonb, 'a unit with no price in the list has price null');
end $$;

-- ------------------------------------------------------------------ duplicates: barcode (two units, two items), code, scale code
create or replace function tests.test_catalog_03_duplicates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat3@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid; v_kg uuid := (r ->> 'kg')::uuid;
  v_id uuid; e jsonb;
  v_two jsonb := jsonb_build_array(
    jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('7001')),
    jsonb_build_object('unit_id', v_carton, 'factor', 12, 'barcodes', jsonb_build_array('7001')));
begin
  perform tests.set_claims(v_o);
  -- the same barcode on two units of one item
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('A1', v_piece, jsonb_build_object('units', v_two))));
  return next is(e ->> 'code', 'DUPLICATE', 'one barcode on two units => DUPLICATE');
  return next is(e -> 'detail' ->> 'field', 'barcode', '... field barcode');
  return next is((select count(*)::int from public.items where company_id = c and code = 'A1'), 0, 'nothing was written');

  v_id := (public.item_upsert(c, tests.inv_item('A2', v_piece, jsonb_build_object('units',
            jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('7002')))))) ->> 'id')::uuid;
  -- the same barcode on another item
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('A3', v_piece, jsonb_build_object('units',
          jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('7002')))))));
  return next is(e ->> 'code', 'DUPLICATE', 'a barcode of another item => DUPLICATE');
  return next is(e -> 'detail' ->> 'field', 'barcode', '... field barcode');
  return next is(e -> 'detail' ->> 'barcode', '7002', '... names the barcode');
  -- the same barcode on another unit of the SAME item that already holds it elsewhere in the payload is also refused;
  -- but moving a barcode between the item's own units is fine
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'units', jsonb_build_array(
    jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', '[]'::jsonb),
    jsonb_build_object('unit_id', v_carton, 'factor', 6, 'barcodes', jsonb_build_array('7002')))));
  return next is((select iu.unit_id from public.item_barcodes b join public.item_units iu on iu.id = b.item_unit_id
                   where b.company_id = c and b.barcode = '7002'), v_carton, 'a barcode moves to another unit of the same item');
  -- the same payload again changes nothing
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'units', jsonb_build_array(
    jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', '[]'::jsonb),
    jsonb_build_object('unit_id', v_carton, 'factor', 6, 'barcodes', jsonb_build_array('7002')))));
  return next is((select count(*)::int from public.item_barcodes where item_id = v_id), 1, 'repeating the payload keeps one barcode');

  -- code: unique per company, ignoring case
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('a2', v_piece)));
  return next is(e ->> 'code', 'DUPLICATE', 'code a2 collides with A2 (case-insensitive)');
  return next is(e -> 'detail' ->> 'field', 'code', '... field code');

  -- scale code
  perform public.item_upsert(c, tests.inv_item('W1', v_kg, jsonb_build_object('is_weighed', true, 'scale_code', '00123')));
  return next is((select scale_code from public.items where company_id = c and code = 'W1'), '123', 'a scale code is stored canonical (no leading zeros)');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c,
        tests.inv_item('W2', v_kg, jsonb_build_object('is_weighed', true, 'scale_code', '00123'))));
  return next is(e ->> 'code', 'DUPLICATE', 'the same scale code twice => DUPLICATE');
  return next is(e -> 'detail' ->> 'field', 'scale_code', '... field scale_code');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c,
        tests.inv_item('W3', v_kg, jsonb_build_object('is_weighed', true, 'scale_code', '123')))) -> 'detail' ->> 'field', 'scale_code',
        '123 and 00123 cannot both exist');
  perform public.item_upsert(c, tests.inv_item('W4', v_kg, jsonb_build_object('is_weighed', true, 'scale_code', '000')));
  return next is((select scale_code from public.items where company_id = c and code = 'W4'), '0', 'zeros alone become 0');

  -- another company may use the same code, barcode and scale code
  declare
    r2 jsonb := tests.inv_new('cat3b@x.test'); c2 uuid := (r2 ->> 'company')::uuid;
  begin
    perform tests.set_claims((r2 ->> 'user')::uuid);
    return next lives_ok(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c2, tests.inv_item('A2', (r2 ->> 'piece')::uuid,
      jsonb_build_object('units', jsonb_build_array(jsonb_build_object('unit_id', (r2 ->> 'piece')::uuid, 'factor', 1,
                                                                        'barcodes', jsonb_build_array('7002')))))),
      'another company can reuse the code and the barcode');
  end;
end $$;

-- ------------------------------------------------------------------ validation
create or replace function tests.test_catalog_04_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat4@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_other uuid := (tests.inv_new('cat4b@x.test') ->> 'piece')::uuid;
  e jsonb;
begin
  perform tests.set_claims(v_o);
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, null)$q$, c)) -> 'detail' -> 'errors' -> 0 ->> 'field', 'item', 'null payload');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, '{}'::jsonb)$q$, c));
  return next ok(e @> '[{"field":"code","code":"invalid"},{"field":"name_ar","code":"invalid"},{"field":"base_unit_id","code":"invalid"},{"field":"units","code":"required"}]'::jsonb,
    'an empty payload names the required fields');
  -- the base unit with factor 1 is mandatory
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V1', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_carton, 'factor', 24))))));
  return next ok(e @> '[{"field":"units","code":"base_unit_required"}]'::jsonb, 'the base unit must be among the units');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V2', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 2))))));
  return next ok(e @> '[{"field":"units[0].factor","code":"base_factor"}]'::jsonb, 'the base unit must have factor 1');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V3', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_carton, 'factor', 0))))));
  return next ok(e @> '[{"field":"units[1].factor","code":"invalid"}]'::jsonb, 'factor 0');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V4', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_carton, 'factor', 1.0000001))))));
  return next ok(e @> '[{"field":"units[1].factor","code":"invalid"}]'::jsonb, 'factor with 7 decimals');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V5', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_piece, 'factor', 1))))));
  return next ok(e @> '[{"field":"units[1].unit_id","code":"duplicate"}]'::jsonb, 'the same unit twice');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V6', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_other, 'factor', 3))))));
  return next ok(e @> '[{"field":"units[1].unit_id","code":"not_found"}]'::jsonb, 'a unit of another company is not found');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V7', v_other)));
  return next ok(e @> '[{"field":"base_unit_id","code":"not_found"}]'::jsonb, 'a base unit of another company is not found');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V8', v_piece, jsonb_build_object('units',
        jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('a b', '')))))));
  return next ok(e @> '[{"field":"units[0].barcodes[0]","code":"invalid"},{"field":"units[0].barcodes[1]","code":"invalid"}]'::jsonb,
    'barcodes with a space or empty are invalid');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V9', v_piece, jsonb_build_object('kind', 'service', 'track_batches', true))));
  return next ok(e @> '[{"field":"track_batches","code":"not_allowed"}]'::jsonb, 'a service does not track batches');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V10', v_piece, jsonb_build_object('is_weighed', true))));
  return next ok(e @> '[{"field":"scale_code","code":"required"}]'::jsonb, 'a weighed item needs a scale code');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V11', v_piece, jsonb_build_object('scale_code', '123'))));
  return next ok(e @> '[{"field":"scale_code","code":"not_allowed"}]'::jsonb, 'a scale code needs a weighed item');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V12', v_piece, jsonb_build_object('is_weighed', true, 'scale_code', '12x'))));
  return next ok(e @> '[{"field":"scale_code","code":"invalid"}]'::jsonb, 'a scale code is digits');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V13', v_piece, jsonb_build_object('kind', 'x', 'price_currency', 'EUR', 'min_stock', -1, 'expiry_alert_days', 4000))));
  return next ok(e @> '[{"field":"kind","code":"invalid"},{"field":"price_currency","code":"invalid"},{"field":"min_stock","code":"invalid"},{"field":"expiry_alert_days","code":"invalid"}]'::jsonb,
    'kind, currency, min_stock and expiry_alert_days are checked');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V14', v_piece, jsonb_build_object('category_id', gen_random_uuid(), 'tax_id', gen_random_uuid()))));
  return next ok(e @> '[{"field":"category_id","code":"not_found"},{"field":"tax_id","code":"not_found"}]'::jsonb, 'unknown category and tax');
  -- prices
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V15', v_piece, jsonb_build_object('prices',
        jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 5),
                          jsonb_build_object('price_list_id', gen_random_uuid(), 'unit_id', v_piece, 'price', 5),
                          jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', -1))))));
  return next ok(e @> '[{"field":"prices[0].unit_id","code":"not_in_item"},{"field":"prices[1].price_list_id","code":"not_found"},{"field":"prices[2].price","code":"invalid"}]'::jsonb,
    'prices: a unit the item lacks, an unknown list, a negative price');
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('V16', v_piece, jsonb_build_object('prices',
        jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 5),
                          jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 6))))));
  return next ok(e @> '[{"field":"prices[1]","code":"duplicate"}]'::jsonb, 'a price twice for one list and unit');
  return next is((select count(*)::int from public.items where company_id = c), 0, 'no invalid payload wrote an item');
  -- a missing id is NOT_FOUND
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'x'))$q$, c)) ->> 'code',
                 'NOT_FOUND', 'an unknown id is NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ update semantics
create or replace function tests.test_catalog_05_update_semantics()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat5@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid; v_kg uuid := (r ->> 'kg')::uuid;
  v_retail uuid := (r ->> 'retail')::uuid; v_wh uuid := (r ->> 'wholesale')::uuid;
  v_id uuid; v_cat uuid := gen_random_uuid(); v_tax uuid; v_before timestamptz; e jsonb;
begin
  insert into public.item_categories (id, company_id, name_ar) values (v_cat, c, 'مواد غذائية');
  perform tests.set_claims(v_o);
  v_tax := (public.tax_upsert(c, '{"name_ar":"ضريبة","rate":15}'::jsonb) ->> 'id')::uuid;
  v_id := (public.item_upsert(c, tests.inv_item('U1', v_piece, jsonb_build_object('name_en', 'Rice', 'category_id', v_cat, 'tax_id', v_tax, 'min_stock', 5,
            'units', jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('8001')),
                                       jsonb_build_object('unit_id', v_carton, 'factor', 10, 'barcodes', jsonb_build_array('8010'))),
            'prices', jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 100),
                                        jsonb_build_object('price_list_id', v_wh, 'unit_id', v_piece, 'price', 90))))) ->> 'id')::uuid;
  return next is((select tax_id from public.items where id = v_id), v_tax, 'the tax is attached');
  -- only the keys present change
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'name_ar', 'رز'));
  return next is((select name_ar from public.items where id = v_id), 'رز', 'name changed');
  return next is((select name_en from public.items where id = v_id), 'Rice', 'name_en kept');
  return next is((select category_id from public.items where id = v_id), v_cat, 'category kept');
  return next is((select count(*)::int from public.item_units where item_id = v_id), 2, 'units kept (key absent)');
  return next is((select count(*)::int from public.item_barcodes where item_id = v_id), 2, 'barcodes kept');
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 2, 'prices kept (key absent)');
  -- json null clears a nullable field
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'category_id', null, 'tax_id', null, 'min_stock', null, 'name_en', null));
  return next ok((select category_id is null and tax_id is null and min_stock is null and name_en is null from public.items where id = v_id), 'json null clears category, tax, min_stock, name_en');
  -- prices key present = the complete set
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 120.25),
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 1100))));
  return next is((select price from public.item_prices where item_id = v_id and price_list_id = v_retail
                   and item_unit_id = tests.inv_iu(c, v_id, v_piece)), 120.25::numeric, 'a price was updated');
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 2, 'the wholesale price left out is gone; the carton one added');
  -- an unchanged price does not touch the row (no audit noise)
  select updated_at into v_before from public.item_prices where item_id = v_id and price_list_id = v_retail and item_unit_id = tests.inv_iu(c, v_id, v_carton);
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 120.25),
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 1100))));
  return next is((select updated_at from public.item_prices where item_id = v_id and price_list_id = v_retail and item_unit_id = tests.inv_iu(c, v_id, v_carton)),
                 v_before, 'an unchanged price keeps its updated_at');
  -- units key present = the complete set: the carton goes with its barcode and price; kg is added
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'units', jsonb_build_array(
    jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_kg, 'factor', 0.5, 'barcodes', jsonb_build_array('8500')))));
  return next is((select string_agg(unit_id::text, ',' order by factor) from public.item_units where item_id = v_id), v_kg::text || ',' || v_piece::text,
                 'units are exactly piece and kg');
  return next is((select string_agg(barcode, ',' order by barcode collate "C") from public.item_barcodes where item_id = v_id), '8001,8500',
                 'the removed unit lost its barcode; a unit without the key keeps its barcodes');
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 1, 'the removed unit lost its price');
  -- a price for a unit the item lacks (key units absent)
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 1))))$q$, c, v_id, v_retail, v_carton));
  return next ok(e @> '[{"field":"prices[0].unit_id","code":"not_in_item"}]'::jsonb, 'a price on a unit the item no longer has');
  -- changing the base unit needs the unit list
  e := tests.inv_verrs(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'base_unit_id', %L::uuid))$q$, c, v_id, v_kg));
  return next ok(e @> '[{"field":"units","code":"required"}]'::jsonb, 'a new base unit needs the units');
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'base_unit_id', v_kg, 'units', jsonb_build_array(
    jsonb_build_object('unit_id', v_kg, 'factor', 1), jsonb_build_object('unit_id', v_piece, 'factor', 2))));
  return next is((select base_unit_id from public.items where id = v_id), v_kg, 'the base unit changed');
  -- deactivate
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'is_active', false));
  return next is((select is_active from public.items where id = v_id), false, 'the item was deactivated');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'items' and action = 'update' and record_id = v_id) >= 4,
    'the updates are audited');
end $$;

-- ------------------------------------------------------------------ IN_USE: track_batches / base unit / factor of an item with stock moves
create or replace function tests.test_catalog_06_in_use_with_stock_moves()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat6@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid; v_kg uuid := (r ->> 'kg')::uuid;
  v_id uuid; e jsonb; v_svc uuid;
begin
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('M1', v_piece, jsonb_build_object('units',
            jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_carton, 'factor', 12))))) ->> 'id')::uuid;
  -- without stock moves everything may change
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'track_batches', true));
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'track_batches', false));
  return next pass('track_batches can change while the item has no moves');
  -- the kind guard only closes stock -> non-stock: a service may become a stock item (it has no stock moves)
  v_svc := (public.item_upsert(c, tests.inv_item('M1S', v_piece, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  perform public.item_upsert(c, jsonb_build_object('id', v_svc, 'kind', 'stock'));
  return next is((select kind from public.items where id = v_svc), 'stock', 'service -> stock is allowed (review minor 3)');

  -- a real stock move of M1 through the Task 3 engine (the guard reads public.stock_moves)
  perform private.apply_stock_move(c, (r ->> 'branch')::uuid, (select id from public.warehouses where company_id = c and kind = 'normal'),
            v_id, null, 5, 10, 'purchase_receipt', 'test_doc', gen_random_uuid(), null, now());
  perform tests.set_claims(v_o);

  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'track_batches', true))$q$, c, v_id));
  return next is(e ->> 'code', 'IN_USE', 'track_batches of an item with moves => IN_USE');
  return next is(e -> 'detail' ->> 'field', 'track_batches', '... field track_batches');
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'kind', 'service'))$q$, c, v_id));
  return next is(e ->> 'code', 'IN_USE', 'kind stock -> service of an item with moves => IN_USE (it would strand its stock and value)');
  return next is(e -> 'detail', jsonb_build_object('field', 'kind', 'reason', 'has_moves'), '... {field: kind, reason: has_moves}');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'kind', 'stock'))$q$, c, v_id), 'an unchanged kind is fine');
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'base_unit_id', %L::uuid, 'units',
        jsonb_build_array(jsonb_build_object('unit_id', %L::uuid, 'factor', 1))))$q$, c, v_id, v_kg, v_kg));
  return next is(e ->> 'code', 'IN_USE', 'the base unit of an item with moves => IN_USE');
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', jsonb_build_array(
        jsonb_build_object('unit_id', %L::uuid, 'factor', 1), jsonb_build_object('unit_id', %L::uuid, 'factor', 24))))$q$, c, v_id, v_piece, v_carton));
  return next ok(e is null, 'the factor of a NON-base unit may change on an item with moves (quantities are in base units)');
  return next is((select factor from public.item_units where item_id = v_id and unit_id = v_carton), 24::numeric, '... and it changed');
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'units', jsonb_build_array(
        jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_carton, 'factor', 12))));
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', jsonb_build_array(
        jsonb_build_object('unit_id', %L::uuid, 'factor', 2), jsonb_build_object('unit_id', %L::uuid, 'factor', 24))))$q$, c, v_id, v_piece, v_carton));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'base_factor', 'the base unit stays at factor 1');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'name_ar', 'جديد', 'track_batches', false))$q$, c, v_id),
    'a name change and an unchanged track_batches are fine');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', jsonb_build_array(
        jsonb_build_object('unit_id', %L::uuid, 'factor', 1), jsonb_build_object('unit_id', %L::uuid, 'factor', 12))))$q$, c, v_id, v_piece, v_carton),
    'the same units and factors are fine');
  return next lives_ok(format($q$select public.item_upsert(%L, tests.inv_item('M2', %L::uuid))$q$, c, v_piece), 'another item is not blocked by moves of M1');
end $$;

-- ------------------------------------------------------------------ USD-linked price: round_to_step(price x rate, step)
create or replace function tests.test_catalog_07_usd_price_and_rounding()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat7@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_id uuid; v_look jsonb; v_amount numeric;
begin
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('D1', v_piece, jsonb_build_object('price_currency', 'USD', 'prices',
            jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 5))))) ->> 'id')::uuid;
  perform public.item_upsert(c, tests.inv_item('S1', v_piece, jsonb_build_object('prices',
            jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 123.456)))));

  -- no rate yet: RATE_MISSING and a null amount; the SDG item is unaffected
  v_look := public.item_lookup(c, 'D1', v_b);
  return next ok(v_look -> 'warnings' @> '[{"code":"RATE_MISSING"}]'::jsonb, 'no USD rate => RATE_MISSING');
  return next is(v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' -> 'amount', 'null'::jsonb, '... and the USD amount is null');
  return next is((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'native')::numeric, 5::numeric, '... the native price is still shown');
  v_look := public.item_lookup(c, 'S1', v_b);
  return next is(jsonb_array_length(v_look -> 'warnings'), 0, 'an SDG item raises no rate warning');
  return next is((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 123.46::numeric, 'an SDG price is rounded to 2 decimals');

  -- rate 2650, no rounding step: 5 x 2650 = 13250
  perform public.exchange_rate_set(c, 'USD', 2650);
  v_look := public.item_lookup(c, 'D1', v_b);
  return next is((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 13250::numeric, 'no step: 5 USD x 2650 = 13250');
  return next is(jsonb_array_length(v_look -> 'warnings'), 0, 'a fresh rate has no warning');
  -- step 50 and rate 2650: 13250
  perform public.company_update_settings(c, '{"price_rounding_step":50}'::jsonb);
  v_look := public.item_lookup(c, 'D1', v_b);
  return next is((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 13250::numeric, 'step 50: 13250');
  -- a rate that needs rounding: 5 x 2651 = 13255 -> 13250 (step 50); 5 x 2655 = 13275 -> 13300
  perform public.exchange_rate_set(c, 'USD', 2651);
  v_amount := (public.item_lookup(c, 'D1', v_b) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric;
  return next is(v_amount, 13250::numeric, 'step 50: 13255 rounds to 13250');
  perform public.exchange_rate_set(c, 'USD', 2655);
  v_amount := (public.item_lookup(c, 'D1', v_b) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric;
  return next is(v_amount, 13300::numeric, 'step 50: 13275 rounds up to 13300 (half-up)');
  perform public.company_update_settings(c, '{"price_rounding_step":100}'::jsonb);
  v_amount := (public.item_lookup(c, 'D1', v_b) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric;
  return next is(v_amount, 13300::numeric, 'step 100: 13275 -> 13300');
  -- the SDG item ignores the step
  return next is((public.item_lookup(c, 'S1', v_b) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 123.46::numeric,
                 'the rounding step does not touch an SDG price');
  -- a stale rate (older than 24 hours) warns
  update public.exchange_rates set effective_at = now() - interval '2 days' where company_id = c;
  v_look := public.item_lookup(c, 'D1', v_b);
  return next ok(v_look -> 'warnings' @> '[{"code":"RATE_STALE"}]'::jsonb, 'a rate older than a day => RATE_STALE');
  return next ok((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount') is not null, '... and the price is still computed');
end $$;

-- ------------------------------------------------------------------ branch price, branch scope, no cost in the output
create or replace function tests.test_catalog_08_branch_price_and_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat8@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b1 uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_wh uuid := (r ->> 'wholesale')::uuid;
  v_mgr uuid := tests.create_user('cat8m@x.test'); v_b2 uuid; v_id uuid; v_iu uuid; v_look jsonb; e jsonb;
begin
  perform tests.set_claims(v_o);
  v_b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  perform tests.add_member(c, v_mgr, 'cashier', array['MAIN']);
  v_id := (public.item_upsert(c, tests.inv_item('BP1', v_piece, jsonb_build_object('units',
            jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('9001'))),
            'prices', jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 100))))) ->> 'id')::uuid;
  v_iu := tests.inv_iu(c, v_id, v_piece);

  return next is((public.item_lookup(c, '9001', v_b2) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 100::numeric, 'no branch price: the list price');
  return next is((public.item_lookup(c, '9001', v_b2) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'source'), 'list', '... source list');
  perform public.branch_price_set(c, v_b2, v_retail, v_iu, 80);
  v_look := public.item_lookup(c, '9001', v_b2);
  return next is((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 80::numeric, 'the branch price wins over the list price');
  return next is((v_look -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'source'), 'branch', '... source branch');
  return next is((public.item_lookup(c, '9001', v_b1) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 100::numeric, 'another branch keeps the list price');
  return next is((public.item_lookup(c, '9001', null) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 100::numeric, 'no branch: the list price');
  return next is((public.item_lookup(c, '9001', v_b2, v_wh) -> 'items' -> 0 -> 'units' -> 0 -> 'price'), 'null'::jsonb, 'the branch price is of its own list only');
  -- update and delete
  perform public.branch_price_set(c, v_b2, v_retail, v_iu, 85.5);
  return next is((select price from public.branch_item_prices where company_id = c and branch_id = v_b2 and item_unit_id = v_iu), 85.5::numeric, 'the branch price is updated');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c), 1, '... in place');
  return next is(public.branch_price_set(c, v_b2, v_retail, v_iu, null) ->> 'deleted', 'true', 'null deletes the branch price');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c), 0, '... gone');
  return next is(public.branch_price_set(c, v_b2, v_retail, v_iu, null) ->> 'deleted', 'false', 'deleting nothing reports deleted false');
  return next is((public.item_lookup(c, '9001', v_b2) -> 'items' -> 0 -> 'units' -> 0 -> 'price' ->> 'amount')::numeric, 100::numeric, 'back to the list price');
  e := tests.inv_verrs(format($q$select public.branch_price_set(%L, %L, %L, %L, -1)$q$, c, v_b2, v_retail, v_iu));
  return next ok(e @> '[{"field":"price","code":"invalid"}]'::jsonb, 'a negative branch price is invalid');
  e := tests.inv_verrs(format($q$select public.branch_price_set(%L, %L, %L, %L, 5)$q$, c, v_b2, gen_random_uuid(), gen_random_uuid()));
  return next ok(e @> '[{"field":"price_list_id","code":"not_found"},{"field":"item_unit_id","code":"not_found"}]'::jsonb, 'unknown list and unit');
  e := tests.inv_verrs(format($q$select public.branch_price_set(%L, null, %L, %L, 5)$q$, c, v_retail, v_iu));
  return next ok(e @> '[{"field":"branch_id","code":"invalid"}]'::jsonb, 'a branch is required');

  -- the cashier of MAIN: lookup on his branch works, on B2 it is out of scope; he cannot set prices
  perform tests.set_claims(v_mgr);
  return next lives_ok(format($q$select public.item_lookup(%L, '9001', %L)$q$, c, v_b1), 'a cashier can look an item up on his branch');
  return next is(tests.inv_err(format($q$select public.item_lookup(%L, '9001', %L)$q$, c, v_b2)) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'lookup on a branch out of his scope');
  perform tests.set_claims(v_o);
  perform public.branch_price_set(c, v_b2, v_retail, v_iu, 70);
  perform tests.set_claims(v_mgr);
  return next is(tests.inv_err(format($q$select public.item_lookup(%L, '9001', %L)$q$, c, v_b2)) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the lookup refuses the other branch (the RPC check)');
  -- RLS: a direct select shows a member only the branch prices of his own branches
  perform tests.set_claims(v_o);
  perform public.branch_price_set(c, v_b1, v_retail, v_iu, 60);
  perform tests.as_user(v_mgr);
  return next is((select count(*)::int from public.branch_item_prices where company_id = c and branch_id = v_b2), 0, 'a MAIN-only cashier reads no branch price of B2 by direct select');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c and branch_id = v_b1), 1, '... and reads that of his own branch');
  perform tests.as_user(v_o);
  return next is((select count(*)::int from public.branch_item_prices where company_id = c), 2, 'an all-branches owner reads both');
  perform tests.as_postgres();
  -- no cost in the output: the text of a lookup carries no cost key
  perform tests.set_claims(v_o);
  return next ok((public.item_lookup(c, '9001', v_b1))::text !~* 'cost', 'the lookup output has no cost');
  -- the owner limited to one branch cannot set a price for another (branch scope on write)
  declare v_lim uuid := tests.create_user('cat8l@x.test');
  begin
    perform tests.add_member(c, v_lim, 'owner', array['MAIN']);
    perform tests.set_claims(v_lim);
    return next is(tests.inv_err(format($q$select public.branch_price_set(%L, %L, %L, %L, 5)$q$, c, v_b2, v_retail, v_iu)) ->> 'code',
                   'BRANCH_OUT_OF_SCOPE', 'branch_price_set on a branch out of scope');
  end;
end $$;

-- ------------------------------------------------------------------ barcode_generate
create or replace function tests.test_catalog_09_barcode_generate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat9@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid;
  v_id uuid; v_iu uuid; v_ic uuid; v_bc text; v_bc2 text; v_n int := 0; i int; j int; v_x uuid; v_all text[] := '{}';
begin
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('G1', v_piece, jsonb_build_object('units',
            jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_carton, 'factor', 6))))) ->> 'id')::uuid;
  v_iu := tests.inv_iu(c, v_id, v_piece); v_ic := tests.inv_iu(c, v_id, v_carton);
  v_bc := public.barcode_generate(c, v_iu);
  return next ok(tests.inv_ean_ok(v_bc), 'the generated barcode is a valid EAN-13 (13 digits, correct check digit)');
  return next is(left(v_bc, 2), '04', 'it starts with 04');
  return next is((select item_unit_id from public.item_barcodes where company_id = c and barcode = v_bc), v_iu, 'it is stored on the item unit');
  return next is((select item_id from public.item_barcodes where company_id = c and barcode = v_bc), v_id, '... and the item');
  v_bc2 := public.barcode_generate(c, v_ic);
  return next ok(v_bc2 <> v_bc and tests.inv_ean_ok(v_bc2), 'a second call gives another valid barcode');
  return next is((public.item_lookup(c, v_bc2, v_b) -> 'items' -> 0 ->> 'matched_item_unit_id')::uuid, v_ic, 'a generated barcode finds its unit');
  -- 200 barcodes: all valid, all distinct
  for i in 1..10 loop    -- ten items, 20 barcodes each (the per-unit limit)
    v_x := (public.item_upsert(c, tests.inv_item('GN' || i, v_piece)) ->> 'id')::uuid;
    for j in 1..20 loop
      v_all := v_all || public.barcode_generate(c, tests.inv_iu(c, v_x, v_piece));
    end loop;
  end loop;
  return next is((select count(distinct x)::int from unnest(v_all) x), 200, '200 generated barcodes are all distinct');
  return next is((select count(*)::int from unnest(v_all) x where not tests.inv_ean_ok(x) or left(x, 2) <> '04'), 0, '... and all valid EAN-13 starting with 04');
  -- known vectors of the check digit
  return next ok(tests.inv_ean_ok('4006381333931') and not tests.inv_ean_ok('4006381333932'), 'the test helper knows the EAN-13 rule');
  -- a generated barcode is kept by item_upsert only when listed (the barcode key is the complete set)
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'units', jsonb_build_array(
    jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array(v_bc)), jsonb_build_object('unit_id', v_carton, 'factor', 6))));
  return next is((select count(*)::int from public.item_barcodes where item_unit_id = v_iu), 1, 'listing one barcode drops the others of that unit');
  return next is((select count(*)::int from public.item_barcodes where item_unit_id = v_ic), 1, 'a unit without the barcodes key keeps its barcode');
  -- unknown / foreign unit
  return next is(tests.inv_err(format($q$select public.barcode_generate(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'an unknown item unit');
  declare r2 jsonb := tests.inv_new('cat9b@x.test'); c2 uuid := (r2 ->> 'company')::uuid; v_x uuid;
  begin
    perform tests.set_claims((r2 ->> 'user')::uuid);
    v_x := (public.item_upsert(c2, tests.inv_item('G9', (r2 ->> 'piece')::uuid)) ->> 'id')::uuid;
    perform tests.set_claims(v_o);
    return next is(tests.inv_err(format($q$select public.barcode_generate(%L, %L)$q$, c, tests.inv_iu(c2, v_x, (r2 ->> 'piece')::uuid))) ->> 'code',
                   'NOT_FOUND', 'an item unit of another company is NOT_FOUND');
  end;
end $$;

-- ------------------------------------------------------------------ item_prices_bulk_update
create or replace function tests.test_catalog_10_bulk_update()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat10@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_wh uuid := (r ->> 'wholesale')::uuid;
  v_food uuid := gen_random_uuid(); v_sub uuid := gen_random_uuid(); v_other uuid := gen_random_uuid();
  v_i1 uuid; v_i2 uuid; v_i3 uuid; v_i4 uuid; v_res jsonb; e jsonb;
begin
  insert into public.item_categories (id, company_id, name_ar) values (v_food, c, 'غذائية');
  insert into public.item_categories (id, company_id, parent_id, name_ar) values (v_sub, c, v_food, 'سكر');
  insert into public.item_categories (id, company_id, name_ar) values (v_other, c, 'منظفات');
  perform tests.set_claims(v_o);
  v_i1 := (public.item_upsert(c, tests.inv_item('P1', v_piece, jsonb_build_object('category_id', v_food, 'prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 100), jsonb_build_object('price_list_id', v_wh, 'unit_id', v_piece, 'price', 90))))) ->> 'id')::uuid;
  v_i2 := (public.item_upsert(c, tests.inv_item('P2', v_piece, jsonb_build_object('category_id', v_sub, 'prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 33.33))))) ->> 'id')::uuid;
  v_i3 := (public.item_upsert(c, tests.inv_item('P3', v_piece, jsonb_build_object('category_id', v_other, 'prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 50))))) ->> 'id')::uuid;
  v_i4 := (public.item_upsert(c, tests.inv_item('P4', v_piece, jsonb_build_object('price_currency', 'USD', 'category_id', v_food, 'prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 2.5))))) ->> 'id')::uuid;
  perform public.branch_price_set(c, v_b, v_retail, tests.inv_iu(c, v_i1, v_piece), 95);

  -- +10% on a category: its sub-category too, other categories and other lists untouched
  v_res := public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail, 'category_id', v_food), 10);
  return next is((v_res ->> 'updated')::int, 3, 'three prices of the category and its sub-category');
  return next is((select price from public.item_prices where item_id = v_i1 and price_list_id = v_retail), 110::numeric, '100 x 1.1 = 110');
  return next is((select price from public.item_prices where item_id = v_i2 and price_list_id = v_retail), 36.66::numeric, '33.33 x 1.1 = 36.663 -> 36.66 (rounded)');
  return next is((select price from public.item_prices where item_id = v_i4 and price_list_id = v_retail), 2.75::numeric, 'a USD price is raised in USD');
  return next is((select price from public.item_prices where item_id = v_i3 and price_list_id = v_retail), 50::numeric, 'another category is untouched');
  return next is((select price from public.item_prices where item_id = v_i1 and price_list_id = v_wh), 90::numeric, 'another list is untouched');
  return next is((select price from public.branch_item_prices where company_id = c), 95::numeric, 'a branch price is an override and is untouched');
  -- the whole list, a decrease
  v_res := public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail), -50);
  return next is((v_res ->> 'updated')::int, 4, 'no category: every price of the list');
  return next is((select price from public.item_prices where item_id = v_i3 and price_list_id = v_retail), 25::numeric, '50 x 0.5 = 25');
  return next ok((select count(*) from audit.log where company_id = c and action = 'bulk_price_update') = 2, 'both bulk updates left a semantic audit event');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'item_prices' and action = 'update') >= 7, 'every changed price is audited');
  -- the percent range
  return next is((public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail), 500) ->> 'updated')::int, 4, '+500 is allowed');
  return next lives_ok(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), -90)$q$, c, v_retail), '-90 is allowed');
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), 500.01)$q$, c, v_retail));
  return next ok(e @> '[{"field":"percent","code":"invalid"}]'::jsonb, 'above 500 is invalid');
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), -90.5)$q$, c, v_retail));
  return next ok(e @> '[{"field":"percent","code":"invalid"}]'::jsonb, 'below -90 is invalid');
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), null)$q$, c, v_retail));
  return next ok(e @> '[{"field":"percent","code":"invalid"}]'::jsonb, 'null percent is invalid');
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, '{"category_id":null}'::jsonb, 5)$q$, c));
  return next ok(e @> '[{"field":"price_list_id","code":"invalid"}]'::jsonb, 'the price list is required');
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L, 'x', 1, 'category_id', %L), 5)$q$, c, v_retail, gen_random_uuid()));
  return next ok(e @> '[{"field":"scope.x","code":"unknown"},{"field":"category_id","code":"not_found"}]'::jsonb, 'unknown scope key and category');
  return next is((public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail, 'category_id', v_sub), 0) ->> 'updated')::int, 1, '0% still counts the scoped rows');
end $$;

-- ------------------------------------------------------------------ final fix wave (DB I-5 / R40): the bulk update's optional request id
-- p_request_id uuid default null: the same id with the same scope and percent answers the first result again (replayed: true) and changes
-- nothing; the same id with another scope or percent is VALIDATION_FAILED request_id/conflict; another user's id is DUPLICATE request_id;
-- no id is the old behaviour (every call applies). The id and the result are kept in import_jobs (kind price_bulk), as the item import does.
create or replace function tests.test_catalog_10b_bulk_update_request_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat10b@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid; v_wh uuid := (r ->> 'wholesale')::uuid;
  v_i uuid; v_req uuid := gen_random_uuid(); v1 jsonb; v2 jsonb; e jsonb; v_other uuid := tests.create_user('cat10b.m@x.test');
begin
  perform tests.add_member(c, v_other, 'branch_manager');
  -- (as postgres) the other member may manage prices too: a company override, as the owner would grant it
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.prices.manage', true);
  perform tests.set_claims(v_o);
  v_i := (public.item_upsert(c, tests.inv_item('RQ1', v_piece, jsonb_build_object('prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 100), jsonb_build_object('price_list_id', v_wh, 'unit_id', v_piece, 'price', 80))))) ->> 'id')::uuid;
  v1 := public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail), 10, v_req);
  return next is(v1, jsonb_build_object('updated', 1, 'price_list_id', v_retail, 'category_id', null, 'percent', 10), 'the first call with a request id applies +10%');
  return next is((select price from public.item_prices where item_id = v_i and price_list_id = v_retail), 110::numeric, '100 -> 110');
  -- the lost answer is retried with the same id: the first result again, nothing applied twice
  v2 := public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail), 10, v_req);
  return next is(v2, v1 || '{"replayed":true}'::jsonb, 'the retry with the same id and payload answers the first result (replayed)');
  v2 := public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail, 'category_id', null), 10.00, v_req);
  return next is(v2 ->> 'replayed', 'true', '... also when the same scope and percent are written another way (category_id null, 10.00)');
  return next is((select price from public.item_prices where item_id = v_i and price_list_id = v_retail), 110::numeric, '... and the price is still 110, not 121');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'bulk_price_update'), 1, 'one bulk_price_update audit event');
  return next is((select jsonb_build_array(j.kind, j.status, j.row_count, j.created_by) from public.import_jobs j where j.company_id = c and j.client_request_id = v_req),
    jsonb_build_array('price_bulk', 'applied', 1, v_o), 'the id is kept in import_jobs (kind price_bulk, applied, 1 price, the user)');
  -- the same id with another payload
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), 20, %L)$q$, c, v_retail, v_req));
  return next is(e, '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same id with another percent: request_id/conflict');
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), 10, %L)$q$, c, v_wh, v_req));
  return next is(e, '[{"field":"request_id","code":"conflict"}]'::jsonb, '... with another list: request_id/conflict');
  return next is((select price from public.item_prices where item_id = v_i and price_list_id = v_wh), 80::numeric, '... and nothing was applied');
  -- another user's id
  perform tests.set_claims(v_other);
  e := tests.inv_err(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), 10, %L)$q$, c, v_retail, v_req));
  return next is(e, '{"code":"DUPLICATE","detail":{"field":"request_id"}}'::jsonb, 'another user sending the same id: DUPLICATE request_id');
  -- no id: the old behaviour, every call applies
  perform tests.set_claims(v_o);
  perform public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_wh), 10);
  perform public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_wh), 10, null);
  return next is((select price from public.item_prices where item_id = v_i and price_list_id = v_wh), 96.8::numeric, 'without an id each call applies (80 -> 88 -> 96.80)');
  return next is((select count(*)::int from public.import_jobs where company_id = c), 1, '... and keeps no job row');
  -- an invalid call does not store the id
  e := tests.inv_verrs(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), 900, %L)$q$, c, v_retail, gen_random_uuid()));
  return next is(e, '[{"field":"percent","code":"invalid"}]'::jsonb, 'an invalid percent with a new id: percent/invalid');
  return next is((select count(*)::int from public.import_jobs where company_id = c), 1, '... and no job row');
end $$;

-- ------------------------------------------------------------------ rate limit of the bulk update: 20 per hour per company
create or replace function tests.test_catalog_11_bulk_update_rate_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat11@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_retail uuid := (r ->> 'retail')::uuid; i int; v_state text := 'none';
begin
  perform tests.set_claims(v_o);
  return next is((select max_hits from private.rate_limit_rules where scope = 'rpc:item_prices_bulk_update'), 20, 'the rule is registered: 20 per hour');
  for i in 1..21 loop
    begin
      perform public.item_prices_bulk_update(c, jsonb_build_object('price_list_id', v_retail), 1);
    exception when others then
      v_state := sqlstate;
      exit;
    end;
  end loop;
  return next is(v_state, 'PT429', 'the 21st call in an hour is rate limited');
end $$;

-- ------------------------------------------------------------------ price_list_upsert
create or replace function tests.test_catalog_12_price_list_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat12@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_retail uuid := (r ->> 'retail')::uuid; v_wh uuid := (r ->> 'wholesale')::uuid; v_id uuid; e jsonb; v_res jsonb;
begin
  perform tests.set_claims(v_o);
  v_res := public.price_list_upsert(c, '{"name_ar":"نصف جملة","name_en":"Semi"}'::jsonb);
  v_id := (v_res ->> 'id')::uuid;
  return next ok(v_id is not null and (v_res ->> 'is_default') = 'false' and (v_res ->> 'is_active') = 'true', 'created: not default, active');
  return next is((select name_en from public.price_lists where id = v_id), 'Semi', 'name_en');
  return next is(tests.inv_err(format($q$select public.price_list_upsert(%L, '{"name_ar":"نصف جملة"}'::jsonb)$q$, c)) -> 'detail' ->> 'field', 'name_ar', 'a duplicate name is DUPLICATE name_ar');
  return next is(tests.inv_err(format($q$select public.price_list_upsert(%L, jsonb_build_object('id', %L::uuid, 'name_ar', 'جملة'))$q$, c, v_id)) ->> 'code', 'DUPLICATE', '... also on rename');
  perform public.price_list_upsert(c, jsonb_build_object('id', v_id, 'name_ar', 'نصف الجملة'));
  return next is((select name_ar from public.price_lists where id = v_id), 'نصف الجملة', 'renamed');
  -- the default moves
  v_res := public.price_list_upsert(c, jsonb_build_object('id', v_wh, 'is_default', true));
  return next ok((select is_default from public.price_lists where id = v_wh) and not (select is_default from public.price_lists where id = v_retail), 'making جملة the default un-defaults قطاعي');
  return next is((select count(*)::int from public.price_lists where company_id = c and is_default), 1, 'still exactly one default');
  e := tests.inv_verrs(format($q$select public.price_list_upsert(%L, jsonb_build_object('id', %L::uuid, 'is_default', false))$q$, c, v_wh));
  return next ok(e @> '[{"field":"is_default","code":"last_default"}]'::jsonb, 'the default cannot be un-defaulted directly');
  e := tests.inv_verrs(format($q$select public.price_list_upsert(%L, jsonb_build_object('id', %L::uuid, 'is_active', false))$q$, c, v_wh));
  return next ok(e @> '[{"field":"is_active","code":"default_list"}]'::jsonb, 'the default list cannot be deactivated');
  perform public.price_list_upsert(c, jsonb_build_object('id', v_retail, 'is_active', false));
  return next is((select is_active from public.price_lists where id = v_retail), false, 'a non-default list can be deactivated');
  e := tests.inv_verrs(format($q$select public.price_list_upsert(%L, '{"name_ar":" "}'::jsonb)$q$, c));
  return next ok(e @> '[{"field":"name_ar","code":"invalid"}]'::jsonb, 'a blank name');
  return next is(tests.inv_err(format($q$select public.price_list_upsert(%L, jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'x'))$q$, c)) ->> 'code', 'NOT_FOUND', 'unknown id');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'price_lists' and action = 'update') >= 3, 'list updates are audited');
end $$;

-- ------------------------------------------------------------------ item_lookup: code, name, limits, inactive, query checks
create or replace function tests.test_catalog_13_lookup_search()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat13@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; i int; v_look jsonb; v_inactive uuid; v_audit bigint;
begin
  perform tests.set_claims(v_o);
  perform public.item_upsert(c, tests.inv_item('ABC-1', v_piece, jsonb_build_object('name_ar', 'سكر أبيض ناعم')));
  perform public.item_upsert(c, tests.inv_item('ABC-2', v_piece, jsonb_build_object('name_ar', 'سكر بني')));
  perform public.item_upsert(c, tests.inv_item('ZZ-9', v_piece, jsonb_build_object('name_ar', 'شاي أحمر', 'name_en', 'Red tea',
          'units', jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('ZZ9-BC'))))));
  v_inactive := (public.item_upsert(c, tests.inv_item('OFF-1', v_piece, jsonb_build_object('name_ar', 'سكر قديم', 'is_active', false))) ->> 'id')::uuid;

  v_look := public.item_lookup(c, 'abc-1', v_b);
  return next is(jsonb_array_length(v_look -> 'items'), 1, 'the code matches ignoring case');
  return next is(v_look -> 'items' -> 0 ->> 'match', 'code', '... match code');
  v_look := public.item_lookup(c, 'ZZ9-BC', v_b);
  return next is(v_look -> 'items' -> 0 ->> 'code', 'ZZ-9', 'a text barcode matches exactly');
  return next is(jsonb_array_length(public.item_lookup(c, 'ZZ9-b', v_b) -> 'items'), 0, 'a barcode is matched exactly, not partly');
  v_look := public.item_lookup(c, 'سكر', v_b);
  return next is(jsonb_array_length(v_look -> 'items'), 2, 'the name search finds both active sugars');
  return next ok(not (v_look::text like '%سكر قديم%'), 'an inactive item is not listed');
  return next is(v_look -> 'items' -> 0 ->> 'match', 'name', '... match name');
  return next is(jsonb_array_length(public.item_lookup(c, 'ناعم', v_b) -> 'items'), 1, 'a word inside the name');
  return next is(public.item_lookup(c, 'سكر ابيض', v_b) -> 'items' -> 0 ->> 'code', 'ABC-1', 'a similar name (أ vs ا) is found first by trigram similarity');
  return next is(jsonb_array_length(public.item_lookup(c, 'غير موجود', v_b) -> 'items'), 0, 'nothing matches');
  return next is((public.item_lookup(c, '%', v_b) -> 'items'), '[]'::jsonb, 'a wildcard character is not a wildcard');
  -- a barcode match ranks before a name match of another item (final fix wave, I-4: a barcode is printable ASCII, so the word is Latin, and so is part of
  -- the name of TEA-N)
  perform public.item_upsert(c, tests.inv_item('TEA-N', v_piece, jsonb_build_object('name_ar', 'شاي tea')));
  perform public.item_upsert(c, tests.inv_item('BAR-1', v_piece, jsonb_build_object('name_ar', 'اسم', 'units',
    jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('tea'))))));
  return next is(public.item_lookup(c, 'tea', v_b) -> 'items' -> 0 ->> 'code', 'BAR-1', 'a barcode match comes before a name match');
  return next is(jsonb_array_length(public.item_lookup(c, 'tea', v_b) -> 'items'), 2, '... and the name match (TEA-N) follows');
  -- at most 20
  for i in 1..25 loop
    perform public.item_upsert(c, tests.inv_item('LIM-' || i, v_piece, jsonb_build_object('name_ar', 'حليب ' || i)));
  end loop;
  return next is(jsonb_array_length(public.item_lookup(c, 'حليب', v_b) -> 'items'), 20, 'at most 20 results');
  -- the query
  return next is(tests.inv_verrs(format($q$select public.item_lookup(%L, '   ', %L)$q$, c, v_b)), '[{"field":"query","code":"invalid"}]'::jsonb, 'a blank query');
  return next is(tests.inv_verrs(format($q$select public.item_lookup(%L, null, %L)$q$, c, v_b)), '[{"field":"query","code":"invalid"}]'::jsonb, 'a null query');
  return next is(tests.inv_verrs(format($q$select public.item_lookup(%L, %L, %L)$q$, c, repeat('x', 101), v_b)), '[{"field":"query","code":"invalid"}]'::jsonb, 'a query over 100 characters');
  return next is(tests.inv_err(format($q$select public.item_lookup(%L, 'x', %L, %L)$q$, c, v_b, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'an unknown price list');
  -- the lookup writes nothing
  select count(*) into v_audit from audit.log where company_id = c;
  perform public.item_lookup(c, 'سكر', v_b);
  return next is((select count(*) from audit.log where company_id = c), v_audit, 'the lookup writes no audit rows');
end $$;

-- ------------------------------------------------------------------ permissions and states
create or replace function tests.test_catalog_14_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat14@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_cashier uuid := tests.create_user('cat14c@x.test'); v_store uuid := tests.create_user('cat14s@x.test');
  v_acct uuid := tests.create_user('cat14a@x.test'); v_out uuid := tests.create_user('cat14o@x.test');
  v_id uuid; v_iu uuid; v_u uuid; v_sql text; v_case text[]; v_cases text[][];
begin
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('PM1', v_piece, jsonb_build_object('prices',
            jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 10))))) ->> 'id')::uuid;
  v_iu := tests.inv_iu(c, v_id, v_piece);
  perform tests.add_member(c, v_cashier, 'cashier', array['MAIN']);
  perform tests.add_member(c, v_store, 'storekeeper');
  perform tests.add_member(c, v_acct, 'accountant');

  v_cases := array[
    ['item_upsert', format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('PM2', v_piece)), 'inventory.items.manage'],
    ['barcode_generate', format($q$select public.barcode_generate(%L, %L)$q$, c, v_iu), 'inventory.items.manage'],
    ['price_list_upsert', format($q$select public.price_list_upsert(%L, '{"name_ar":"x"}'::jsonb)$q$, c), 'inventory.prices.manage'],
    ['branch_price_set', format($q$select public.branch_price_set(%L, %L, %L, %L, 5)$q$, c, v_b, v_retail, v_iu), 'inventory.prices.manage'],
    ['item_prices_bulk_update', format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L), 5)$q$, c, v_retail), 'inventory.prices.manage']];
  foreach v_case slice 1 in array v_cases loop
    foreach v_u in array array[v_cashier, v_store, v_acct] loop
      perform tests.set_claims(v_u);
      return next is(tests.inv_err(v_case[2]) ->> 'code', 'INSUFFICIENT_PERMISSION',
        v_case[1] || ': ' || (select role from public.company_members where company_id = c and user_id = v_u) || ' => INSUFFICIENT_PERMISSION');
    end loop;
    perform tests.set_claims(v_cashier);
    return next is(tests.inv_err(v_case[2]) -> 'detail' ->> 'permission', v_case[3], v_case[1] || ': the detail names the permission');
    perform tests.set_claims(v_out);
    return next is(tests.inv_err(v_case[2]) ->> 'code', 'NOT_A_MEMBER', v_case[1] || ': a non-member => NOT_A_MEMBER');
    perform tests.set_claims(null);
    return next is(tests.inv_err(v_case[2]) ->> 'code', 'NOT_AUTHENTICATED', v_case[1] || ': no session => NOT_AUTHENTICATED');
  end loop;

  -- the lookup is open to every member of the company, not to others
  perform tests.set_claims(v_cashier);
  return next lives_ok(format($q$select public.item_lookup(%L, 'PM1', %L)$q$, c, v_b), 'a cashier can use item_lookup');
  perform tests.set_claims(v_store);
  return next lives_ok(format($q$select public.item_lookup(%L, 'PM1', %L)$q$, c, v_b), 'a storekeeper can use item_lookup');
  perform tests.set_claims(v_out);
  return next is(tests.inv_err(format($q$select public.item_lookup(%L, 'PM1', %L)$q$, c, v_b)) ->> 'code', 'NOT_A_MEMBER', 'a non-member cannot');
  perform tests.set_claims(null);
  return next is(tests.inv_err(format($q$select public.item_lookup(%L, 'PM1', %L)$q$, c, v_b)) ->> 'code', 'NOT_AUTHENTICATED', 'no session cannot');

  -- a read-only company: writes are refused, the lookup still works
  update public.companies set status = 'read_only' where id = c;
  perform tests.set_claims(v_o);
  foreach v_case slice 1 in array v_cases loop
    return next is(tests.inv_err(v_case[2]) ->> 'code', 'SUBSCRIPTION_READ_ONLY', v_case[1] || ': read-only company => SUBSCRIPTION_READ_ONLY');
  end loop;
  return next lives_ok(format($q$select public.item_lookup(%L, 'PM1', %L)$q$, c, v_b), 'a read-only company can still look items up');
end $$;

-- ------------------------------------------------------------------ isolation, RLS and grants
create or replace function tests.test_catalog_15_rls_and_isolation()
returns setof text language plpgsql as $$
declare
  r1 jsonb := tests.inv_new('cat15a@x.test'); c1 uuid := (r1 ->> 'company')::uuid; v_o1 uuid := (r1 ->> 'user')::uuid;
  r2 jsonb := tests.inv_new('cat15b@x.test'); c2 uuid := (r2 ->> 'company')::uuid; v_o2 uuid := (r2 ->> 'user')::uuid;
  v_id1 uuid; v_cat uuid := gen_random_uuid(); t text; v_n bigint;
begin
  insert into public.item_categories (id, company_id, name_ar) values (v_cat, c1, 'تصنيف');
  perform tests.set_claims(v_o1);
  v_id1 := (public.item_upsert(c1, tests.inv_item('ISO1', (r1 ->> 'piece')::uuid, jsonb_build_object('prices',
              jsonb_build_array(jsonb_build_object('price_list_id', (r1 ->> 'retail')::uuid, 'unit_id', (r1 ->> 'piece')::uuid, 'price', 5)),
              'units', jsonb_build_array(jsonb_build_object('unit_id', (r1 ->> 'piece')::uuid, 'factor', 1, 'barcodes', jsonb_build_array('ISOBC')))))) ->> 'id')::uuid;
  perform public.branch_price_set(c1, (r1 ->> 'branch')::uuid, (r1 ->> 'retail')::uuid, tests.inv_iu(c1, v_id1, (r1 ->> 'piece')::uuid), 4);

  -- company 2's owner sees none of company 1's catalog, directly or through lookup
  perform tests.as_user(v_o2);
  foreach t in array array['item_categories', 'units', 'price_lists', 'items', 'item_units', 'item_barcodes', 'item_prices', 'branch_item_prices'] loop
    execute format('select count(*) from public.%I where company_id = %L', t, c1) into v_n;
    return next is(v_n, 0::bigint, t || ': another company sees no rows');
  end loop;
  return next is((select count(*)::int from public.units where company_id = c2), 5, 'a member reads his own units through RLS');
  return next is((select count(*)::int from public.price_lists where company_id = c2), 2, '... and his own price lists');
  return next is(tests.inv_err(format($q$select public.item_lookup(%L, 'ISOBC', null)$q$, c1)) ->> 'code', 'NOT_A_MEMBER', 'lookup into another company');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'name_ar', 'x'))$q$, c1, v_id1)) ->> 'code', 'NOT_A_MEMBER', 'upsert into another company');
  -- company 2 cannot touch company 1's rows through its own company id either
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'name_ar', 'x'))$q$, c2, v_id1)) ->> 'code', 'NOT_FOUND', 'an item id of another company is NOT_FOUND');
  -- no direct writes
  return next throws_ok(format($q$insert into public.items (company_id, code, name_ar, base_unit_id) values (%L, 'X', 'x', %L)$q$, c2, (r2 ->> 'piece')::uuid),
    '42501', null, 'no direct insert into items');
  return next throws_ok(format($q$update public.price_lists set name_ar = 'x' where company_id = %L$q$, c2), '42501', null, 'no direct update of price_lists');
  return next throws_ok(format($q$delete from public.units where company_id = %L$q$, c2), '42501', null, 'no direct delete of units');
  perform tests.as_postgres();
  -- composite foreign keys: a row cannot point at another company's parent
  return next throws_ok(format($q$insert into public.items (company_id, code, name_ar, base_unit_id) values (%L, 'X', 'x', %L)$q$, c2, (r1 ->> 'piece')::uuid),
    '23503', null, 'an item cannot use another company''s unit');
  return next throws_ok(format($q$insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price) values (%L, %L, %L, %L, 1)$q$,
    c2, (r2 ->> 'retail')::uuid, v_id1, tests.inv_iu(c1, v_id1, (r1 ->> 'piece')::uuid)), '23503', null, 'a price cannot point at another company''s item unit');
  return next throws_ok(format($q$insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode) values (%L, %L, %L, 'ZZ')$q$,
    c1, gen_random_uuid(), tests.inv_iu(c1, v_id1, (r1 ->> 'piece')::uuid)), '23503', null, 'a barcode''s unit must belong to its item');
  return next throws_ok(format($q$insert into public.items (company_id, code, name_ar, base_unit_id, kind, track_batches) values (%L, 'SV', 'x', %L, 'service', true)$q$,
    c1, (r1 ->> 'piece')::uuid), '23514', null, 'the database refuses a service that tracks batches');
  return next throws_ok(format($q$insert into public.items (company_id, code, name_ar, base_unit_id, is_weighed) values (%L, 'WG', 'x', %L, true)$q$,
    c1, (r1 ->> 'piece')::uuid), '23514', null, 'the database refuses a weighed item without a scale code');
  return next throws_ok(format($q$insert into public.item_units (company_id, item_id, unit_id, factor) values (%L, %L, %L, 0)$q$,
    c1, v_id1, (r1 ->> 'carton')::uuid), '23514', null, 'the database refuses factor 0');
  return next throws_ok(format($q$insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price) values (%L, %L, %L, %L, -1)$q$,
    c1, (r1 ->> 'wholesale')::uuid, v_id1, tests.inv_iu(c1, v_id1, (r1 ->> 'piece')::uuid)), '23514', null, 'the database refuses a negative price');
end $$;

-- ------------------------------------------------------------------ the backfill block of the migration (what CI runs on the upgraded database)
create or replace function tests.test_catalog_16_backfill_block()
returns setof text language plpgsql as $$
declare
  c uuid := gen_random_uuid(); v_o uuid := tests.create_user('cat16@x.test'); c_full uuid := (tests.inv_new('cat16f@x.test') ->> 'company')::uuid;
  v_fp text; v_fp2 text;
begin
  -- a company as T001 left it: no lists, no units
  c := tests.create_company_fixture(v_o);
  return next is((select count(*)::int from public.price_lists where company_id = c), 0, 'a T001 company has no price lists');
  return next is((select count(*)::int from public.units where company_id = c), 0, '... and no units');
  update public.units set name_ar = 'وحدتي' where company_id = c_full and name_ar = 'لتر';
  delete from public.units where company_id = c_full and name_ar = 'جرام';
  -- the migration's backfill block (a copy; scripts/__tests__/inv-backfill-drift.test.mjs keeps the copy identical), run without a user
  perform tests.set_claims(null);
  perform tests.inv_run_backfill();
  return next is((select count(*)::int from public.price_lists where company_id = c), 2, 'the backfill gives the company two price lists');
  return next is((select name_ar from public.price_lists where company_id = c and is_default), 'قطاعي', '... the default is قطاعي');
  return next is((select string_agg(name_ar, ',' order by name_ar collate "C") from public.price_lists where company_id = c), 'جملة,قطاعي', '... and جملة');
  return next is((select count(*)::int from public.units where company_id = c), 5, '... and five units');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'units' and action = 'insert' and user_id is null), 5,
                 'the backfill inserts are audited without a user');
  -- a company that already has units or lists is left alone
  return next is((select count(*)::int from public.units where company_id = c_full), 4, 'a company that already has units is left alone (one renamed, one deleted)');
  return next is((select count(*)::int from public.price_lists where company_id = c_full), 2, 'a company that already has lists is left alone');
  -- a second run changes nothing
  select md5(string_agg(id::text || name_ar || is_default::text, ',' order by id)) into v_fp from public.price_lists;
  select v_fp || md5(string_agg(id::text || name_ar, ',' order by id)) into v_fp from public.units;
  perform tests.inv_run_backfill();
  select md5(string_agg(id::text || name_ar || is_default::text, ',' order by id)) into v_fp2 from public.price_lists;
  select v_fp2 || md5(string_agg(id::text || name_ar, ',' order by id)) into v_fp2 from public.units;
  return next is(v_fp2, v_fp, 'a second run changes nothing');
end $$;

-- ------------------------------------------------------------------ review round 1: currency change (I-2), prices need inventory.prices.manage (I-3), limits
create or replace function tests.test_catalog_17_currency_change()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat17@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_id uuid; v_id2 uuid; e jsonb;
begin
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('CC1', v_piece, jsonb_build_object('prices',
            jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 1000))))) ->> 'id')::uuid;
  -- prices exist, no `prices` key: refused, nothing changes
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD'))$q$, c, v_id));
  return next is(e ->> 'code', 'IN_USE', 'a currency change with stored prices and no prices key => IN_USE');
  return next is(e -> 'detail' ->> 'field', 'price_currency', '... field price_currency');
  return next is((select price_currency from public.items where id = v_id), 'SDG', '... nothing changed');
  -- the same payload replaces all prices: allowed
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'price_currency', 'USD', 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 0.4))));
  return next is((select price_currency from public.items where id = v_id), 'USD', 'with prices replaced in the same payload the currency changes');
  return next is((select price from public.item_prices where item_id = v_id), 0.4::numeric, '... and the price is the new one');
  -- an empty prices set also counts as replacing all
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'price_currency', 'SDG', 'prices', '[]'::jsonb));
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 0, 'an empty prices set clears them and allows the change');
  -- branch prices: refused even with prices present
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 10))));
  perform public.branch_price_set(c, v_b, v_retail, tests.inv_iu(c, v_id, v_piece), 9);
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 1))))$q$, c, v_id, v_retail, v_piece));
  return next is(e ->> 'code', 'IN_USE', 'a currency change with branch prices => IN_USE even with prices');
  return next is(e -> 'detail' ->> 'reason', 'has_branch_prices', '... reason has_branch_prices');
  perform public.branch_price_set(c, v_b, v_retail, tests.inv_iu(c, v_id, v_piece), null);
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 1))))$q$, c, v_id, v_retail, v_piece),
    'after the branch price is removed the change goes through');
  -- an item with no prices changes currency freely; same currency with prices is no change
  v_id2 := (public.item_upsert(c, tests.inv_item('CC2', v_piece)) ->> 'id')::uuid;
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD'))$q$, c, v_id2), 'no prices: the currency changes freely');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'name_ar', 'x'))$q$, c, v_id),
    'the same currency is not a change');
end $$;

create or replace function tests.test_catalog_18_prices_need_prices_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat18@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid; v_wh uuid := (r ->> 'wholesale')::uuid;
  v_store uuid := tests.create_user('cat18s@x.test'); v_id uuid; e jsonb;
  v_price jsonb := jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 10));
begin
  perform tests.add_member(c, v_store, 'storekeeper');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'storekeeper', 'inventory.items.manage', true);
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('PP1', v_piece, jsonb_build_object('prices', v_price))) ->> 'id')::uuid;
  perform tests.set_claims(v_store);
  -- items.manage only
  return next lives_ok(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('PP2', v_piece)), 'items.manage alone creates an item without prices');
  return next lives_ok(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('PP3', v_piece, jsonb_build_object('prices', '[]'::jsonb))), 'an empty prices set is no price change');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('PP4', v_piece, jsonb_build_object('prices', v_price))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a new item with prices needs prices.manage too');
  return next is(e -> 'detail' ->> 'permission', 'inventory.prices.manage', '... the detail names it');
  return next is((select count(*)::int from public.items where company_id = c and code = 'PP4'), 0, '... and nothing was written');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 11))))$q$, c, v_id, v_retail, v_piece)) ->> 'code',
        'INSUFFICIENT_PERMISSION', 'a different price value needs prices.manage');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 10),
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 9))))$q$, c, v_id, v_retail, v_piece, v_wh, v_piece)) ->> 'code',
        'INSUFFICIENT_PERMISSION', 'an added price needs prices.manage');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'prices', '[]'::jsonb))$q$, c, v_id)) ->> 'code',
        'INSUFFICIENT_PERMISSION', 'removing the prices needs prices.manage');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'name_ar', 'جديد', 'prices', %L::jsonb))$q$, c, v_id, v_price),
    'sending the unchanged prices is not a price change');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'name_ar', 'جديد 2'))$q$, c, v_id), 'a payload without prices needs no prices.manage');
  -- with the second permission too
  perform tests.set_claims(v_o);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'storekeeper', 'inventory.prices.manage', true);
  perform tests.set_claims(v_store);
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 12))))$q$, c, v_id, v_retail, v_piece), 'with both permissions the price changes');
  return next is((select price from public.item_prices where item_id = v_id), 12::numeric, '... and is stored');
end $$;

create or replace function tests.test_catalog_19_limits_and_races()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat19@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_id uuid; v_iu uuid; v_ic uuid; i int; e jsonb;
begin
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('LM1', v_piece, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', v_piece, 'factor', 1, 'barcodes', jsonb_build_array('LMB1')),
            jsonb_build_object('unit_id', v_carton, 'factor', 6)),
            'prices', jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 9000000000000000))))) ->> 'id')::uuid;
  v_iu := tests.inv_iu(c, v_id, v_piece); v_ic := tests.inv_iu(c, v_id, v_carton);
  -- bulk update overflow
  e := tests.inv_err(format($q$select public.item_prices_bulk_update(%L, jsonb_build_object('price_list_id', %L::uuid), 500)$q$, c, v_retail));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'a bulk update that overflows numeric(20,4) is VALIDATION_FAILED, not a numeric error');
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"percent","code":"overflow"}]'::jsonb, '... {field:percent, code:overflow}');
  return next is((select price from public.item_prices where item_id = v_id), 9000000000000000::numeric, '... and nothing changed');
  -- barcode_generate: 20 per unit, as item_upsert
  for i in 1..19 loop
    perform public.barcode_generate(c, v_iu);
  end loop;
  return next is((select count(*)::int from public.item_barcodes where item_unit_id = v_iu), 20, '19 generated + 1 = 20 barcodes on the unit');
  e := tests.inv_err(format($q$select public.barcode_generate(%L, %L)$q$, c, v_iu));
  return next ok(e ->> 'code' = 'VALIDATION_FAILED' and e -> 'detail' -> 'errors' @> '[{"field":"item_unit_id","code":"too_many_barcodes"}]'::jsonb,
    'the 21st barcode on a unit is refused');
  return next lives_ok(format($q$select public.barcode_generate(%L, %L)$q$, c, v_ic), 'another unit still generates');
  -- an item_upsert that echoes the 20 barcodes is valid
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', jsonb_build_array(
        jsonb_build_object('unit_id', %L::uuid, 'factor', 1, 'barcodes', %L::jsonb), jsonb_build_object('unit_id', %L::uuid, 'factor', 6))))$q$,
        c, v_id, v_piece, (select jsonb_agg(barcode) from public.item_barcodes where item_unit_id = v_iu), v_carton),
    'item_upsert accepts the 20 barcodes of a unit back');
  -- the unique-violation path (a barcode moved onto a unit while the unit holding it is sent without the key) carries the value
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', jsonb_build_array(
        jsonb_build_object('unit_id', %L::uuid, 'factor', 1),
        jsonb_build_object('unit_id', %L::uuid, 'factor', 6, 'barcodes', jsonb_build_array('LMB1')))))$q$, c, v_id, v_piece, v_carton));
  return next is(e ->> 'code', 'DUPLICATE', 'a barcode still held by a unit left without the key => DUPLICATE');
  return next is(e -> 'detail' ->> 'field', 'barcode', '... field barcode');
  return next is(e -> 'detail' ->> 'barcode', 'LMB1', '... and it names the barcode');
end $$;

-- ------------------------------------------------------------------ review round 2: I-A (currency flip with unchanged prices), I-B (dropping a priced unit)
create or replace function tests.test_catalog_20_currency_flip_needs_changed_prices()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat20@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_store uuid := tests.create_user('cat20s@x.test'); v_id uuid; e jsonb;
  v_units jsonb := jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1),
                                     jsonb_build_object('unit_id', v_carton, 'factor', 6));
begin
  perform tests.add_member(c, v_store, 'storekeeper');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'storekeeper', 'inventory.items.manage', true);
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('FL1', v_piece, jsonb_build_object('units', v_units, 'prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 1000),
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 5500))))) ->> 'id')::uuid;
  -- identical set: refused even for the owner
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 1000),
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 5500))))$q$, c, v_id, v_retail, v_piece, v_retail, v_carton));
  return next is(e ->> 'code', 'IN_USE', 'a currency flip with the identical prices => IN_USE');
  return next is(e -> 'detail' ->> 'reason', 'prices_unchanged', '... reason prices_unchanged');
  -- half changed: the carton price survives unchanged
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 0.4),
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 5500))))$q$, c, v_id, v_retail, v_piece, v_retail, v_carton));
  return next is(e -> 'detail' ->> 'reason', 'prices_unchanged', 'a half-changed set (carton unchanged) is refused too');
  return next is((select price_currency from public.items where id = v_id), 'SDG', '... nothing changed');
  -- items.manage only: needs prices.manage for the flip, even before the guard
  perform tests.set_claims(v_store);
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 1000),
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 5500))))$q$, c, v_id, v_retail, v_piece, v_retail, v_carton));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'items.manage alone cannot flip the currency with identical prices');
  return next is(e -> 'detail' ->> 'permission', 'inventory.prices.manage', '... the detail names prices.manage');
  -- every price replaced: allowed for the owner, and audited
  perform tests.set_claims(v_o);
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'price_currency', 'USD', 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 0.4),
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 2.2))));
  return next is((select price_currency from public.items where id = v_id), 'USD', 'every price replaced: the currency changes');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'price_currency_change' and record_id = v_id
                     and new_data ->> 'from' = 'SDG' and new_data ->> 'to' = 'USD'), 1, '... and an audit event marks the currency change');
end $$;

create or replace function tests.test_catalog_21_dropping_a_priced_unit_needs_prices_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat21@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid;
  v_retail uuid := (r ->> 'retail')::uuid; v_store uuid := tests.create_user('cat21s@x.test'); v_id uuid; v_id2 uuid; e jsonb;
  v_units jsonb := jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1),
                                     jsonb_build_object('unit_id', v_carton, 'factor', 6));
  v_base_only jsonb := jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1));
begin
  perform tests.add_member(c, v_store, 'storekeeper');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'storekeeper', 'inventory.items.manage', true);
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('DU1', v_piece, jsonb_build_object('units', v_units, 'prices', jsonb_build_array(
            jsonb_build_object('price_list_id', v_retail, 'unit_id', v_carton, 'price', 5500))))) ->> 'id')::uuid;
  perform public.branch_price_set(c, v_b, v_retail, tests.inv_iu(c, v_id, v_carton), 5400);
  v_id2 := (public.item_upsert(c, tests.inv_item('DU2', v_piece, jsonb_build_object('units', v_units))) ->> 'id')::uuid;

  perform tests.set_claims(v_store);
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', %L::jsonb))$q$, c, v_id, v_base_only));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'dropping a unit that has prices without prices.manage => INSUFFICIENT_PERMISSION');
  return next is(e -> 'detail' ->> 'permission', 'inventory.prices.manage', '... names prices.manage');
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 1, '... the list price is still there');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c), 1, '... and so is the branch price');
  return next is((select count(*)::int from public.item_units where item_id = v_id), 2, '... and the unit');
  -- a priceless unit can be dropped with items.manage alone
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', %L::jsonb))$q$, c, v_id2, v_base_only),
    'dropping a unit without prices needs no prices.manage');
  -- the holder of prices.manage may
  perform tests.set_claims(v_o);
  perform public.item_upsert(c, jsonb_build_object('id', v_id, 'units', v_base_only));
  return next is((select count(*)::int from public.item_prices where item_id = v_id), 0, 'with prices.manage the unit goes with its prices');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c), 0, '... and its branch prices');
end $$;

-- ------------------------------------------------------------------ review round 2 (R8): role_override_set for inventory.items.manage / prices.manage
create or replace function tests.test_catalog_22_role_override_inventory_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat22@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_piece uuid := (r ->> 'piece')::uuid; v_retail uuid := (r ->> 'retail')::uuid;
  v_bm uuid := tests.create_user('cat22b@x.test'); v_id uuid; e jsonb; j jsonb;
  v_price jsonb := jsonb_build_array(jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 10));
begin
  perform tests.add_member(c, v_bm, 'branch_manager');
  perform tests.set_claims(v_o);
  v_id := (public.item_upsert(c, tests.inv_item('RO0', v_piece)) ->> 'id')::uuid;
  -- default: not granted
  perform tests.set_claims(v_bm);
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('RO1', v_piece))) ->> 'code',
    'INSUFFICIENT_PERMISSION', 'by default a branch manager cannot manage items');
  -- the owner grants both
  perform tests.set_claims(v_o);
  j := public.role_override_set(c, 'branch_manager', 'inventory.items.manage', true);
  return next is(j, jsonb_build_object('role', 'branch_manager', 'permission', 'inventory.items.manage', 'granted', true), 'the owner grants items.manage');
  perform public.role_override_set(c, 'branch_manager', 'inventory.prices.manage', true);
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'company_role_overrides'
                     and action = 'insert' and new_data ->> 'permission' = 'inventory.prices.manage'), 1, 'the grant is audited (table trigger)');
  perform tests.set_claims(v_bm);
  return next lives_ok(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('RO2', v_piece, jsonb_build_object('prices', v_price))),
    'the override is honoured: the branch manager creates an item with prices');
  return next lives_ok(format($q$select public.branch_price_set(%L, %L, %L, %L, 5)$q$, c, (r ->> 'branch')::uuid, v_retail,
    tests.inv_iu(c, (select id from public.items where company_id = c and code = 'RO2'), v_piece)), '... and sets a branch price');
  -- revoked
  perform tests.set_claims(v_o);
  perform public.role_override_set(c, 'branch_manager', 'inventory.items.manage', false);
  perform tests.set_claims(v_bm);
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('RO3', v_piece))) ->> 'code',
    'INSUFFICIENT_PERMISSION', 'after the owner withdraws it the branch manager cannot');
  -- limits: other roles and the owner
  perform tests.set_claims(v_o);
  e := tests.inv_err(format($q$select public.role_override_set(%L, 'cashier', 'inventory.prices.manage', true)$q$, c));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'another role cannot be granted prices.manage');
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'role', 'code', 'invalid')), '... field role invalid');
  return next is(tests.inv_err(format($q$select public.role_override_set(%L, 'accountant', 'inventory.items.manage', true)$q$, c)) ->> 'code',
    'VALIDATION_FAILED', 'nor items.manage');
  return next is(tests.inv_err(format($q$select public.role_override_set(%L, 'owner', 'inventory.items.manage', true)$q$, c)) ->> 'code',
    'VALIDATION_FAILED', 'nor the owner role');
  -- the existing whitelist is unchanged for other roles
  return next lives_ok(format($q$select public.role_override_set(%L, 'cashier', 'pos.price.override', true)$q$, c), 'the three old permissions still work for any role');
  -- a non-owner (even with an override) still cannot call it
  perform tests.set_claims(v_bm);
  return next is(tests.inv_err(format($q$select public.role_override_set(%L, 'branch_manager', 'inventory.items.manage', true)$q$, c)) ->> 'code',
    'INSUFFICIENT_PERMISSION', 'a branch manager cannot grant himself');
end $$;

-- ------------------------------------------------------------------ review round 3: I-C branch scope on unit drop, m-E, m-F, m-G
create or replace function tests.test_catalog_23_branch_scope_and_edges()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.inv_new('cat23@x.test'); c uuid := (r ->> 'company')::uuid; v_o uuid := (r ->> 'user')::uuid;
  v_b1 uuid := (r ->> 'branch')::uuid; v_piece uuid := (r ->> 'piece')::uuid; v_carton uuid := (r ->> 'carton')::uuid;
  v_retail uuid := (r ->> 'retail')::uuid; v_b2 uuid; v_bm uuid := tests.create_user('cat23b@x.test');
  v_sus uuid := tests.create_user('cat23s@x.test'); v_st uuid := tests.create_user('cat23t@x.test');
  v_id uuid; v_id2 uuid; v_id3 uuid; e jsonb;
  v_units jsonb := jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1), jsonb_build_object('unit_id', v_carton, 'factor', 6));
  v_base_only jsonb := jsonb_build_array(jsonb_build_object('unit_id', v_piece, 'factor', 1));
begin
  perform tests.set_claims(v_o);
  v_b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  perform tests.add_member(c, v_bm, 'branch_manager', array['MAIN']);
  perform tests.add_member(c, v_sus, 'branch_manager', null, 'suspended');
  perform tests.add_member(c, v_st, 'storekeeper');
  perform public.role_override_set(c, 'branch_manager', 'inventory.items.manage', true);
  perform public.role_override_set(c, 'branch_manager', 'inventory.prices.manage', true);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'storekeeper', 'inventory.items.manage', true);

  v_id := (public.item_upsert(c, tests.inv_item('BS1', v_piece, jsonb_build_object('units', v_units))) ->> 'id')::uuid;
  v_id2 := (public.item_upsert(c, tests.inv_item('BS2', v_piece, jsonb_build_object('units', v_units))) ->> 'id')::uuid;
  perform public.branch_price_set(c, v_b1, v_retail, tests.inv_iu(c, v_id, v_carton), 5);
  perform public.branch_price_set(c, v_b2, v_retail, tests.inv_iu(c, v_id, v_carton), 6);
  perform public.branch_price_set(c, v_b1, v_retail, tests.inv_iu(c, v_id2, v_carton), 7);

  v_id3 := (public.item_upsert(c, tests.inv_item('BS4', v_piece)) ->> 'id')::uuid;

  -- I-C: a MAIN-only manager with both permissions
  perform tests.set_claims(v_bm);
  return next is(tests.inv_err(format($q$select public.branch_price_set(%L, %L, %L, %L, 1)$q$, c, v_b2, v_retail, tests.inv_iu(c, v_id, v_carton))) ->> 'code',
    'BRANCH_OUT_OF_SCOPE', 'the branch manager cannot set a price in B2');
  e := tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', %L::jsonb))$q$, c, v_id, v_base_only));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'dropping a unit with a B2 branch price => BRANCH_OUT_OF_SCOPE');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c and branch_id = v_b2), 1, '... the B2 price is still there');
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'units', %L::jsonb))$q$, c, v_id2, v_base_only),
    'a unit whose branch prices are all in his branches can be dropped');
  return next is((select count(*)::int from public.branch_item_prices where company_id = c and item_unit_id not in (select id from public.item_units)), 0, '... and its branch price went');

  -- m-F: a suspended member with the override gets nothing
  perform tests.set_claims(v_sus);
  return next isnt(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('BS3', v_piece))), null, 'a suspended member holding the override cannot manage items');

  -- m-F: revoking prices.manage
  perform tests.set_claims(v_o);
  perform public.role_override_set(c, 'branch_manager', 'inventory.prices.manage', false);
  perform tests.set_claims(v_bm);
  e := tests.inv_err(format($q$select public.branch_price_set(%L, %L, %L, %L, 1)$q$, c, v_b1, v_retail, tests.inv_iu(c, v_id, v_carton)));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'after prices.manage is withdrawn the manager cannot set prices');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 3))))$q$, c, v_id, v_retail, v_piece)) ->> 'code',
    'INSUFFICIENT_PERMISSION', '... nor change prices through item_upsert');

  -- m-F: a currency change on an item with no prices by an items.manage-only member
  perform tests.set_claims(v_st);
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD'))$q$, c, v_id3),
    'items.manage alone may change the currency of an item with no list prices');

  -- m-G: a price of 0 is the same in both currencies
  perform tests.set_claims(v_o);
  perform public.item_upsert(c, jsonb_build_object('id', v_id3, 'price_currency', 'SDG', 'prices', '[]'::jsonb));
  perform public.item_upsert(c, jsonb_build_object('id', v_id3, 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 0))));
  return next lives_ok(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 0))))$q$, c, v_id3, v_retail, v_piece), 'a price of 0 may be re-sent on a currency change');
  -- ... but a non-zero price still may not (5 SDG -> 5 USD)
  perform public.item_upsert(c, jsonb_build_object('id', v_id3, 'price_currency', 'SDG', 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 5))));
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, jsonb_build_object('id', %L::uuid, 'price_currency', 'USD', 'prices', jsonb_build_array(
        jsonb_build_object('price_list_id', %L::uuid, 'unit_id', %L::uuid, 'price', 5))))$q$, c, v_id3, v_retail, v_piece)) -> 'detail' ->> 'reason',
    'prices_unchanged', 'a non-zero price re-sent is still refused');
  -- the documented two-step way
  perform public.item_upsert(c, jsonb_build_object('id', v_id3, 'price_currency', 'USD', 'prices', '[]'::jsonb));
  perform public.item_upsert(c, jsonb_build_object('id', v_id3, 'prices', jsonb_build_array(
    jsonb_build_object('price_list_id', v_retail, 'unit_id', v_piece, 'price', 5))));
  return next is((select price_currency || ':' || (select price::text from public.item_prices where item_id = v_id3 limit 1) from public.items where id = v_id3),
    'USD:5.0000', 'two steps make 5 SDG into 5 USD');

  -- m-E: an unknown unit is NOT_FOUND for both RPCs
  return next is(tests.inv_err(format($q$select public.barcode_generate(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'barcode_generate on an unknown unit => NOT_FOUND');
  return next is(tests.inv_err(format($q$select public.branch_price_set(%L, %L, %L, %L, 1)$q$, c, v_b1, v_retail, gen_random_uuid())) ->> 'code',
    'VALIDATION_FAILED', 'branch_price_set on an unknown unit => VALIDATION_FAILED not_found (unchanged)');
end $$;
