-- T009 PR B (migrations 20270123000016-17): not bought, the orders from shortages, the brand filter of the stock reports; and that the fields change no figure
-- of a report. Fixtures: tests.po_new, tests.sinv_* (sales), tests.t9a (t9a_parties), tests.t9b* (t9b_items).

-- purchase_invoice draft payload of one line
create or replace function tests.t9b_pi(r jsonb, p_item text, p_extra jsonb default '{}')
returns jsonb language sql as $$
  select jsonb_build_object('warehouse_id', r -> 'w', 'supplier_id', r -> 's1', 'invoice_date', tests.dd_today(),
                            'lines', jsonb_build_array(jsonb_build_object('item_id', r -> p_item, 'qty', 1, 'unit_cost', 10))) || p_extra $$;

-- posts a purchase invoice as the owner: the answer, or {code, detail} of the refusal
create or replace function tests.t9b_pi_post(r jsonb, p_id uuid)
returns jsonb language plpgsql as $$
declare v jsonb; d text; m text;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  begin
    v := public.purchase_invoice_post(tests.tr_k(r, 'company'), p_id, gen_random_uuid());
  exception when others then
    get stacked diagnostics d = pg_exception_detail, m = message_text;
    v := jsonb_build_object('code', m, 'detail', coalesce(nullif(d, '')::jsonb, 'null'::jsonb));
  end;
  perform tests.as_postgres();
  return v;
end $$;

-- a purchase invoice draft of the main supplier with a line per quantity, all on one order line
create or replace function tests.t9b_from_order(r jsonb, p_item uuid, p_ol uuid, p_qty numeric[], p_unit uuid default null)
returns jsonb language sql as $$
  select tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a', jsonb_build_object('lines',
    (select jsonb_agg(jsonb_build_object('item_id', p_item, 'unit_id', p_unit, 'qty', q, 'unit_cost', 10, 'order_line_id', p_ol) order by n) from unnest(p_qty) with ordinality x(q, n))))) $$;

