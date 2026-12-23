-- T009 PR A (migrations 20270123000001-7): the categories, and each new field of customers, suppliers, employees, branches, warehouses, vouchers and the
-- company's print settings: what is taken, what is refused, who may, what is audited. The papers and the reports: ../t9a_papers.
-- Fixtures: tests.po_new (purchases_orders), tests.sinv_* (sales), tests.inv_err / inv_verrs (inventory catalog).

-- one RPC(company, jsonb) as a user of the fixture: its answer, or {code, detail}
create or replace function tests.t9a(r jsonb, p_user text, p_rpc text, p jsonb)
returns jsonb language plpgsql as $$
declare v jsonb; d text; m text;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  begin
    execute format('select public.%I($1, $2)', p_rpc) into v using tests.tr_k(r, 'company'), p;
  exception when others then
    get stacked diagnostics d = pg_exception_detail, m = message_text;
    v := jsonb_build_object('code', m, 'detail', coalesce(nullif(d, '')::jsonb, 'null'::jsonb));
  end;
  perform tests.as_postgres();
  return v;
end $$;
-- 'field:code' of the first error of a refusal
create or replace function tests.t9a_err(v jsonb)
returns text language sql immutable as $$ select (v #>> '{detail,errors,0,field}') || ':' || (v #>> '{detail,errors,0,code}') $$;
create or replace function tests.t9a_cat(r jsonb, p_kind text, p_name text)
returns uuid language sql stable as $$ select id from public.party_categories where company_id = tests.tr_k(r, 'company') and kind = p_kind and name_ar = p_name $$;

-- ------------------------------------------------------------------ 01 the categories
create or replace function tests.test_t9a_01_categories()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9a01@x.test'); r2 jsonb := tests.sinv_new('t9a01b@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; v_id uuid; v_req uuid := gen_random_uuid(); n int; k text;
begin
  return next is((select string_agg(kind || ':' || name_ar, ',' order by kind, name_ar collate "C") from public.party_categories where company_id = c),
                 'customer:تجزئة,customer:جملة,customer:حكومي,supplier:بضائع,supplier:خدمات,supplier:نقل وشحن', 'a new company starts with three categories of each kind');
  -- the company's own edits outlive a second seeding
  v_id := tests.t9a_cat(r, 'customer', 'جملة');
  v := tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('id', v_id, 'name_ar', ' كبار العملاء ', 'name_en', null, 'is_active', false));
  return next is(v, jsonb_build_object('id', v_id, 'kind', 'customer', 'name_ar', 'كبار العملاء', 'name_en', null, 'is_active', false, 'created', false), 'renamed and stopped');
  perform private.seed_party_categories(c);
  return next is((select count(*)::int from public.party_categories where company_id = c), 6, 'seeding again adds nothing');
  return next is((select name_ar || is_active from public.party_categories where id = v_id), 'كبار العملاءfalse', '... and changes nothing');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'party_categories' and record_id = v_id and action = 'update' and user_id = tests.tr_k(r, 'user')),
                 1, 'the change is audited with who made it');
  -- create, and the same press twice
  v := tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('kind', 'supplier', 'name_ar', 'مواد خام', 'name_en', 'Raw materials', 'request_id', v_req));
  return next is(v ->> 'created', 'true', 'a new supplier category');
  return next is(tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('kind', 'supplier', 'name_ar', 'مواد خام', 'name_en', 'Raw materials', 'request_id', v_req)) ->> 'id', v ->> 'id',
                 'a repeated press answers with the same one');
  return next is(tests.t9a(r, 'user', 'party_category_upsert', '{"kind":"supplier","name_ar":"مواد خام "}') #>> '{detail,field}', 'name_ar', 'the same name twice: DUPLICATE name_ar');
  return next is(tests.t9a(r, 'user', 'party_category_upsert', '{"kind":"customer","name_ar":"مواد خام"}') ->> 'created', 'true', '... but free in the other kind');
  -- shapes
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'party_category_upsert', '{"name_ar":"س"}')), 'kind:required', 'no kind');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'party_category_upsert', '{"kind":"employee","name_ar":"س"}')), 'kind:invalid', 'another kind');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('id', v_id, 'kind', 'supplier'))), 'kind:immutable', 'the kind never changes');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'party_category_upsert', '{"kind":"customer","name_ar":"  "}')), 'name_ar:required', 'a blank name');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('kind', 'customer', 'name_ar', repeat('س', 81)))), 'name_ar:invalid', 'a name of 81 characters');
  return next is(tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('kind', 'customer', 'name_ar', repeat('س', 80))) ->> 'created', 'true', '... 80 are taken');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'party_category_upsert', '{"kind":"customer","name_ar":"س","color":"red"}')), 'color:unknown', 'an unknown key');
  return next is(tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'س')) ->> 'code', 'NOT_FOUND', 'an id that is not there');
  return next is(tests.t9a(r2, 'user', 'party_category_upsert', jsonb_build_object('id', v_id, 'name_ar', 'س')) ->> 'code', 'NOT_FOUND', '... or is another company''s');
  -- who
  return next is(tests.t9a(r, 'bm_u', 'party_category_upsert', '{"kind":"customer","name_ar":"فرع"}') ->> 'created', 'true', 'who manages customers manages their categories');
  return next is(tests.t9a(r, 'bm_u', 'party_category_upsert', '{"kind":"supplier","name_ar":"فرع"}') #>> '{detail,permission}', 'purchases.suppliers.manage', '... not the suppliers''');
  foreach k in array array['cash_u', 'km_u'] loop
    return next is(tests.t9a(r, k, 'party_category_upsert', '{"kind":"customer","name_ar":"لا"}') ->> 'code', 'INSUFFICIENT_PERMISSION', k || ' writes none');
    return next is(tests.t9a(r, k, 'party_category_upsert', jsonb_build_object('id', v_id, 'name_ar', 'لا')) ->> 'code', 'INSUFFICIENT_PERMISSION', k || ' changes none');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select string_agg(distinct kind, ',') from public.party_categories), 'customer', 'a cashier reads the customers'' categories, as the customers, and no supplier''s');
  perform tests.as_user(tests.tr_k(r2, 'user'));
  return next is((select count(*)::int from public.party_categories where company_id = c), 0, 'another company reads none');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format('insert into public.party_categories (company_id, kind, name_ar) values (%L, ''customer'', ''س'')', c), '42501', null, 'no write but through the RPC');
  perform tests.as_postgres();
  update public.companies set status = 'suspended' where id = c;
  return next ok(tests.t9a(r, 'user', 'party_category_upsert', '{"kind":"customer","name_ar":"موقوف"}') ->> 'code' is not null, 'a company that may not write: refused');
