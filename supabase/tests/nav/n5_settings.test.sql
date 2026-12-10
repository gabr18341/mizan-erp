-- N5 items 3, 4 and 6 (migrations 20270113000003, 20270113000004, 20270113000006): the writers of the settings the till and the pages read:
-- branch_upsert max_discount_pct, the new company_update_settings keys, pos_quick_buttons_set; each delivered by pos_bootstrap / pos_delta.
-- Helpers: catalog.test.sql (tests.inv_*), transfers.test.sql (tests.tr_*), sync.test.sql (tests.pos_*), bootstrap_delta.test.sql (tests.pos_boot, tests.pos_dl).

create or replace function tests.n5_verrs(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(p_user);
  return tests.inv_err(p_sql);
end $$;

-- ------------------------------------------------------------------ 06 the branch discount limit
create or replace function tests.test_n5_06_branch_discount_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n506@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); m uuid := tests.tr_k(r, 'main');
  v_since timestamptz; e jsonb; v jsonb; v_nb uuid; o jsonb; i1 jsonb;
begin
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"printer": "EPSON"}'::jsonb where id = m;
  v_since := clock_timestamp() - interval '1 minute';
  perform tests.as_user(u);
  perform public.branch_upsert(c, jsonb_build_object('id', m, 'max_discount_pct', 12.5));
  perform tests.as_postgres();
  return next is((select settings from public.branches where id = m), '{"printer": "EPSON", "max_discount_pct": 12.5}'::jsonb,
                 'the owner sets 12.5: stored as a number, the other branch settings kept');
  return next is(tests.pos_boot(r, 'cash_u', 't1') -> 'branch' -> 'settings' -> 'max_discount_pct', '12.5'::jsonb, 'pos_bootstrap delivers it');
  return next is(tests.pos_dl(r, 'cash_u', 't1', v_since) -> 'branch' -> 'settings' -> 'max_discount_pct', '12.5'::jsonb, '... and pos_delta');
  -- the posting reads it: a 12 % device discount is within the limit now (it was above the fixture's 10 %)
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 120}'::jsonb)), 880);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next ok(tests.pos_st(o) = 'posted' and not (o -> 'results' -> 0 ? 'issue_id'), 'a 12 % discount is within 12.5: no review');
  -- absent = unchanged; null = removed
  perform tests.as_user(u);
  perform public.branch_upsert(c, jsonb_build_object('id', m, 'name_ar', 'الرئيسي'));
  perform tests.as_postgres();
  return next is((select settings ->> 'max_discount_pct' from public.branches where id = m), '12.5', 'a payload without the key keeps it');
  perform tests.as_user(u);
  perform public.branch_upsert(c, jsonb_build_object('id', m, 'max_discount_pct', null));
  perform tests.as_postgres();
  return next is((select settings from public.branches where id = m), '{"printer": "EPSON"}'::jsonb, 'json null removes it (limit 0)');
  perform tests.as_user(u);
  perform public.branch_upsert(c, '{"max_discount_pct": 5.0000000}'::jsonb || jsonb_build_object('id', m));
  perform tests.as_postgres();
  return next is((select settings ->> 'max_discount_pct' from public.branches where id = m), '5', 'review m-3: 5.0000000 is stored as 5 (the readers'' pattern)');
  perform tests.as_user(u);
  perform public.branch_upsert(c, jsonb_build_object('id', m, 'max_discount_pct', 0));
  perform public.branch_upsert(c, jsonb_build_object('id', m, 'max_discount_pct', 100));
  perform tests.as_postgres();
  return next is((select settings -> 'max_discount_pct' from public.branches where id = m), '100'::jsonb, '0 and 100 are valid');
  -- invalid values
  foreach v in array array['101', '-1', '12.345', '"10"', 'true', '{}']::jsonb[] loop
    e := tests.n5_verrs(u, format($q$select public.branch_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', m, 'max_discount_pct', v)));
    return next is(e -> 'detail' -> 'errors', '[{"field":"max_discount_pct","code":"invalid"}]'::jsonb, 'refused: ' || v::text);
  end loop;
  -- a new branch with a limit
  perform tests.as_user(u);
  v_nb := (public.branch_upsert(c, '{"code":"N3","name_ar":"فرع 3","max_discount_pct":5}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select settings from public.branches where id = v_nb), '{"max_discount_pct": 5}'::jsonb, 'a new branch takes its limit');
  -- the permission of branch edits (settings.manage): a branch manager cannot
  e := tests.n5_verrs(tests.tr_k(r, 'mgr_u'), format($q$select public.branch_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', m, 'max_discount_pct', 50)));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:settings.manage', 'a branch manager cannot set it');
end $$;

-- ------------------------------------------------------------------ 07 the company settings the till and the pages read
create or replace function tests.test_n5_07_company_settings_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n507@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user');
  v jsonb; e jsonb; b jsonb; x record;
begin
  perform tests.as_user(u);
  perform public.company_update_settings(c, '{"price_rounding_step": 5}'::jsonb);
  v := public.company_update_settings(c, jsonb_build_object(
         'whatsapp_template', jsonb_build_object('invoice', '  مرحباً {customer_name}، فاتورتك {number} بمبلغ {total}: {link}  ',
                                                 'statement', 'رصيدك حتى {date}: {total}', 'reminder', 'نذكّرك بمبلغ {total}'),
         'scale_barcode', '{"prefixes": ["21", "22"], "item_code_length": 6, "value_kind": "price", "decimals": 2}'::jsonb,
         'receipt', jsonb_build_object('width', 58, 'footer', ' شكراً لزيارتكم ')));
  return next is(v -> 'settings' -> 'whatsapp_template', jsonb_build_object('invoice', 'مرحباً {customer_name}، فاتورتك {number} بمبلغ {total}: {link}',
                   'statement', 'رصيدك حتى {date}: {total}', 'reminder', 'نذكّرك بمبلغ {total}'), 'whatsapp_template stored (trimmed)');
  return next is(v -> 'settings' -> 'scale_barcode', '{"prefixes": ["21", "22"], "item_code_length": 6, "value_kind": "price", "decimals": 2}'::jsonb,
                 'scale_barcode stored');
  return next is(v -> 'settings' -> 'receipt', '{"width": 58, "footer": "شكراً لزيارتكم"}'::jsonb, 'receipt stored');
  return next is(v -> 'settings' -> 'price_rounding_step', '5'::jsonb, 'the other settings are kept');
  -- the readers
  return next is(public.scale_barcode_parse(c, '2112345001009'), null, 'scale_barcode_parse reads the new layout (a wrong check digit is still null)');
  b := tests.pos_boot(r, 'cash_u', 't1') -> 'company' -> 'settings';
  return next ok(b -> 'scale_barcode' = v -> 'settings' -> 'scale_barcode' and b -> 'receipt' = v -> 'settings' -> 'receipt'
                 and b -> 'whatsapp_template' = v -> 'settings' -> 'whatsapp_template', 'pos_bootstrap delivers scale_barcode, receipt and whatsapp_template');
  -- json null removes a key (back to the defaults)
  perform tests.as_user(u);
  v := public.company_update_settings(c, '{"receipt": null}'::jsonb);
  return next ok(not (v -> 'settings' ? 'receipt') and v -> 'settings' ? 'scale_barcode', 'json null removes only that key');
  -- refusals (each alone)
  for x in select * from (values
      ('{"whatsapp_template": {"invoice": "المبلغ {amount}"}}', '[{"field":"whatsapp_template.invoice","code":"placeholder"}]'),
      ('{"whatsapp_template": {"statement": "رابط {link}"}}', '[{"field":"whatsapp_template.statement","code":"placeholder"}]'),
      ('{"whatsapp_template": {"invoice": "{}"}}', '[{"field":"whatsapp_template.invoice","code":"placeholder"}]'),
      ('{"whatsapp_template": {"quote": "x"}}', '[{"field":"whatsapp_template.quote","code":"unknown"}]'),
      ('{"whatsapp_template": {"invoice": "   "}}', '[{"field":"whatsapp_template.invoice","code":"invalid"}]'),
      ('{"whatsapp_template": {"invoice": 5}}', '[{"field":"whatsapp_template.invoice","code":"invalid"}]'),
      ('{"whatsapp_template": {}}', '[{"field":"whatsapp_template","code":"invalid"}]'),
      ('{"scale_barcode": {"prefixes": ["2"]}}', '[{"field":"scale_barcode.prefixes","code":"invalid"}]'),
      ('{"scale_barcode": {"prefixes": ["21", "21"]}}', '[{"field":"scale_barcode.prefixes","code":"invalid"}]'),
      ('{"scale_barcode": {"prefixes": []}}', '[{"field":"scale_barcode.prefixes","code":"invalid"}]'),
      ('{"scale_barcode": {"item_code_length": 10}}', '[{"field":"scale_barcode.item_code_length","code":"invalid"}]'),
      ('{"scale_barcode": {"item_code_length": 5.5}}', '[{"field":"scale_barcode.item_code_length","code":"invalid"}]'),
      ('{"scale_barcode": {"item_code_length": 6, "decimals": 5}}', '[{"field":"scale_barcode.decimals","code":"invalid"}]'),
      ('{"scale_barcode": {"decimals": 6}}', '[{"field":"scale_barcode.decimals","code":"invalid"}]'),
      -- review I-2: the readers' default decimals (3 weight, 2 price) count when decimals is not sent
      ('{"scale_barcode": {"item_code_length": 8}}', '[{"field":"scale_barcode.item_code_length","code":"invalid"}]'),
      ('{"scale_barcode": {"item_code_length": 9, "value_kind": "price"}}', '[{"field":"scale_barcode.item_code_length","code":"invalid"}]'),
      -- review m-5: bidi overrides are refused like control characters
      ('{"whatsapp_template": {"invoice": "مرحباً \u202e{customer_name}"}}', '[{"field":"whatsapp_template.invoice","code":"invalid"}]'),
      ('{"scale_barcode": {"value_kind": "count"}}', '[{"field":"scale_barcode.value_kind","code":"invalid"}]'),
      ('{"scale_barcode": {"checksum": true}}', '[{"field":"scale_barcode.checksum","code":"unknown"}]'),
      ('{"scale_barcode": "20"}', '[{"field":"scale_barcode","code":"invalid"}]'),
      ('{"receipt": {"width": 70}}', '[{"field":"receipt.width","code":"invalid"}]'),
      ('{"receipt": {"width": "58"}}', '[{"field":"receipt.width","code":"invalid"}]'),
      ('{"receipt": {"logo": true}}', '[{"field":"receipt.logo","code":"unknown"}]'),
      -- not a key (withdrawn in fix round 1: no reader)
      ('{"display": {"name_en": "Mizan"}}', '[{"field":"display","code":"unknown"}]')) t(p, err) loop
    e := tests.n5_verrs(u, format($q$select public.company_update_settings(%L, %L::jsonb)$q$, c, x.p));
    return next is(e -> 'detail' -> 'errors', x.err::jsonb, 'refused: ' || x.p);
  end loop;
  -- lengths
  e := tests.n5_verrs(u, format($q$select public.company_update_settings(%L, %L::jsonb)$q$, c,
                                jsonb_build_object('whatsapp_template', jsonb_build_object('invoice', repeat('a', 1001)), 'receipt', jsonb_build_object('footer', repeat('a', 301)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"receipt.footer","code":"invalid"},{"field":"whatsapp_template.invoice","code":"invalid"}]'::jsonb,
                 'a template over 1000 characters and a footer over 300: both reported (in the order of the stored keys)');
  perform tests.as_user(u);
  return next is(public.company_update_settings(c, jsonb_build_object('whatsapp_template', jsonb_build_object('invoice', repeat('a', 1000))))
                   -> 'settings' -> 'whatsapp_template' ->> 'invoice', repeat('a', 1000), '1000 characters are accepted');
  perform tests.as_postgres();
  return next is((select settings -> 'scale_barcode' from public.companies where id = c), '{"prefixes": ["21", "22"], "item_code_length": 6, "value_kind": "price", "decimals": 2}'::jsonb,
                 'a refused call changed nothing');
  -- the owner only (settings.manage)
  e := tests.n5_verrs(tests.tr_k(r, 'mgr_u'), format($q$select public.company_update_settings(%L, '{"receipt": {"width": 80}}'::jsonb)$q$, c));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:settings.manage', 'a branch manager cannot');
end $$;

-- ------------------------------------------------------------------ 08 pos_quick_buttons_set
create or replace function tests.test_n5_08_quick_buttons()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n508@x.test'); c uuid := tests.tr_k(r, 'company'); m uuid := tests.tr_k(r, 'main'); u uuid := tests.tr_k(r, 'user');
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); sv uuid := tests.tr_k(r, 'sv'); ci uuid := tests.tr_k(r, 'ci');
  v_carton uuid; v_piece_a uuid; o jsonb; e jsonb; v_since timestamptz; v_bm uuid; v_other jsonb; x record;
begin
  perform tests.as_postgres();
  select id into v_carton from public.item_units where item_id = bi and factor = 12;
  select id into v_piece_a from public.item_units where item_id = a;
  insert into public.pos_quick_buttons (company_id, branch_id, item_id, position, label) values (c, null, sv, 900, 'للشركة');   -- a company-wide row
  v_since := clock_timestamp() - interval '1 minute';
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.pos_quick_buttons_set(c, m, jsonb_build_array(jsonb_build_object('item_id', a),
         jsonb_build_object('item_id', bi, 'item_unit_id', v_carton, 'label', '  كرتونة B '), jsonb_build_object('item_id', bi)));
  return next is((select jsonb_agg(jsonb_build_object('item_id', b -> 'item_id', 'unit', b -> 'item_unit_id', 'position', b -> 'position', 'label', b -> 'label'))
                    from jsonb_array_elements(o -> 'buttons') b),
                 jsonb_build_array(jsonb_build_object('item_id', a, 'unit', null, 'position', 0, 'label', 'صنف A1'),
                                   jsonb_build_object('item_id', bi, 'unit', v_carton, 'position', 1, 'label', 'كرتونة B'),
                                   jsonb_build_object('item_id', bi, 'unit', null, 'position', 2, 'label', 'صنف B1')),
                 'a branch manager sets three buttons in order; the label defaults to the item name; the same item in another unit is allowed');
  return next is(o ->> 'branch_id', m::text, '... for the branch');
  return next is((select count(*)::int from jsonb_array_elements(tests.pos_boot(r, 'cash_u', 't1') -> 'quick_buttons')), 4,
                 'pos_bootstrap delivers them with the company-wide one');
  return next is((select jsonb_agg(q -> 'label' order by (q ->> 'position')::int) from jsonb_array_elements(tests.pos_dl(r, 'cash_u', 't1', v_since) -> 'quick_buttons') q),
                 '["صنف A1", "كرتونة B", "صنف B1", "للشركة"]'::jsonb, '... and pos_delta, in position order');
  -- replace and clear
  perform tests.as_user(u);
  o := public.pos_quick_buttons_set(c, m, jsonb_build_array(jsonb_build_object('item_id', sv, 'label', 'خبز')));
  return next is(jsonb_array_length(o -> 'buttons'), 1, 'a second call replaces the list (the owner)');
  o := public.pos_quick_buttons_set(c, m, '[]'::jsonb);
  perform tests.as_postgres();
  return next is((select count(*)::int from public.pos_quick_buttons where company_id = c and branch_id = m), 0, '[] clears the branch list');
  return next is((select count(*)::int from public.pos_quick_buttons where company_id = c and branch_id is null), 1, 'the company-wide row is left alone');
  -- refusals
  update public.items set is_active = false where id = ci;
  v_other := tests.pos_new('n508b@x.test');
  for x in select * from (values
      (jsonb_build_array(jsonb_build_object('item_id', gen_random_uuid())), '[{"line":1,"field":"item_id","code":"not_found"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', tests.tr_k(v_other, 'a'))), '[{"line":1,"field":"item_id","code":"not_found"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', ci)), '[{"line":1,"field":"item_id","code":"inactive"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', bi, 'item_unit_id', v_piece_a)), '[{"line":1,"field":"item_unit_id","code":"not_found"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', a), jsonb_build_object('item_id', a)), '[{"line":2,"field":"item_id","code":"duplicate"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', a, 'label', repeat('x', 41))), '[{"line":1,"field":"label","code":"invalid"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', a, 'color', 'red')), '[{"line":1,"field":"color","code":"unknown"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('item_id', a, 'label', E'\u202eخبز')), '[{"line":1,"field":"label","code":"invalid"}]'::jsonb),
      (jsonb_build_array(jsonb_build_object('label', 'x')), '[{"line":1,"field":"item_id","code":"required"}]'::jsonb),
      ((select jsonb_agg(jsonb_build_object('item_id', a)) from generate_series(1, 31)), '[{"field":"buttons","code":"too_many","max":30}]'::jsonb),
      ('{"item_id": null}'::jsonb, '[{"field":"buttons","code":"invalid"}]'::jsonb)) t(p, err) loop
    e := tests.n5_verrs(u, format($q$select public.pos_quick_buttons_set(%L, %L, %L::jsonb)$q$, c, m, x.p));
    return next is(e -> 'detail' -> 'errors', x.err, 'refused: ' || left(x.p::text, 80));
  end loop;
  e := tests.n5_verrs(u, format($q$select public.pos_quick_buttons_set(%L, null, '[]'::jsonb)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_id","code":"required"}]'::jsonb, 'the branch is required');
  e := tests.n5_verrs(u, format($q$select public.pos_quick_buttons_set(%L, %L, '[]'::jsonb)$q$, c, tests.tr_k(v_other, 'main')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_id","code":"not_found"}]'::jsonb, 'another company''s branch: not_found');
  -- who: terminals.manage at the branch
  e := tests.n5_verrs(tests.tr_k(r, 'km_u'), format($q$select public.pos_quick_buttons_set(%L, %L, '[]'::jsonb)$q$, c, m));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:terminals.manage', 'a storekeeper cannot');
  perform tests.as_postgres();
  v_bm := tests.create_user('bmb.n508@x.test');
  perform tests.add_member(c, v_bm, 'branch_manager', array['B']);
  e := tests.n5_verrs(v_bm, format($q$select public.pos_quick_buttons_set(%L, %L, '[]'::jsonb)$q$, c, m));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of branch B cannot set MAIN''s buttons');
  perform tests.as_user(v_bm);
  o := public.pos_quick_buttons_set(c, tests.tr_k(r, 'b'), jsonb_build_array(jsonb_build_object('item_id', a)));
  return next is(jsonb_array_length(o -> 'buttons'), 1, '... but sets his own branch''s');
end $$;
