-- T009 PR B (migrations 20270123000010-13): the items' optional fields: what item_upsert takes and refuses, who may, what is audited; the bucket of the
-- images for every role and another company; the import; the search. The rules of the sales, the till, the purchases and the reports: ../t9b_sales, ../t9b_till, ../t9b_stock.
-- Fixtures: tests.po_new (purchases_orders), tests.inv_* (inventory catalog), tests.t9a (t9a_parties), tests.logo_try (platform_logo).

-- 'field:code' of every error of a refusal, in order
create or replace function tests.t9b_errs(v jsonb)
returns text language sql immutable as $$
  select string_agg((e ->> 'field') || ':' || (e ->> 'code'), ' ' order by n) from jsonb_array_elements(coalesce(v #> '{detail,errors}', '[]'::jsonb)) with ordinality x(e, n) $$;
-- item_upsert of the fixture's item (or a new one) as a user
create or replace function tests.t9b(r jsonb, p_user text, p_item text, p jsonb)
returns jsonb language sql as $$ select tests.t9a(r, p_user, 'item_upsert', case when p_item is null then p else p || jsonb_build_object('id', r -> p_item) end) $$;
-- the optional fields of an item as stored
create or replace function tests.t9b_opt(p_id uuid)
returns jsonb language sql stable as $$
  select jsonb_strip_nulls(jsonb_build_object('sale', i.sale_unit_id, 'buy', i.purchase_unit_id, 'sellable', i.is_sellable, 'purchasable', i.is_purchasable,
           'min', trim_scale(i.min_sale_price), 'reorder', trim_scale(i.reorder_qty), 'sup', i.preferred_supplier_id, 'desc', i.description, 'brand', i.brand, 'hs', i.hs_code,
           'kg', trim_scale(i.weight_kg), 'm3', trim_scale(i.volume_m3), 'img', i.image_path, 'thumb', i.thumb_path)) from public.items i where i.id = p_id $$;

-- ------------------------------------------------------------------ 01 the fields
create or replace function tests.test_t9b_01_fields()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b01@x.test'); r2 jsonb := tests.po_new('t9b01b@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); a uuid := tests.tr_k(r, 'a');
  v jsonb; before jsonb; f text; bad jsonb; x int;
begin
  return next is(tests.t9b_opt(a), '{"sellable": true, "purchasable": true}'::jsonb, 'an item that says nothing: for sale, bought, and nothing else');
  before := (select to_jsonb(i) from public.items i where i.id = bi);
  v := tests.t9b(r, 'user', 'bi', jsonb_build_object('sale_unit_id', r -> 'carton', 'purchase_unit_id', r -> 'carton', 'min_sale_price', 35.5, 'reorder_qty', 240, 'preferred_supplier_id', r -> 's2',
         'description', E'  سطر أول\r\nسطر ثانٍ ', 'brand', ' كنار ', 'hs_code', '٨٤٧١.30-00', 'weight_kg', 0.35, 'volume_m3', 0.000125, 'is_sellable', false, 'is_purchasable', false));
  return next is(v ->> 'created', 'false', 'every field in one save');
  return next is(tests.t9b_opt(bi), jsonb_build_object('sale', r -> 'carton', 'buy', r -> 'carton', 'sellable', false, 'purchasable', false, 'min', 35.5, 'reorder', 240, 'sup', r -> 's2',
                 'desc', E'سطر أول\nسطر ثانٍ', 'brand', 'كنار', 'hs', '84713000', 'kg', 0.35, 'm3', 0.000125), 'as stored: trimmed, the HS code as Latin digits, the lines kept');
  return next is((select to_jsonb(i) from public.items i where i.id = bi) - array['sale_unit_id', 'purchase_unit_id', 'min_sale_price', 'reorder_qty', 'preferred_supplier_id', 'description', 'brand', 'hs_code',
                 'weight_kg', 'volume_m3', 'is_sellable', 'is_purchasable', 'updated_at', 'updated_by'],
                 before - array['sale_unit_id', 'purchase_unit_id', 'min_sale_price', 'reorder_qty', 'preferred_supplier_id', 'description', 'brand', 'hs_code', 'weight_kg', 'volume_m3', 'is_sellable',
                 'is_purchasable', 'updated_at', 'updated_by'], '... and no other column changed');
  return next ok(exists (select 1 from audit.log l where l.company_id = c and l.table_name = 'items' and l.record_id = bi and l.action = 'update' and l.user_id = tests.tr_k(r, 'user')
                          and l.new_data ->> 'brand' = 'كنار'), 'audited with who made it');
  before := tests.t9b_opt(bi);
  perform tests.t9b(r, 'user', 'bi', '{"name_en":"B one"}');
  return next is(tests.t9b_opt(bi), before, 'a save that names none of them changes none');
  -- shapes and bounds
  for f, bad in select * from (values ('is_sellable', '"yes"'::jsonb), ('is_sellable', 'null'), ('is_purchasable', '1'), ('min_sale_price', '-1'), ('min_sale_price', '"5"'), ('min_sale_price', '1.00001'),
      ('min_sale_price', '10000000000000000'), ('reorder_qty', '-0.5'), ('reorder_qty', '1.0000001'), ('weight_kg', '"1"'), ('weight_kg', '100000000000000'), ('volume_m3', '-1'), ('volume_m3', 'true'),
      ('description', to_jsonb(repeat('س', 2001))), ('description', to_jsonb(E'a\u0007b'::text)), ('description', '5'), ('brand', to_jsonb(repeat('b', 101))), ('brand', to_jsonb(E'a\nb'::text)), ('brand', '[]'),
      ('hs_code', '"12345"'), ('hs_code', '"1234567890123"'), ('hs_code', '"8471a0"'), ('hs_code', '847130'), ('preferred_supplier_id', '"x"'), ('preferred_supplier_id', '3'),
      ('sale_unit_id', '"x"'), ('purchase_unit_id', '7')) t(p, q) loop
    return next is(tests.t9b_errs(tests.t9b(r, 'user', 'bi', jsonb_build_object(f, bad))), f || ':invalid', f || ' ' || left(bad::text, 20) || ': refused');
  end loop;
  return next is(tests.t9b_opt(bi), before, 'nothing of a refused save is kept');
  v := tests.t9b(r, 'user', 'bi', jsonb_build_object('description', repeat('س', 2000), 'brand', repeat('b', 100), 'hs_code', '123456789012', 'min_sale_price', 9999999999999999.9999, 'reorder_qty', 0.000001));
  return next is(v ->> 'created', 'false', 'each at its longest');
  v := tests.t9b(r, 'user', 'bi', '{"min_sale_price":0,"reorder_qty":0,"weight_kg":0,"volume_m3":0,"hs_code":" ","brand":"","description":null,"preferred_supplier_id":null,"sale_unit_id":null,"purchase_unit_id":null,"is_sellable":true,"is_purchasable":true}');
  return next is(tests.t9b_opt(bi), '{"sellable": true, "purchasable": true}'::jsonb, 'zero, blank and null clear each');
  -- the preferred supplier
  return next is(tests.t9b_errs(tests.t9b(r, 'user', 'bi', jsonb_build_object('preferred_supplier_id', r2 -> 's1'))), 'preferred_supplier_id:not_found', 'another company''s supplier');
  perform tests.t9b(r, 'user', 'bi', jsonb_build_object('preferred_supplier_id', r -> 's1'));
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'is_active', false));
  return next is(tests.t9b(r, 'user', 'bi', jsonb_build_object('preferred_supplier_id', r -> 's1')) ->> 'created', 'false', 'a stopped supplier stays where he is');
  return next is(tests.t9b_errs(tests.t9b(r, 'user', 'a', jsonb_build_object('preferred_supplier_id', r -> 's1'))), 'preferred_supplier_id:inactive', '... and is given to no other item');
  -- who
  foreach f in array array['cash_u', 'km_u'] loop
    v := tests.t9b(r, f, 'a', '{"brand":"x"}');
    return next is(v ->> 'code', case when private.role_grants(c, (select role from public.company_members where company_id = c and user_id = tests.tr_k(r, f)), 'inventory.items.manage') then null else 'INSUFFICIENT_PERMISSION' end,
                   f || ': as his right over items says');
  end loop;
  return next is(tests.t9a(r2, 'user', 'item_upsert', jsonb_build_object('id', a, 'brand', 'x')) ->> 'code', 'NOT_FOUND', 'another company''s item');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format('update public.items set brand = ''x'' where id = %L', a), '42501', null, 'no write but through the RPC');
  perform tests.as_postgres();
  -- the columns hold the rules whoever writes
  for f in select unnest(array['min_sale_price = 0', 'reorder_qty = -1', 'weight_kg = 0', 'volume_m3 = 0', 'hs_code = ''84.71''', 'brand = '' ''', 'image_path = ''x''']) loop
    return next throws_ok(format('update public.items set %s where id = %L', f, a), '23514', null, 'the table refuses ' || f);
  end loop;