-- ------------------------------------------------------------------ 05 bought, and the orders from shortages
create or replace function tests.test_t9b_15_purchases()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b15@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci'); w uuid := tests.tr_k(r, 'w'); d jsonb; po jsonb; e jsonb; s jsonb; fp text;
begin
  d := tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a'));
  po := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(bi, 1), tests.po_l(a, 5)));
  perform tests.t9b(r, 'user', 'a', '{"is_purchasable":false}');
  fp := tests.po_fp(c);
  return next is(tests.t9b_errs(tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a'))), 'item_id:not_purchasable', 'a purchase invoice draft with an item that is not bought: refused');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.purchase_invoice_post(%L, %L, gen_random_uuid())', c, d ->> 'id'));
  return next is(e #>> '{detail,errors,0,code}', 'not_purchasable', 'a draft saved before is not posted');
  e := tests.po_serr(r, 'user', jsonb_build_object('warehouse_id', w, 'supplier_id', r -> 's1', 'lines', jsonb_build_array(tests.po_l(bi, 1), tests.po_l(a, 5))));
  return next is(e #> '{detail,errors}', '[{"line": 2, "field": "item_id", "code": "not_purchasable"}]'::jsonb, 'an order: refused, its line named');
  e := tests.po_serr(r, 'user', jsonb_build_object('id', po -> 'id', 'status', 'sent'));
  return next is(e #> '{detail,errors}', '[{"line": 2, "field": "item_id", "code": "not_purchasable"}]'::jsonb, 'an order drafted before is not sent');
  return next is(tests.po_save(r, 'user', jsonb_build_object('id', po -> 'id', 'notes', 'x')) ->> 'notes', 'x', '... its note may still change');
  return next is(tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25))) ->> 'status', 'posted', 'it is sold as before');
  perform tests.as_postgres();
  delete from public.purchase_order_lines where company_id = c; delete from public.purchase_orders where company_id = c;
  -- shortages: a (99 of 200, not bought), bi (50 of 60, no fields), ci (0 of 10)
  update public.items set min_stock = 200 where id = a; update public.items set min_stock = 60 where id = bi; update public.items set min_stock = 10 where id = ci;
  perform tests.t9b(r, 'user', 'bi', jsonb_build_object('preferred_supplier_id', r -> 's2'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, w);
  perform tests.as_postgres();
  return next is(jsonb_build_array(s -> 'not_purchasable', s -> 'unassigned', jsonb_array_length(s -> 'orders')), jsonb_build_array(jsonb_build_array(a), jsonb_build_array(ci), 1), 'what is not bought is named and never ordered; no supplier: unassigned as before');
  return next is((select o.supplier_id::text || ' ' || trim_scale(l.qty) || ' ' || l.unit_id || ' ' || trim_scale(l.factor) from public.purchase_orders o join public.purchase_order_lines l on l.order_id = o.id where o.company_id = c),
                 (r ->> 's2') || ' 70 ' || (r ->> 'piece') || ' 1', 'the preferred supplier, with no purchase before; no reorder quantity: 2 x 60 - 50 = 70 pieces as before');
  delete from public.purchase_order_lines where company_id = c; delete from public.purchase_orders where company_id = c;
  perform tests.t9b(r, 'user', 'bi', jsonb_build_object('reorder_qty', 100, 'purchase_unit_id', r -> 'carton'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, w);
  perform tests.as_postgres();
  return next is((select trim_scale(l.qty) || ' ' || l.unit_id || ' ' || trim_scale(l.factor) || ' ' || trim_scale(l.base_qty) from public.purchase_order_lines l where l.company_id = c), '9 ' || (r ->> 'carton') || ' 12 108',
                 'reorder 100 in cartons of 12: 9 cartons');
  delete from public.purchase_order_lines where company_id = c; delete from public.purchase_orders where company_id = c;
  perform tests.t9b(r, 'user', 'bi', '{"purchase_unit_id":null}');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's2', 'is_active', false));
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.purchase_order_from_shortages(c, w);
  return next is(s -> 'unassigned', jsonb_build_array(bi, ci), 'a stopped preferred supplier and no other: unassigned');
  perform tests.po_new_order(r, 'user', 'wb', 's1', jsonb_build_array(tests.po_l(bi, 1)));
  s := public.purchase_order_from_shortages(c, w);
  perform tests.as_postgres();
  return next is((select trim_scale(l.qty) || ' ' || o.supplier_id from public.purchase_order_lines l join public.purchase_orders o on o.id = l.order_id where l.company_id = c and o.source = 'shortages'), '100 ' || (r ->> 's1'),
                 '... else the last supplier, as before, and the reorder quantity');
  return next is(tests.po_fp(c) <> fp, true, 'only the one sale moved stock');
end $$;

-- ------------------------------------------------------------------ 05b the goods of an order that was sent before the item was marked
create or replace function tests.test_t9b_15b_sent_order()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b15b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); s3 uuid; o jsonb; o2 jsonb; od jsonb; v jsonb; d uuid; fr uuid;
  ln text; q numeric := (select sum(qty) from public.stock_balances where company_id = c and item_id = a);