end $$;

-- ------------------------------------------------------------------ 02 the customer's fields
create or replace function tests.test_t9a_02_customer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9a02@x.test'); c uuid := tests.tr_k(r, 'company'); cu uuid; v jsonb; x jsonb; g uuid := tests.t9a_cat(r, 'customer', 'جملة'); s uuid := tests.t9a_cat(r, 'supplier', 'بضائع');
  c2 public.customers%rowtype; f text; bad jsonb;
begin
  v := tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('name', 'شركة النيل', 'phone', '+249912345678', 'city', ' أم درمان ', 'category_id', g, 'phone2', '٠٩١٢٣٤٥٦٧٩',
         'whatsapp', '+٢٤٩٩١٢٣٤٥٦٧٠', 'name_en', 'Nile Company', 'passport_no', 'P٠١٢٣٤٥'));
  cu := (v ->> 'id')::uuid;
  select * into c2 from public.customers where id = cu;
  return next is(array[c2.city, c2.category_id::text, c2.phone2, c2.whatsapp, c2.name_en, c2.passport_no], array['أم درمان', g::text, '0912345679', '+249912345670', 'Nile Company', 'P012345'],
                 'the six fields as stored: trimmed, digits ASCII');
  perform tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'notes', 'ملاحظة'));
  return next is((select to_jsonb(x1) - array['notes', 'updated_at'] from public.customers x1 where id = cu), to_jsonb(c2) - array['notes', 'updated_at'], 'a save that names none of them changes none');
  -- bounds and shapes
  for f, bad in select * from (values ('city', to_jsonb(repeat('س', 101))), ('city', '5'), ('name_en', to_jsonb(repeat('n', 201))), ('name_en', to_jsonb(E'a\nb'::text)), ('phone2', '"abc"'), ('phone2', '"12"'),
      ('whatsapp', '"0912-hello"'), ('passport_no', to_jsonb(repeat('1', 41))), ('passport_no', to_jsonb(U&'1\202E2'::text)), ('category_id', '"x"'), ('category_id', '7')) t(a, b) loop
    return next is(tests.t9a_err(tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, f, bad))), f || ':invalid', f || ' ' || left(bad::text, 20) || ': refused');
  end loop;
  v := tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'city', repeat('س', 100), 'name_en', repeat('n', 200), 'passport_no', repeat('1', 40)));
  return next is(v ->> 'created', 'false', 'each at its longest');
  -- the category
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'category_id', s))), 'category_id:not_found', 'a supplier''s category on a customer');
  perform tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('id', g, 'is_active', false));
  return next is(tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'category_id', g, 'city', 'بحري')) ->> 'created', 'false', 'a stopped category stays on who has it');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('name', 'آخر', 'category_id', g))), 'category_id:inactive', '... and is given to nobody new');
  return next throws_ok(format('delete from public.party_categories where id = %L', g), '23503', null, 'a category in use cannot be deleted, whoever tries');
  -- the cash customer
  return next is(tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', r -> 'cash_cust', 'passport_no', 'P1')) #>> '{detail,field}', 'passport_no', 'the cash customer has no passport');
  return next throws_ok(format('update public.customers set passport_no = ''1'' where id = %L', r ->> 'cash_cust'), '23514', null, '... whoever writes it');
  -- the passport's privacy, the national ID's
  perform tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'passport_no', 'PASS-771', 'national_id', 'NID-55'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.customer_national_id(c, cu), jsonb_build_object('customer_id', cu, 'national_id', 'NID-55', 'passport_no', 'PASS-771'), 'customer_national_id gives both');
  return next throws_ok('select passport_no from public.customers', '42501', null, 'the owner cannot read it through the table');
  return next lives_ok('select city, category_id, phone2, whatsapp, name_en from public.customers', '... the five others he can');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format('select public.customer_national_id(%L, %L)', c, cu)) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier: refused by the RPC');
  return next is(tests.inv_err(format('select count(*) from public.customers where passport_no = ''PASS-771'' and company_id = %L', c)) ->> 'code', 'permission denied for table customers',
                 '... and he cannot even filter on it');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'sales.customers.manage', false);
  perform tests.add_member(c, tests.create_user('acc.t9a02@x.test'), 'accountant', null);
  perform tests.as_user((select user_id from public.company_members m where m.company_id = c and m.role = 'accountant'));
  x := public.audit_log_list(c, jsonb_build_object('table_name', 'customers', 'record_id', cu));
  return next ok(x::text !~ 'PASS-771|passport_no|NID-55' and x::text ~ 'Nile Company|nnnn', 'the audit without the right: the row, no passport number and no key of it');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next ok(public.audit_log_list(c, jsonb_build_object('table_name', 'customers', 'record_id', cu))::text ~ 'PASS-771', '... the owner reads it there');
  perform tests.as_postgres();
  -- the till
  x := private.pos_customers_json(c, tests.tr_k(r, 'main'), null);
  return next is((select e ->> 'whatsapp' from jsonb_array_elements(x) e where e ->> 'id' = cu::text), '+249912345670', 'the till knows where to write to him');
  return next ok(x::text !~ 'PASS-771|passport|NID-55', '... and never his passport number');
  -- cleared
  perform tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'city', null, 'category_id', null, 'phone2', ' ', 'whatsapp', null, 'name_en', '', 'passport_no', null));
  select * into c2 from public.customers where id = cu;
  return next is(num_nonnulls(c2.city, c2.category_id, c2.phone2, c2.whatsapp, c2.name_en, c2.passport_no), 0, 'null and blank clear each');
  -- a member of one branch: these are contact data, his to edit like the phone, and none of a customer he cannot see
  return next is(tests.t9a(r, 'bm_u', 'customer_upsert', jsonb_build_object('id', cu, 'city', 'مدني')) ->> 'created', 'false', 'a branch manager edits the city of a customer he sees');
  perform tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'branch_ids', jsonb_build_array(r -> 'main')));
  return next is(tests.t9a(r, 'bm_u', 'customer_upsert', jsonb_build_object('id', cu, 'city', 'مدني')) ->> 'code', 'NOT_FOUND', '... not of one of another branch');
  return next is(tests.t9a(r, 'cash_u', 'customer_upsert', jsonb_build_object('id', cu, 'city', 'مدني')) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier: none');
end $$;

-- ------------------------------------------------------------------ 03 the customers' file
create or replace function tests.test_t9a_03_customer_import()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9a03@x.test'); c uuid := tests.tr_k(r, 'company'); g uuid := tests.t9a_cat(r, 'customer', 'حكومي'); v jsonb; w jsonb; k public.customers%rowtype;
begin
  v := tests.t9a(r, 'user', 'import_customers_validate', '[{"name":"قديم"}]');
  return next ok(not (v -> 'preview' -> 0) ?| array['city', 'category_id', 'phone2', 'whatsapp', 'name_en', 'passport_no'], 'a file without the columns answers as before');
  w := '[{"name":"وزارة","city":"الخرطوم","category":" حكومي ","phone2":"٠٩١٢٣٤٥٦٧٨","whatsapp":"+249912345670","name_en":"Ministry","passport_no":"٧٧"},{"name":"ثان","category":"GOVERNMENT","city":""}]';
  v := tests.t9a(r, 'user', 'import_customers_validate', w);
  return next is(v ->> 'valid', 'true', 'the new columns are read');
  return next is(v -> 'preview' -> 0 ->> 'phone2', '0912345678', '... digits ASCII in the preview');
  v := tests.t9a(r, 'user', 'import_customers_apply', jsonb_build_object('rows', w, 'request_id', gen_random_uuid()));
  return next is(v ->> 'customers', '2', 'imported');
  select * into k from public.customers where company_id = c and name = 'وزارة';
  return next is(array[k.city, k.category_id::text, k.phone2, k.whatsapp, k.name_en, k.passport_no], array['الخرطوم', g::text, '0912345678', '+249912345670', 'Ministry', '77'], '... each in its column');
  return next is((select category_id from public.customers where company_id = c and name = 'ثان'), g, 'a category by its English name');
  return next ok((select result::text !~ '77"|passport' from public.import_jobs where company_id = c and kind = 'customers'), 'the stored job names no passport number');
  perform tests.t9a(r, 'user', 'party_category_upsert', jsonb_build_object('id', g, 'is_active', false));
  v := tests.t9a(r, 'user', 'import_customers_validate', jsonb_build_array(jsonb_build_object('name', 'أ', 'category', 'حكومي'), jsonb_build_object('name', 'ب', 'category', 'بضائع'),
         jsonb_build_object('name', 'ج', 'city', repeat('س', 101)), jsonb_build_object('name', 'د', 'phone2', 'هاتف'), jsonb_build_object('name', 'هـ', 'whatsapp', '1'),
         jsonb_build_object('name', 'و', 'passport_no', repeat('1', 41)), jsonb_build_object('name', 'ز', 'name_en', repeat('n', 201)), jsonb_build_object('name', 'ح', 'color', 'x')));
  return next is((select string_agg(e ->> 'row' || ' ' || (e ->> 'field') || ':' || (e ->> 'code'), ', ' order by (e ->> 'row')::int) from jsonb_array_elements(v -> 'errors') e),
    '1 category:inactive, 2 category:not_found, 3 city:invalid, 4 phone2:invalid, 5 whatsapp:invalid, 6 passport_no:invalid, 7 name_en:invalid, 8 color:unknown', 'each wrong cell by its row and column');
end $$;

-- ------------------------------------------------------------------ 04 the supplier's fields and file
create or replace function tests.test_t9a_04_supplier()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9a04@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1'); g uuid := tests.t9a_cat(r, 'supplier', 'خدمات'); v jsonb; w jsonb; k public.suppliers%rowtype; f text; bad jsonb;
begin
  v := tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s, 'supplier_kind', 'imported', 'country', 'cn', 'category_id', g, 'credit_limit', 5000.50));
  select * into k from public.suppliers where id = s;
  return next is(array[k.supplier_kind, k.country, k.category_id::text, k.credit_limit::text], array['imported', 'CN', g::text, '5000.5000'], 'the four fields as stored');
  for f, bad in select * from (values ('supplier_kind', '"foreign"'::jsonb), ('country', '"CHN"'), ('country', '"السودان"'), ('country', '249'), ('category_id', '"x"'), ('credit_limit', '-1'), ('credit_limit', '1.005'),
      ('credit_limit', '"5"'), ('credit_limit', '10000000000000000')) t(a, b) loop
    return next is(tests.t9a_err(tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s, f, bad))), f || ':invalid', f || ' ' || bad::text || ': refused');
  end loop;
  return next is(tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's2', 'credit_limit', 1.0005)) ->> 'created', 'false', 'a dollar supplier: four decimals');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s, 'category_id', tests.t9a_cat(r, 'customer', 'جملة')))), 'category_id:not_found', 'a customers'' category');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s, 'colour', 1))), 'colour:unknown', 'an unknown key is refused as before');
  -- Sudan for a local supplier
  v := tests.t9a(r, 'user', 'supplier_upsert', '{"name":"محلي","supplier_kind":"local"}');
  return next is((select country from public.suppliers where id = (v ->> 'id')::uuid), 'SD', 'a local supplier of no named country is in Sudan');
  v := tests.t9a(r, 'user', 'supplier_upsert', '{"name":"محلي 2","supplier_kind":"local","country":null}');
  return next is((select country from public.suppliers where id = (v ->> 'id')::uuid), null, '... unless the call says none');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s, 'supplier_kind', 'local'));
  return next is((select country from public.suppliers where id = s), 'CN', 'a stored country is never replaced');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s, 'supplier_kind', null, 'country', null, 'category_id', null, 'credit_limit', null));
  select * into k from public.suppliers where id = s;
  return next is(num_nonnulls(k.supplier_kind, k.country, k.category_id, k.credit_limit), 0, 'null clears each');
  return next is(tests.t9a(r, 'bm_u', 'supplier_upsert', jsonb_build_object('id', s, 'credit_limit', 1)) ->> 'code', 'INSUFFICIENT_PERMISSION', 'who does not manage suppliers writes none');
  return next ok(exists (select 1 from audit.log where table_name = 'suppliers' and record_id = s and new_data ->> 'credit_limit' is not null), 'audited');
  -- the file
  w := '[{"name":"شنغهاي","currency":"USD","supplier_kind":"مستورد","country":"CN","category":"خدمات","credit_limit":"١٢٠٠٫٥"},{"name":"بورتسودان","supplier_kind":"محلي"},{"name":"بلا"}]';
  v := tests.t9a(r, 'user', 'import_suppliers_validate', w);
  return next is(v ->> 'valid', 'true', 'the file is read');
  return next ok(not (v -> 'preview' -> 2) ?| array['supplier_kind', 'country', 'category_id', 'credit_limit'], 'a row without them answers as before');
  perform tests.t9a(r, 'user', 'import_suppliers_apply', jsonb_build_object('rows', w, 'request_id', gen_random_uuid()));
  return next is((select string_agg(concat_ws(' ', name, supplier_kind, country, category_id = g, credit_limit), ', ' order by name collate "C") from public.suppliers where company_id = c and name in ('شنغهاي', 'بورتسودان', 'بلا')),
                 'بلا, بورتسودان local SD, شنغهاي imported CN t 1200.5000', '... and stored');
  v := tests.t9a(r, 'user', 'import_suppliers_validate', '[{"name":"أ","supplier_kind":"x"},{"name":"ب","country":"الصين"},{"name":"ج","category":"جملة"},{"name":"د","credit_limit":"1.005"}]');
  return next is((select string_agg(e ->> 'row' || ' ' || (e ->> 'field') || ':' || (e ->> 'code'), ', ' order by (e ->> 'row')::int) from jsonb_array_elements(v -> 'errors') e),
    '1 supplier_kind:invalid, 2 country:invalid, 3 category:not_found, 4 credit_limit:invalid', 'each wrong cell by its row and column');