end $$;

-- ------------------------------------------------------------------ 02 the default units, the lowest price's right and currency
create or replace function tests.test_t9b_02_units_price()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b02@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); v jsonb; n uuid;
begin
  return next is(tests.t9b_errs(tests.t9b(r, 'user', 'a', jsonb_build_object('sale_unit_id', k))), 'sale_unit_id:not_in_item', 'a unit the item has not');
  return next is(tests.t9b_errs(tests.t9b(r, 'user', 'a', jsonb_build_object('purchase_unit_id', gen_random_uuid()))), 'purchase_unit_id:not_in_item', '... or that is not there');
  perform tests.t9b(r, 'user', 'bi', jsonb_build_object('sale_unit_id', p, 'purchase_unit_id', k));
  return next is(tests.t9b_opt(bi) - array['sellable', 'purchasable'], jsonb_build_object('buy', k), 'the base unit is kept as no default');
  -- a new item names a unit it is given in the same save
  v := tests.t9b(r, 'user', null, tests.inv_item('NEW1', p, jsonb_build_object('sale_unit_id', k, 'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', k, 'factor', 6)))));
  n := (v ->> 'id')::uuid;
  set constraints all immediate;
  return next is(tests.t9b_opt(n) ->> 'sale', k::text, 'a new item with its default unit; the keys hold');
  set constraints all deferred;
  return next is(tests.t9b_errs(tests.t9b(r, 'user', null, tests.inv_item('NEW2', p, jsonb_build_object('sale_unit_id', k)))), 'sale_unit_id:not_in_item', 'a new item without that unit');
  -- the unit leaves the item: back to the base unit; named in that very save: refused
  return next is(tests.t9b_errs(tests.t9b(r, 'user', null, jsonb_build_object('id', n, 'sale_unit_id', k, 'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1))))), 'sale_unit_id:not_in_item',
                 'removing the unit and naming it: refused');
  v := tests.t9b(r, 'user', null, jsonb_build_object('id', n, 'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1))));
  set constraints all immediate;
  return next is(coalesce(tests.t9b_opt(n) ->> 'sale', '-'), '-', 'removing the unit: the default falls back to the base unit');
  set constraints all deferred;
  -- whoever deletes the unit behind the RPC's back is stopped
  return next throws_ok(format($q$do $d$ begin delete from public.item_units where item_id = %L and unit_id = %L; set constraints all immediate; end $d$ $q$, bi, k), '23503', null, 'a default unit cannot vanish from under the item');
  set constraints all deferred;
  -- the lowest price is a price
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.items.manage', true), (c, 'branch_manager', 'inventory.prices.manage', false)
    on conflict (company_id, role_code, permission) do update set granted = excluded.granted;
  return next is(tests.t9b(r, 'bm_u', 'bi', '{"min_sale_price":30}') #>> '{detail,permission}', 'inventory.prices.manage', 'who may not set prices may not set the lowest one');
  return next is(tests.t9b(r, 'bm_u', 'bi', '{"brand":"كنار","min_sale_price":null}') ->> 'created', 'false', '... he saves the rest, the lowest price as it is');
  perform tests.t9b(r, 'user', 'bi', '{"min_sale_price":30}');
  return next is(tests.t9b(r, 'bm_u', 'bi', '{"min_sale_price":30,"brand":"كنار ٢"}') ->> 'created', 'false', '... also when he sends it unchanged');
  return next is(tests.t9b(r, 'bm_u', 'bi', '{"min_sale_price":null}') #>> '{detail,permission}', 'inventory.prices.manage', '... but not clear it');
  return next is(tests.t9b(r, 'user', 'bi', '{"price_currency":"USD"}') -> 'detail', '{"field":"price_currency","reason":"has_min_price"}'::jsonb, 'another price currency: 30 pounds never become 30 dollars');
  return next is(tests.t9b(r, 'user', 'bi', '{"price_currency":"USD","min_sale_price":0.02}') ->> 'created', 'false', '... a new one is given with it');
  return next is(tests.t9b(r, 'user', 'bi', '{"price_currency":"SDG","min_sale_price":null}') ->> 'created', 'false', '... or none');
  -- a request sent again answers with what the first one did, to who may still set prices
  perform tests.as_postgres();
  update public.company_role_overrides set granted = true where company_id = c and role_code = 'branch_manager' and permission = 'inventory.prices.manage';
  v := tests.inv_item('RQ1', p, jsonb_build_object('request_id', gen_random_uuid(), 'min_sale_price', 44));
  return next is(tests.t9b(r, 'bm_u', null, v) ->> 'created', 'true', 'a branch manager who may set prices makes an item with a lowest one');
  return next is(tests.t9b(r, 'bm_u', null, v) ->> 'id', (select id::text from public.items where company_id = c and code = 'RQ1'), '... his request sent again: the same answer');
  perform tests.as_postgres();
  update public.company_role_overrides set granted = false where company_id = c and role_code = 'branch_manager' and permission = 'inventory.prices.manage';
  return next is(tests.t9b(r, 'bm_u', null, v) #>> '{detail,permission}', 'inventory.prices.manage', '... and refused once that right was taken from him');
end $$;

-- ------------------------------------------------------------------ 02b another base unit: what is kept per base unit is asked again
create or replace function tests.test_t9b_02b_base_unit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b02b@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); n uuid; v jsonb; f text; g jsonb;
  four jsonb := '{"min_sale_price":10,"reorder_qty":24,"weight_kg":0.5,"volume_m3":0.001}';
begin
  n := (tests.t9b(r, 'user', null, tests.inv_item('BASE1', p, four || jsonb_build_object('units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', k, 'factor', 12))))) ->> 'id')::uuid;
  -- the carton becomes the base unit: 10 a piece is not 10 a carton
  g := jsonb_build_object('id', n, 'base_unit_id', k, 'units', jsonb_build_array(jsonb_build_object('unit_id', k, 'factor', 1)));
  v := tests.t9b(r, 'user', null, g);
  return next is(jsonb_build_array(v -> 'code', v -> 'detail'), '["IN_USE", {"field":"base_unit_id","reason":"has_unit_amounts","fields":["min_sale_price","reorder_qty","weight_kg","volume_m3"]}]'::jsonb,
                 'another base unit: refused, the four amounts named');
  return next is(tests.t9b(r, 'user', null, g || four) #> '{detail,fields}', '["min_sale_price","reorder_qty","weight_kg","volume_m3"]'::jsonb, '... also when the form sends them as they were');
  foreach f in array array['min_sale_price', 'reorder_qty', 'weight_kg', 'volume_m3'] loop
    return next is(tests.t9b(r, 'user', null, g || (select jsonb_object_agg(e, null) from jsonb_object_keys(four) e where e <> f)) #> '{detail,fields}', jsonb_build_array(f), f || ' alone stops it');
  end loop;
  return next is((select base_unit_id from public.items where id = n), p, 'the item is as it was');
  return next is(tests.t9b(r, 'user', null, g || '{"min_sale_price":120,"reorder_qty":2,"weight_kg":6,"volume_m3":null}') ->> 'created', 'false', 'each given again, or cleared: saved');
  return next is(tests.t9b_opt(n) - array['sellable', 'purchasable'], '{"min":120,"reorder":2,"kg":6}'::jsonb, '... for the carton');
  return next is(tests.t9b(r, 'user', null, jsonb_build_object('id', n, 'base_unit_id', k, 'name_ar', 'اسم آخر')) ->> 'created', 'false', 'the same base unit sent again asks for nothing');
  -- an item with stock never changes it: that is what is said, not to write its amounts again
  perform tests.t9b(r, 'user', 'bi', four);
  return next is(tests.t9b(r, 'user', 'bi', jsonb_build_object('base_unit_id', k, 'units', jsonb_build_array(jsonb_build_object('unit_id', k, 'factor', 1), jsonb_build_object('unit_id', p, 'factor', 0.5)))) -> 'detail',
                 '{"field":"base_unit_id","reason":"has_moves"}'::jsonb, 'an item with stock: its moves are the reason');
end $$;

-- ------------------------------------------------------------------ 03 the image: the paths and the bucket
create or replace function tests.t9b_put(p_user uuid, p_name text)
returns text language plpgsql as $$
begin
  perform tests.as_user(p_user);
  insert into storage.objects (bucket_id, name) values ('item-images', p_name);
  perform tests.as_postgres();
  return 'ok';
exception when others then
  perform tests.as_postgres();
  return sqlstate;
end $$;
create or replace function tests.t9b_sees(p_user uuid, p_name text)
returns boolean language plpgsql as $$
declare v boolean;
begin
  perform tests.as_user(p_user);
  select exists (select 1 from storage.objects where bucket_id = 'item-images' and name = p_name) into v;
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.test_t9b_03_image()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b03@x.test'); r2 jsonb := tests.po_new('t9b03b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); base text; f1 text; f2 text; k text; rl text; u uuid; may boolean; v jsonb;
begin
  base := c || '/items/' || a || '/';
  f1 := base || gen_random_uuid() || '.webp'; f2 := base || gen_random_uuid() || '.jpg';
  return next is((select (public::text) || ' ' || file_size_limit || ' ' || array_to_string(allowed_mime_types, ',') from storage.buckets where id = 'item-images'), 'false 307200 image/webp,image/jpeg,image/png',
                 'the bucket: private, 300 KB, three kinds of picture and no SVG');
  -- every role of the company: inserts as its right over items, reads
  for rl in select unnest(array['owner', 'branch_manager', 'cashier', 'storekeeper', 'accountant', 'external_accountant', 'hr']) loop
    if rl = 'owner' then u := tests.tr_k(r, 'user'); else u := tests.create_user(rl || '.t9b03@x.test'); perform tests.add_member(c, u, rl, null); end if;
    may := private.role_grants(c, rl, 'inventory.items.manage');
    k := base || gen_random_uuid() || '.png';
    return next is(tests.t9b_put(u, k), case when may then 'ok' else '42501' end, rl || case when may then ' manages items: uploads' else ' does not manage items: no upload' end);
    if not may then perform tests.t9b_put(tests.tr_k(r, 'user'), k); end if;
    return next ok(tests.t9b_sees(u, k), rl || ' reads it, as the item');
    return next is(tests.logo_try(u, format('update storage.objects set name = %L where bucket_id = ''item-images'' and name = %L', k || 'x', k)), 'rows:0', rl || ' changes no object');
    return next is(tests.logo_try(u, format('delete from storage.objects where bucket_id = ''item-images'' and name = %L', k)), '42501', '... and removes none');
  end loop;
  perform tests.t9b_put(tests.tr_k(r, 'user'), f1); perform tests.t9b_put(tests.tr_k(r, 'user'), f2);
  -- outside
  return next ok(not tests.t9b_sees(tests.tr_k(r2, 'user'), f1), 'another company''s owner reads none');
  return next is(tests.t9b_put(tests.tr_k(r2, 'user'), base || gen_random_uuid() || '.webp'), '42501', '... and puts none here');
  return next is(tests.t9b_put(tests.tr_k(r2, 'user'), (r2 ->> 'company') || '/items/' || a || '/' || gen_random_uuid() || '.webp'), '42501', '... nor under his own company for an item that is not his');
  perform tests.as_anon();
  return next is((select count(*)::int from storage.objects where bucket_id = 'item-images'), 0, 'without a session: none');
  perform tests.as_postgres();
  update public.company_members set status = 'suspended' where company_id = c and user_id = tests.tr_k(r, 'cash_u');
  return next ok(not tests.t9b_sees(tests.tr_k(r, 'cash_u'), f1), 'a member who was stopped reads none');
  -- names
  foreach k in array array[base || 'x.webp', base || gen_random_uuid() || '.svg', base || gen_random_uuid() || '.webp/x', c || '/logo/' || gen_random_uuid() || '.webp', c || '/items/' || gen_random_uuid() || '/' || gen_random_uuid() || '.webp',
                           'x/items/' || a || '/' || gen_random_uuid() || '.webp', upper(base) || gen_random_uuid() || '.webp'] loop
    return next is(tests.t9b_put(tests.tr_k(r, 'user'), k), '42501', 'no object named ' || regexp_replace(k, '[0-9a-fA-F-]{36}', '#', 'g'));
  end loop;
  -- the item's two paths
  v := tests.t9b(r, 'user', 'a', jsonb_build_object('image_path', f1, 'thumb_path', f2));
  return next is(tests.t9b_opt(a) - array['sellable', 'purchasable'], jsonb_build_object('img', f1, 'thumb', f2), 'the item takes the two');
  perform tests.t9b(r, 'user', 'a', '{"brand":"ب"}');
  return next is(tests.t9b_opt(a) ->> 'thumb', f2, '... and keeps them in a save that does not name them');
  foreach v in array array[jsonb_build_object('image_path', f1), jsonb_build_object('thumb_path', f2), jsonb_build_object('image_path', f1, 'thumb_path', null), jsonb_build_object('image_path', f1, 'thumb_path', f1),
                           jsonb_build_object('image_path', f1, 'thumb_path', 'https://x.test/a.webp'), jsonb_build_object('image_path', f1, 'thumb_path', replace(f2, a::text, r ->> 'bi')),
                           jsonb_build_object('image_path', 5, 'thumb_path', f2), jsonb_build_object('image_path', f1, 'thumb_path', replace(f2, '.jpg', '.svg'))] loop
    return next is(tests.t9b_errs(tests.t9b(r, 'user', 'a', v)), 'image_path:invalid', 'refused: ' || regexp_replace(v::text, '[0-9a-f-]{36}', '#', 'g'));
  end loop;
  return next is(tests.t9b_errs(tests.t9b(r, 'user', null, tests.inv_item('IMG', tests.tr_k(r, 'piece'), jsonb_build_object('image_path', f1, 'thumb_path', f2)))), 'image_path:invalid', 'an item that is not saved yet has no image');
  perform tests.t9b(r, 'user', 'a', '{"image_path":null,"thumb_path":null}');
  return next is(tests.t9b_opt(a) - array['sellable', 'purchasable', 'brand'], '{}'::jsonb, 'both null: no image');
  return next is((select count(*)::int from storage.objects where name in (f1, f2)), 2, '... the objects stay');
end $$;

-- ------------------------------------------------------------------ 04 the import
create or replace function tests.test_t9b_04_import()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b04@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; one jsonb; f text; bad text; code text; s1 text := (select x.code from public.suppliers x where x.id = tests.tr_k(r, 's1'));
begin
  one := jsonb_build_object('code', 'IM1', 'name_ar', 'مستورد', 'base_unit', 'حبة', 'units', 'كرتونة:12;ربطة جديدة:6');
  v := tests.t9a(r, 'user', 'import_items_apply', jsonb_build_array(
         one || jsonb_build_object('sale_unit', 'ربطة جديدة', 'purchase_unit', 'كرتونة', 'is_sellable', 'لا', 'is_purchasable', 'نعم', 'min_sale_price', '٥٫٥', 'reorder_qty', 24, 'preferred_supplier', lower(s1),
                'description', E'أ\nب', 'brand', 'كنار', 'hs_code', '8471.30', 'weight_kg', '0.5', 'volume_m3', 0.001),
         jsonb_build_object('code', 'IM2', 'name_ar', 'بلا حقول', 'base_unit', 'حبة'),
         jsonb_build_object('code', 'IM3', 'name_ar', 'باسم المورد', 'base_unit', 'حبة', 'sale_unit', 'حبة', 'preferred_supplier', 'مورد دبي', 'min_sale_price', '0', 'weight_kg', ' ')));
  set constraints all immediate;
  return next is(v ->> 'items', '3', 'imported');
  return next is(tests.t9b_opt((select id from public.items i where i.company_id = c and i.code = 'IM1')), jsonb_build_object('sale', (select id from public.units u where u.company_id = c and u.name_ar = 'ربطة جديدة'),
                 'buy', r -> 'carton', 'sellable', false, 'purchasable', true, 'min', 5.5, 'reorder', 24, 'sup', r -> 's1', 'desc', E'أ\nب', 'brand', 'كنار', 'hs', '847130', 'kg', 0.5, 'm3', 0.001),
                 'every column, a unit the file itself makes among them');
  return next is(tests.t9b_opt((select id from public.items i where i.company_id = c and i.code = 'IM2')), '{"sellable": true, "purchasable": true}'::jsonb, 'a row without them: an item as before');
  return next is(tests.t9b_opt((select id from public.items i where i.company_id = c and i.code = 'IM3')), jsonb_build_object('sellable', true, 'purchasable', true, 'sup', r -> 's2'),
                 'the supplier by name; the base unit, zero and blank are none');
  set constraints all deferred;
  one := one || '{"code":"IM9"}';
  for f, bad, code in select * from (values ('sale_unit', 'طن', 'not_in_item'), ('purchase_unit', 'x', 'not_in_item'), ('is_sellable', 'ربما', 'invalid'), ('is_purchasable', '7', 'invalid'), ('min_sale_price', '1,5', 'number_format'),
      ('min_sale_price', '-3', 'invalid'), ('min_sale_price', '1.23456', 'invalid'), ('reorder_qty', 'كثير', 'invalid'), ('weight_kg', '1.0000001', 'invalid'), ('volume_m3', '1,000', 'number_format'),
      ('preferred_supplier', 'لا أحد', 'not_found'), ('brand', repeat('b', 101), 'invalid'), ('hs_code', '12', 'invalid'), ('description', repeat('d', 2001), 'invalid')) t(x, y, z) loop
    v := tests.t9a(r, 'user', 'import_items_validate', jsonb_build_array(one || jsonb_build_object(f, bad)));
    return next is(v -> 'errors', jsonb_build_array(jsonb_build_object('row', 1, 'field', f, 'code', code)), f || ' ' || left(bad, 12) || ': ' || code);
  end loop;
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'is_active', false));
  perform tests.t9a(r, 'user', 'supplier_upsert', '{"name":"مورد دبي"}');
  return next is(tests.t9a(r, 'user', 'import_items_validate', jsonb_build_array(one || jsonb_build_object('preferred_supplier', s1))) #>> '{errors,0,code}', 'inactive', 'a stopped supplier');
  return next is(tests.t9a(r, 'user', 'import_items_validate', jsonb_build_array(one || jsonb_build_object('preferred_supplier', 'مورد دبي'))) #>> '{errors,0,code}', 'ambiguous', 'a name two suppliers have');
  -- rights
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  select c, 'cashier', p, p = 'inventory.items.manage' from unnest(array['inventory.items.manage', 'inventory.prices.manage', 'purchases.suppliers.manage', 'purchases.invoice.post', 'purchases.order.create', 'purchases.payment.post', 'purchases.return.post']) p
    on conflict (company_id, role_code, permission) do update set granted = excluded.granted;
  return next is(tests.t9a(r, 'cash_u', 'import_items_validate', jsonb_build_array(one || '{"min_sale_price":"5"}'::jsonb)) #>> '{detail,permission}', 'inventory.prices.manage', 'a lowest price in the file asks for the prices'' right');
  return next is(tests.t9a(r, 'cash_u', 'import_items_apply', jsonb_build_array(one || '{"min_sale_price":"5"}'::jsonb)) #>> '{detail,permission}', 'inventory.prices.manage', '... at the apply too');
  return next is(tests.t9a(r, 'cash_u', 'import_items_validate', jsonb_build_array(one || jsonb_build_object('preferred_supplier', s1))) #>> '{errors,0,code}', 'not_found', 'who may not read the suppliers learns nothing of them from a file');
  return next is(tests.t9a(r, 'cash_u', 'import_items_validate', jsonb_build_array(one || '{"brand":"كنار"}'::jsonb)) ->> 'valid', 'true', '... the rest is his');
end $$;

-- ------------------------------------------------------------------ 05 the search
create or replace function tests.test_t9b_05_lookup()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9b05@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; i jsonb; n int;
begin
  perform tests.t9b(r, 'user', 'bi', jsonb_build_object('sale_unit_id', r -> 'carton', 'min_sale_price', 35, 'brand', 'كنار', 'description', 'وصف', 'is_purchasable', false));
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  i := public.item_lookup(c, 'B1', tests.tr_k(r, 'main')) -> 'items' -> 0;
  return next is(jsonb_build_array(i -> 'is_sellable', i -> 'is_purchasable', i -> 'sale_unit_id', i -> 'purchase_unit_id', i -> 'brand', i -> 'description', i -> 'thumb_path'),
                 jsonb_build_array(true, false, r -> 'carton', null, 'كنار', 'وصف', null), 'the new keys, for a cashier too');
  return next is((select jsonb_agg(u -> 'min_price' order by (u ->> 'factor')::numeric) from jsonb_array_elements(i -> 'units') u),
                 '[{"native": 35, "currency": "SDG", "amount": 35}, {"native": 420, "currency": "SDG", "amount": 420}]'::jsonb, 'the lowest price of the piece and of the carton of 12');
  return next ok(i::text !~ 'cost', 'and no cost');
  perform tests.t9b(r, 'user', 'bi', '{"price_currency":"USD","min_sale_price":0.5}');
  update public.companies set settings = settings || '{"price_rounding_step": 50}'::jsonb where id = c;
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  i := public.item_lookup(c, 'B1', tests.tr_k(r, 'main')) -> 'items' -> 0;
  return next is((select u -> 'min_price' from jsonb_array_elements(i -> 'units') u where (u ->> 'factor')::numeric = 1), '{"native": 0.5, "currency": "USD", "amount": 1350}'::jsonb,
                 'a dollar item: 0.5 x 2,650 = 1,325 rounded to the step of 50, as its price is');
  -- 25 raw materials with the same words never hide the one that is for sale
  perform tests.as_user(tests.tr_k(r, 'user'));
  for n in 1..25 loop perform public.item_upsert(c, tests.inv_item('RAW' || n, tests.tr_k(r, 'piece'), jsonb_build_object('name_ar', 'سكر خام', 'is_sellable', false))); end loop;
  perform public.item_upsert(c, tests.inv_item('SUGAR', tests.tr_k(r, 'piece'), '{"name_ar":"سكر خام معبأ للبيع","is_purchasable":false}'));
  v := public.item_lookup(c, 'سكر خام', tests.tr_k(r, 'main')) -> 'items';
  return next is(jsonb_array_length(v), 21, 'the first 20 of all, and the one for sale that comes after them');
  return next is((select string_agg(e ->> 'code', ',') from jsonb_array_elements(v) e where (e ->> 'is_sellable')::boolean), 'SUGAR', '... which the sale screen finds');
  -- and 25 that are only sold never hide the one that is bought
  for n in 1..25 loop perform public.item_upsert(c, tests.inv_item('MIX' || n, tests.tr_k(r, 'piece'), '{"name_ar":"ملح مخلوط","is_purchasable":false}')); end loop;
  perform public.item_upsert(c, tests.inv_item('SALT', tests.tr_k(r, 'piece'), '{"name_ar":"ملح مخلوط خام للتعبئة","is_sellable":false}'));
  v := public.item_lookup(c, 'ملح مخلوط', tests.tr_k(r, 'main')) -> 'items';
  return next is(jsonb_array_length(v) || ' ' || (select string_agg(e ->> 'code', ',') from jsonb_array_elements(v) e where (e ->> 'is_purchasable')::boolean), '21 SALT', 'the one that is bought is found by the purchase screen');
  perform tests.as_postgres();
end $$;