begin
  s3 := (tests.t9a(r, 'user', 'supplier_upsert', '{"name":"مورد آخر"}') ->> 'id')::uuid;
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 5), tests.po_l(bi, 2)), '{"status":"sent"}');
  o2 := tests.po_new_order(r || jsonb_build_object('s1', s3), 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 5)), '{"status":"sent"}');
  od := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 5)));
  perform tests.as_postgres();
  ln := (select id::text from public.purchase_order_lines where order_id = (o ->> 'id')::uuid and item_id = a);
  fr := (tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a')) ->> 'id')::uuid;
  perform tests.t9b(r, 'user', 'a', '{"is_purchasable":false}');
  -- a line of the order that was sent: saved and posted, in part and then the rest
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a', jsonb_build_object('order_id', o -> 'id', 'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 2, 'unit_cost', 10, 'order_line_id', ln)))));
  d := (v ->> 'id')::uuid;
  return next ok(d is not null, 'the goods of an order sent before: the invoice is saved ' || left(v::text, 160));
  v := tests.t9b_pi_post(r, d);
  return next is(v ->> 'status', 'posted', '... and posted');
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = (o ->> 'id')::uuid) || ' ' || (select trim_scale(sum(qty) - q) from public.stock_balances where company_id = c and item_id = a), 'partly_received 2', '... two pieces in stock, the order partly received');
  -- free lines, and lines of any other order, stay refused
  return next is(tests.t9b_errs(tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a', jsonb_build_object('order_id', o -> 'id')))), 'item_id:not_purchasable', 'a free line beside the order: refused');
  return next is(tests.t9b_pi_post(r, fr) #>> '{detail,errors,0,code}', 'not_purchasable', 'a free line saved before: not posted');
  for v in select jsonb_build_object('what', w, 'line', l) from (values ('an order still a draft', (select id from public.purchase_order_lines where order_id = (od ->> 'id')::uuid)),
      ('another supplier''s order', (select id from public.purchase_order_lines where order_id = (o2 ->> 'id')::uuid)), ('another item''s line', (select id from public.purchase_order_lines where order_id = (o ->> 'id')::uuid and item_id = bi)),
      ('no such line', gen_random_uuid())) t(w, l) loop
    return next ok(tests.t9b_errs(tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 1, 'unit_cost', 10, 'order_line_id', v -> 'line')))))) ~ 'item_id:not_purchasable',
                   'refused: ' || (v ->> 'what'));
  end loop;
  -- the order is no longer awaited: a draft that names it is not posted
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 3, 'unit_cost', 10, 'order_line_id', ln)))));
  d := (v ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.purchase_orders set status = 'received' where id = (o ->> 'id')::uuid;
  return next is(tests.t9b_pi_post(r, d) #>> '{detail,errors,0,code}', 'not_purchasable', 'an order received whole has nothing left to bring');
  perform tests.as_postgres();
  update public.purchase_orders set status = 'partly_received' where id = (o ->> 'id')::uuid;
  return next is(tests.t9b_pi_post(r, d) ->> 'status', 'posted', '... one still awaited has: the rest is posted');
end $$;

-- ------------------------------------------------------------------ 05c ... up to what that order still awaits
create or replace function tests.test_t9b_15c_order_bound()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b15c@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece');
  o jsonb; la uuid; lb uuid; big uuid; two uuid; f1 uuid; f2 uuid; f3 uuid; v jsonb; fp text; n int;
begin
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 5), tests.po_l(bi, 2)), '{"status":"sent"}');
  la := (select id from public.purchase_order_lines where order_id = (o ->> 'id')::uuid and item_id = a);
  lb := (select id from public.purchase_order_lines where order_id = (o ->> 'id')::uuid and item_id = bi);
  perform tests.t9b(r, 'user', 'a', '{"is_purchasable":false,"name_ar":"زيت قديم"}');
  big := (tests.t9b_from_order(r, a, la, '{500}') ->> 'id')::uuid; two := (tests.t9b_from_order(r, a, la, '{3,3}') ->> 'id')::uuid;
  f1 := (tests.t9b_from_order(r, a, la, '{4}') ->> 'id')::uuid; f2 := (tests.t9b_from_order(r, a, la, '{4}') ->> 'id')::uuid; f3 := (tests.t9b_from_order(r, a, la, '{1}') ->> 'id')::uuid;
  fp := tests.po_fp(c);
  return next is(tests.t9b_pi_post(r, big) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'qty', 'code', 'order_awaits', 'item_id', a, 'item', 'زيت قديم', 'awaited', 5, 'unit', 'حبة')),
                 '500 against an order of 5: refused, naming the item and what is awaited');
  return next is((select jsonb_agg(e - array['item_id', 'item', 'unit']) from jsonb_array_elements(tests.t9b_pi_post(r, two) #> '{detail,errors}') e), '[{"line": 2, "field": "qty", "code": "order_awaits", "awaited": 5}]'::jsonb,
                 'two lines of 3 on one order line are 6: refused at the second');
  return next is(tests.po_fp(c), fp, '... nothing moved');
  return next is(tests.t9b_pi_post(r, f1) ->> 'status', 'posted', '4 of the 5: posted');
  return next is(tests.t9b_pi_post(r, f2) #>> '{detail,errors,0,awaited}', '1', 'another 4 saved before: refused, one is awaited');
  return next is(tests.t9b_pi_post(r, f3) ->> 'status', 'posted', 'the last one: posted');
  return next is((select status from public.purchase_orders where id = (o ->> 'id')::uuid), 'partly_received', 'the order still awaits its other line');
  return next is(tests.t9b_errs(tests.t9b_from_order(r, a, la, '{1}')), 'item_id:not_purchasable', '... but nothing more is saved on the line received whole');
  return next is(tests.t9b_pi_post(r, f2) #>> '{detail,errors,0,code}' || ' ' || (tests.t9b_pi_post(r, f2) #>> '{detail,errors,0,awaited}'), 'order_awaits 0', '... nor posted');
  -- an item that is bought: more than was ordered is a warning, as before
  v := tests.t9b_pi_post(r, (tests.t9b_from_order(r, bi, lb, '{50}') ->> 'id')::uuid);
  return next is((v ->> 'status') || ' ' || (v #>> '{warnings,0,code}'), 'posted ORDER_QTY_EXCEEDED', 'an item that is bought keeps its warning');
  -- a carton of 12 received by twos: sixths that round up never stop the last two
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(bi, 1, jsonb_build_object('unit_id', r -> 'carton'))), '{"status":"sent"}');
  lb := (select id from public.purchase_order_lines where order_id = (o ->> 'id')::uuid);
  perform tests.t9b(r, 'user', 'bi', '{"is_purchasable":false}');
  for n in 1..6 loop v := tests.t9b_pi_post(r, (tests.t9b_from_order(r, bi, lb, '{2}', p) ->> 'id')::uuid); end loop;
  return next is(v ->> 'status', 'posted', 'a carton received two pieces at a time, six times');
  return next is(tests.t9b_errs(tests.t9b_from_order(r, bi, lb, '{1}', p)), 'item_id:not_purchasable', '... and not one piece more');
end $$;

-- ------------------------------------------------------------------ 06 the brand in the stock reports; the figures without it
create or replace function tests.test_t9b_16_brand()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b16@x.test'); c uuid := tests.tr_k(r, 'company'); k text; v jsonb; w jsonb; before jsonb := '{}'; after jsonb := '{}';
  kinds text[] := array['report_stock_balances', 'report_stock_valuation', 'report_low_stock', 'report_expiry', 'report_negative_stock', 'report_slow_moving', 'report_count_differences', 'report_write_offs'];
begin
  perform tests.as_postgres();
  update public.items set min_stock = 500 where id in (tests.tr_k(r, 'a'), tests.tr_k(r, 'bi'));
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 2, 25), tests.sinv_l(tests.tr_k(r, 'bi'), 1, 40)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  foreach k in array kinds loop execute format('select public.%I($1, ''{}'')', k) into v using c; before := before || jsonb_build_object(k, v); end loop;
  perform tests.t9b(r, 'user', 'a', jsonb_build_object('brand', 'Kenar', 'weight_kg', 1, 'volume_m3', 1, 'hs_code', '847130', 'description', 'x', 'reorder_qty', 5, 'min_sale_price', 1000, 'is_sellable', false, 'is_purchasable', false,
                                                     'preferred_supplier_id', r -> 's1'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  foreach k in array kinds loop execute format('select public.%I($1, ''{"brand": null}'')', k) into v using c; after := after || jsonb_build_object(k, v); end loop;
  return next is(after, before, 'the fields change no figure of the eight reports');
  foreach k in array kinds loop
    execute format('select public.%I($1, ''{"brand": " kenar "}'')', k) into v using c;
    return next ok(not exists (select 1 from jsonb_array_elements(v -> 'rows') x where (x ->> 'item_id')::uuid <> tests.tr_k(r, 'a')), k || ': only the brand''s items, whatever the case');
    execute format('select public.%I($1, ''{"brand": "لا أحد"}'')', k) into v using c;
    return next is(jsonb_array_length(v -> 'rows'), 0, '... another brand: none');
    return next is(tests.inv_err(format('select public.%I(%L, ''{"brand": 5}'')', k, c)) #> '{detail,errors,0}', '{"field":"brand","code":"invalid"}'::jsonb, '... a brand that is no text');
  end loop;
  v := public.report_stock_balances(c, '{"brand":"Kenar"}');
  return next is(jsonb_array_length(v -> 'rows'), 1, 'the balances of the brand: its one item');
  v := public.report_stock_valuation(c, '{"brand":"Kenar"}'); w := public.report_stock_valuation(c, jsonb_build_object('item_id', r -> 'a'));
  return next is(v -> 'totals', w -> 'totals', 'the totals follow the filter');
  return next ok(tests.inv_err(format('select public.report_item_card(%L, %L)', c, jsonb_build_object('item_id', r -> 'a', 'brand', 'Kenar'))) #>> '{detail,errors,0,code}' = 'unknown_key', 'the item card has no brand filter');
  perform tests.as_postgres();
end $$;