end $$;

-- ------------------------------------------------------------------ 05 the employee's contact data
create or replace function tests.test_t9a_05_employee_contact()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9a05@x.test'); c uuid := tests.tr_k(r, 'company'); e uuid; e2 uuid; v jsonb; w jsonb; k public.employee_contact%rowtype; hr uuid; acc uuid; hrb uuid; accb uuid; f text; bad jsonb; n int;
begin
  hr := tests.create_user('hr.t9a05@x.test'); perform tests.add_member(c, hr, 'hr', null);
  acc := tests.create_user('ac.t9a05@x.test'); perform tests.add_member(c, acc, 'accountant', null);
  hrb := tests.create_user('hb.t9a05@x.test'); perform tests.add_member(c, hrb, 'hr', array['B']);
  r := r || jsonb_build_object('hr_u', hr, 'acc_u', acc, 'hrb_u', hrb);
  v := tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('full_name', 'موظف', 'branch_id', r -> 'main', 'hired_on', '2026-01-01', 'email', ' staff@x.test ', 'address', 'الثورة',
         'emergency_contact', '{"name":"أخوه","relation":"أخ","phone":"٠٩١٢٣٤٥٦٧٨"}'::jsonb));
  e := (v ->> 'id')::uuid;
  select * into k from public.employee_contact where employee_id = e;
  return next is(array[k.email, k.address, k.emergency_name, k.emergency_relation, k.emergency_phone], array['staff@x.test', 'الثورة', 'أخوه', 'أخ', '0912345678'], 'stored, digits ASCII');
  v := tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('full_name', 'بلا تواصل', 'branch_id', r -> 'main', 'hired_on', '2026-01-01'));
  e2 := (v ->> 'id')::uuid;
  return next is((select count(*)::int from public.employee_contact where employee_id = e2), 0, 'none given: no row');
  select count(*) into n from audit.log where table_name = 'employee_contact';
  perform tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('id', e, 'job_title', 'محاسب', 'email', 'staff@x.test'));
  return next is((select count(*)::int from audit.log where table_name = 'employee_contact'), n, 'nothing changed: nothing written');
  return next is((select address from public.employee_contact where employee_id = e), 'الثورة', '... and the others stay');
  for f, bad in select * from (values ('email', '"nobody"'::jsonb), ('address', to_jsonb(repeat('س', 501))), ('emergency_contact', '"أخوه"'), ('email', '5')) t(a, b) loop
    return next is(tests.t9a_err(tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('id', e, f, bad))), f || ':invalid', f || ' ' || left(bad::text, 12) || ': refused');
  end loop;
  return next is(tests.t9a_err(tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('id', e, 'emergency_contact', '{"phone":"x"}'::jsonb))), 'emergency_contact.phone:invalid', 'the emergency phone is judged');
  return next is(tests.t9a_err(tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('id', e, 'emergency_contact', '{"fax":"1"}'::jsonb))), 'emergency_contact.fax:unknown', 'an unknown part');
  -- who reads: the owner, HR, the accountants; not who only records attendance, though he reads the employee
  foreach f in array array['user', 'hr_u', 'acc_u'] loop
    perform tests.as_user(tests.tr_k(r, f));
    return next is((select count(*)::int from public.employee_contact), 1, f || ' reads it');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.employees where id = e) || '/' || (select count(*) from public.employee_contact), '1/0', 'a branch manager reads the employee and not his contact data');
  foreach f in array array['cash_u', 'km_u', 'hrb_u'] loop
    perform tests.as_user(tests.tr_k(r, f));
    return next is((select count(*)::int from public.employee_contact), 0, f || ' reads none');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format('update public.employee_contact set email = null where employee_id = %L', e), '42501', null, 'no write but through the RPC');
  return next ok(public.audit_log_list(c, '{"table_name":"employee_contact"}')::text ~ 'staff@x.test', 'the owner reads its audit');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'hr.payroll.view', false);
  perform tests.as_user(acc);
  return next is(jsonb_array_length(public.audit_log_list(c, '{"table_name":"employee_contact"}') -> 'items'), 0, 'the audit list hides its rows from who may not read it');
  perform tests.as_postgres();
  perform tests.t9a(r, 'hr_u', 'employee_upsert', jsonb_build_object('id', e, 'email', null, 'address', '', 'emergency_contact', null));
  select * into k from public.employee_contact where employee_id = e;
  return next is(num_nonnulls(k.email, k.address, k.emergency_name, k.emergency_relation, k.emergency_phone), 0, 'null and blank clear them');
  -- the file
  w := '[{"full_name":"من الملف","hired_on":"2026-02-01","branch":"B","email":"file@x.test","address":"بحري","emergency_name":"أمه","emergency_relation":"أم","emergency_phone":"0911111111"},{"full_name":"بلا","hired_on":"2026-02-01","branch":"B"}]';
  v := tests.t9a(r, 'hr_u', 'import_employees_validate', w);
  return next ok((v ->> 'valid')::boolean and not (v -> 'preview' -> 1) ?| array['email', 'address', 'emergency_name'], 'the file is read; a row without them answers as before');
  perform tests.t9a(r, 'hr_u', 'import_employees_apply', jsonb_build_object('rows', w, 'request_id', gen_random_uuid()));
  return next is((select concat_ws(' ', x.email, x.address, x.emergency_name, x.emergency_relation, x.emergency_phone) from public.employee_contact x join public.employees y on y.id = x.employee_id where y.full_name = 'من الملف' and y.company_id = c),
                 'file@x.test بحري أمه أم 0911111111', '... and stored');
  -- the audit list, for an accountant of branch B alone: the rows of the employee of B (the file's), not those of the employee of the main branch
  accb := tests.create_user('ab.t9a05@x.test'); perform tests.add_member(c, accb, 'accountant', array['B']);
  delete from public.company_role_overrides where company_id = c and role_code = 'accountant' and permission = 'hr.payroll.view';
  perform tests.as_user(accb);
  v := public.audit_log_list(c, '{"table_name":"employee_contact"}');
  perform tests.as_postgres();
  return next is((select jsonb_agg(distinct coalesce(x -> 'new_data', x -> 'old_data') -> 'employee_id') from jsonb_array_elements(v -> 'items') x),
                 (select jsonb_build_array(y.id) from public.employees y where y.full_name = 'من الملف' and y.company_id = c), 'an accountant of branch B reads the audit of the contact data of B''s employee, and of him only');
  return next ok(v::text ~ 'file@x.test' and v::text !~ 'staff@x.test', '... the main branch''s address is not in what he is given');
  v := tests.t9a(r, 'hr_u', 'import_employees_validate', '[{"full_name":"أ","hired_on":"2026-02-01","branch":"B","email":"x"},{"full_name":"ب","hired_on":"2026-02-01","branch":"B","emergency_phone":"y"}]');
  return next is((select string_agg(e1 ->> 'row' || ' ' || (e1 ->> 'field') || ':' || (e1 ->> 'code'), ', ' order by (e1 ->> 'row')::int) from jsonb_array_elements(v -> 'errors') e1),
    '1 email:invalid, 2 emergency_phone:invalid', 'each wrong cell by its row and column');
end $$;

-- ------------------------------------------------------------------ 06 the branch, the warehouse, the voucher
create or replace function tests.test_t9a_06_places_and_vouchers()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9a06@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; x uuid; exp uuid; inc uuid; base jsonb; n int; e1 jsonb; e2 jsonb;
begin
  perform tests.t9a(r, 'user', 'branch_upsert', jsonb_build_object('id', r -> 'b', 'city', ' كسلا '));
  return next is((select city from public.branches where id = tests.tr_k(r, 'b')), 'كسلا', 'the branch''s city');
  perform tests.t9a(r, 'user', 'branch_upsert', jsonb_build_object('id', r -> 'b', 'address', 'السوق'));
  return next is((select city from public.branches where id = tests.tr_k(r, 'b')), 'كسلا', '... stays when not named');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'branch_upsert', jsonb_build_object('id', r -> 'b', 'city', repeat('س', 101)))), 'city:invalid', '101 characters: refused');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'branch_upsert', jsonb_build_object('id', r -> 'b', 'city', 3))), 'city:invalid', 'a number: refused');
  perform tests.t9a(r, 'user', 'branch_upsert', jsonb_build_object('id', r -> 'b', 'city', null));
  return next is((select city from public.branches where id = tests.tr_k(r, 'b')), null, 'cleared');
  v := tests.t9a(r, 'user', 'branch_upsert', '{"code":"KS","name_ar":"كسلا","city":"كسلا"}');
  return next is((select city from public.branches where id = (v ->> 'id')::uuid), 'كسلا', 'with a new branch');
  perform tests.t9a(r, 'user', 'warehouse_upsert', jsonb_build_object('id', r -> 'w2', 'address', 'المنطقة الصناعية'));
  return next is((select address from public.warehouses where id = tests.tr_k(r, 'w2')), 'المنطقة الصناعية', 'the warehouse''s address');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'warehouse_upsert', jsonb_build_object('id', r -> 'w2', 'address', repeat('س', 301)))), 'address:invalid', '301 characters: refused');
  perform tests.t9a(r, 'user', 'warehouse_upsert', jsonb_build_object('id', r -> 'w2', 'name_en', 'Store 2'));
  return next is((select address from public.warehouses where id = tests.tr_k(r, 'w2')), 'المنطقة الصناعية', '... stays when not named');
  v := tests.t9a(r, 'user', 'warehouse_upsert', jsonb_build_object('branch_id', r -> 'main', 'code', 'W9', 'name_ar', 'مخزن 9', 'address', 'سوبا'));
  return next is((select address from public.warehouses where id = (v ->> 'id')::uuid), 'سوبا', 'with a new warehouse');
  return next is(tests.t9a(r, 'bm_u', 'warehouse_upsert', jsonb_build_object('id', r -> 'wb', 'address', 'س')) ->> 'code', 'INSUFFICIENT_PERMISSION', 'who has no settings right writes neither');

  -- the voucher's counterparty
  select id into exp from public.accounts where company_id = c and type = 'expense' and not is_group and system_key is null and is_active order by code limit 1;
  select id into inc from public.accounts where company_id = c and type = 'income' and not is_group and system_key is null and not is_control and is_active order by code limit 1;
  inc := coalesce(inc, exp);
  base := jsonb_build_object('type', 'expense', 'cash_account_id', r -> 'bank', 'amount', 100, 'category_account_id', exp);
  v := tests.t9a(r, 'user', 'voucher_save_draft', base || '{"counterparty_name":" ورشة الأمانة "}');
  x := (v ->> 'id')::uuid;
  return next is((select counterparty_name from public.vouchers where id = x), 'ورشة الأمانة', 'an expense names who was paid');
  perform tests.t9a(r, 'user', 'voucher_save_draft', base || jsonb_build_object('id', x));
  return next is((select counterparty_name from public.vouchers where id = x), null, 'a draft saved without it has none, as its reference and notes');
  perform tests.t9a(r, 'user', 'voucher_save_draft', base || jsonb_build_object('id', x, 'counterparty_name', repeat('س', 200)));
  return next is((select char_length(counterparty_name) from public.vouchers where id = x), 200, '200 characters');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'voucher_save_draft', base || jsonb_build_object('counterparty_name', repeat('س', 201)))), 'counterparty_name:invalid', '... 201 are refused');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'voucher_save_draft', base || '{"counterparty_name":7}')), 'counterparty_name:invalid', 'a number is refused');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'voucher_save_draft', jsonb_build_object('type', 'receipt', 'cash_account_id', r -> 'box', 'amount', 10, 'party_type', 'customer', 'party_id', r -> 'cc', 'counterparty_name', 'س'))),
                 'counterparty_name:not_allowed', 'not beside a customer');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'voucher_save_draft', jsonb_build_object('type', 'transfer', 'cash_account_id', r -> 'box', 'to_cash_account_id', r -> 'bank', 'amount', 10, 'counterparty_name', 'س'))),
                 'counterparty_name:not_allowed', 'nor on a transfer');
  return next is(tests.t9a(r, 'user', 'voucher_save_draft', jsonb_build_object('type', 'transfer', 'cash_account_id', r -> 'box', 'to_cash_account_id', r -> 'bank', 'amount', 10, 'counterparty_name', null)) ->> 'status', 'draft', '... a null there says nothing');
  return next is(tests.t9a(r, 'user', 'voucher_save_draft', jsonb_build_object('type', 'receipt', 'cash_account_id', r -> 'box', 'amount', 10, 'counter_account_id', inc, 'counterparty_name', 'مشتري خردة')) ->> 'status', 'draft', 'a receipt of other income names who paid');
  return next throws_ok(format('update public.vouchers set party_type = ''customer'', party_id = %L, counter_account_id = null where id = %L', r ->> 'cc', x), '23514', null, 'the table keeps the rule too');
  -- the entry of a voucher with a name is the entry of the one without
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_post(c, (public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', r -> 'bank', 'amount', 900, 'counter_account_id', inc)) ->> 'id')::uuid);
  perform public.voucher_post(c, x);
  v := public.voucher_save_draft(c, base);
  perform public.voucher_post(c, (v ->> 'id')::uuid);
  perform tests.as_postgres();
  select jsonb_agg(to_jsonb(l) - array['id', 'entry_id', 'created_at'] order by l.line_no) into e1 from public.journal_lines l join public.vouchers q on q.journal_entry_id = l.entry_id where q.id = x;
  select jsonb_agg(to_jsonb(l) - array['id', 'entry_id', 'created_at'] order by l.line_no) into e2 from public.journal_lines l join public.vouchers q on q.journal_entry_id = l.entry_id where q.id = (v ->> 'id')::uuid;
  return next ok(e1 is not null and e1 = e2, 'the name changes nothing in the entry');
  return next is(tests.inv_err(format('update public.vouchers set counterparty_name = ''آخر'' where id = %L', x)) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'posted: the name never changes');
end $$;

-- ------------------------------------------------------------------ 07 what the company prints
create or replace function tests.test_t9a_07_print_settings()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('t9a07@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; b jsonb := '{"bank_name":"بنك الخرطوم","account_name":"شركة النيل","account_no":"١٢٣٤٥٦٧"}'; was jsonb; f text; bad jsonb;
begin
  select settings into was from public.companies where id = c;
  v := tests.t9a(r, 'user', 'company_update_settings', jsonb_build_object('invoice_footer', E'الدفع خلال 30 يومًا\nالبضاعة لا ترد', 'print_bank_accounts', jsonb_build_array(b, b || '{"iban":"gb82 west 1234 5698 7654 32"}')));
  return next is(v -> 'settings' ->> 'invoice_footer', E'الدفع خلال 30 يومًا\nالبضاعة لا ترد', 'a footer of two lines');
  return next is(v -> 'settings' -> 'print_bank_accounts', '[{"bank_name":"بنك الخرطوم","account_name":"شركة النيل","account_no":"1234567"},{"bank_name":"بنك الخرطوم","account_name":"شركة النيل","account_no":"1234567","iban":"GB82WEST12345698765432"}]'::jsonb,
                 'two accounts, cleaned');
  return next is((v -> 'settings') - array['invoice_footer', 'print_bank_accounts'], was, 'no other setting changes');
  return next is(tests.t9a(r, 'user', 'company_update_settings', jsonb_build_object('invoice_footer', repeat('س', 1000))) -> 'settings' ->> 'invoice_footer', repeat('س', 1000), '1000 characters');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'company_update_settings', jsonb_build_object('invoice_footer', repeat('س', 1001)))), 'invoice_footer:invalid', '... 1001 are refused');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'company_update_settings', jsonb_build_object('invoice_footer', U&'x\202Ey'))), 'invoice_footer:invalid', 'a character that turns the line round is refused');
  for f, bad in select * from (values ('print_bank_accounts:invalid', jsonb_build_array(b, b, b)), ('print_bank_accounts:invalid', '"x"'::jsonb), ('print_bank_accounts:invalid', '["x"]'),
      ('print_bank_accounts.0.account_no:required', jsonb_build_array(b - 'account_no')), ('print_bank_accounts.0.account_name:required', jsonb_build_array(b || '{"account_name":" "}')),
      ('print_bank_accounts.1.bank_name:required', jsonb_build_array(b, b - 'bank_name')), ('print_bank_accounts.0.iban:checksum', jsonb_build_array(b || '{"iban":"GB82WEST12345698765431"}')),
      ('print_bank_accounts.0.account_no:invalid', jsonb_build_array(b || '{"account_no":"حساب"}')), ('print_bank_accounts.0.swift:unknown', jsonb_build_array(b || '{"swift":"X"}'))) t(a, x) loop
    return next is(tests.t9a_err(tests.t9a(r, 'user', 'company_update_settings', jsonb_build_object('print_bank_accounts', bad))), f, f);
  end loop;
  return next is(tests.t9a(r, 'mgr_u', 'company_update_settings', '{"invoice_footer":"س"}') ->> 'code', 'INSUFFICIENT_PERMISSION', 'only who manages the settings');
  return next ok(exists (select 1 from audit.log where table_name = 'companies' and record_id = c and new_data -> 'settings' ? 'print_bank_accounts'), 'audited');
  v := tests.t9a(r, 'user', 'company_update_settings', '{"invoice_footer":" ","print_bank_accounts":[]}');
  return next is(v -> 'settings', was, 'a blank footer and an empty list remove the keys');
  perform tests.t9a(r, 'user', 'company_update_settings', jsonb_build_object('invoice_footer', 'س', 'print_bank_accounts', jsonb_build_array(b)));
  return next is(tests.t9a(r, 'user', 'company_update_settings', '{"invoice_footer":null,"print_bank_accounts":null}') -> 'settings', was, '... and so does null');
end $$;
