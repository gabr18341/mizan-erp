-- T009 PR B (migrations 20270123000014-15): the items' new fields at the till: the payload, and an uploaded sale that is never refused for them.
-- Fixtures: tests.pos_* (pos), tests.sinv_price (sales).

-- the owner changes the item A1
create or replace function tests.t9b_set(r jsonb, p jsonb)
returns void language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.item_upsert(tests.tr_k(r, 'company'), p || jsonb_build_object('id', r -> 'a'));
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 04 the till
create or replace function tests.test_t9b_14_till()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('t9b14@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); b jsonb; x jsonb; i jsonb; o jsonb; p text; v_at timestamptz; e jsonb; iss uuid;
begin
  p := c || '/items/' || a || '/' || gen_random_uuid();
  perform tests.t9b_set(r, jsonb_build_object('min_sale_price', 20, 'image_path', p || '.webp', 'thumb_path', replace(p, left(split_part(p, '/', 4), 8), 'aaaaaaaa') || '.webp'));
  b := tests.pos_boot(r, 'cash_u', 't1');
  x := (select e1 from jsonb_array_elements(b -> 'items') e1 where e1 ->> 'id' = a::text);
  return next is(jsonb_build_array(x -> 'is_sellable', x -> 'sale_unit_id', x -> 'min_sale_price', x ->> 'thumb_path' like c || '/items/' || a || '/%'), '[true, null, 20, true]'::jsonb, 'the bootstrap carries the four keys');
  return next ok(not x ?| array['image_path', 'description', 'preferred_supplier_id', 'is_purchasable', 'reorder_qty'] and x::text !~ 'cost', '... and nothing a till has no use for');
  return next is((select count(*)::int from jsonb_object_keys(x)), 18, 'the keys there were (14) and those four');
  v_at := clock_timestamp();
  perform tests.t9b_set(r, '{"is_sellable":false}');
  b := tests.pos_dl(r, 'cash_u', 't1', v_at);
  return next is((select e1 -> 'is_sellable' from jsonb_array_elements(b -> 'items') e1 where e1 ->> 'id' = a::text), 'false'::jsonb, 'the next delta says it is not for sale');
  -- the sale was made at the till, offline: it is never refused
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(a, 1, 25)), 25);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:', 'a device sale of it posts, nothing to review');
  perform tests.t9b_set(r, '{"is_sellable":true}');
  -- under the lowest price: posted and reviewed
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(a, 1, 19)), 19);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:MIN_PRICE_UNAPPROVED', 'under the lowest price without a supervisor: posted, reviewed');
  perform tests.as_postgres();
  select id, error_detail into iss, e from public.sync_issues where client_uuid = (i ->> 'client_uuid')::uuid;
  return next is(e #> '{warnings,0,detail,lines}', jsonb_build_array(jsonb_build_object('line', 1, 'item_id', a, 'min_price', 20, 'net_price', 19, 'short', 1.00)), '... the review names the line and both prices');
  -- closing it takes the right to approve
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'pos.sync.resolve', true), (c, 'branch_manager', 'sales.discount.approve', false)
    on conflict (company_id, role_code, permission) do update set granted = excluded.granted;
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(tests.inv_err(format('select public.sync_issue_resolve(%L, %L, ''accept'')', c, iss)) #>> '{detail,permission}', 'sales.discount.approve', 'closing the review asks for the right to approve a discount');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.sync_issue_resolve(c, iss, 'accept') ->> 'resolution', 'reviewed', '... which the owner has');
  -- with a supervisor's PIN at the device
  perform tests.pos_pin(r, 'user', '2468');
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(a, 1, 19)), 19, null, jsonb_build_object('approver_member_id', r ->> 'owner_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:MIN_PRICE_DEVICE_APPROVED', 'a supervisor''s PIN on the device: posted, approved on the device');
  perform tests.as_postgres();
  return next is((select (new_data ->> 'min_price_approved_by') || ' ' || (new_data ->> 'approved_via') from audit.log where action = 'sales_invoice_post' and record_id = (i ->> 'client_uuid')::uuid), (r ->> 'owner_m') || ' device_pin',
                 '... in the audit too');
  -- a discount over the branch's limit and under the lowest price: both are said
  perform tests.sinv_price(r, 'a', 25);
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(a, 1, 25, '{"discount":10}')), 15);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  perform tests.as_postgres();
  return next is((select string_agg(w ->> 'code', ' ' order by w ->> 'code') from public.sync_issues s, jsonb_array_elements(s.error_detail -> 'warnings') w where s.client_uuid = (i ->> 'client_uuid')::uuid),
                 'DISCOUNT_UNAPPROVED MIN_PRICE_UNAPPROVED', 'both limits crossed: both in one review');
  -- a dollar item at the device's own rate
  perform tests.t9b_set(r, '{"min_sale_price":null}');
  perform tests.as_postgres(); delete from public.item_prices where item_id = a;
  perform tests.t9b_set(r, '{"price_currency":"USD","min_sale_price":1}');
  i := tests.pos_inv(r, 't1', 5, jsonb_build_array(tests.pos_l(a, 1, 2600)), 2600, null, '{"rate_used":{"USD":2600}}');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next ok(tests.pos_st(o) = 'posted' and tests.pos_rv(i) !~ 'MIN_PRICE', 'a dollar item sold at the device''s rate is judged at that rate');
end $$;

-- ------------------------------------------------------------------ the customer's second phone and English name on the till (20270123000019)
create or replace function tests.test_t9b_18_till_customers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('t9b18@x.test'); c uuid := tests.tr_k(r, 'company'); cu uuid; v_at timestamptz; x jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  cu := (public.customer_upsert(c, jsonb_build_object('name', 'مطعم السلام', 'national_id', 'NID-55', 'passport_no', 'PASS-771', 'email', 'a@x.test', 'contact_name', 'فلان')) ->> 'id')::uuid;
  x := (select e from jsonb_array_elements(tests.pos_boot(r, 'cash_u', 't1') -> 'customers') e where e ->> 'id' = cu::text);
  return next is(x ?& array['phone2', 'name_en'] and x -> 'phone2' = 'null' and x -> 'name_en' = 'null', true, 'the two keys are always there, null when not set');
  return next is((select count(*)::int from jsonb_object_keys(x)), 17, 'the fifteen keys there were and those two');
  perform tests.as_postgres();
  v_at := now();  -- one transaction: its rows carry this moment
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.customer_upsert(c, jsonb_build_object('id', cu, 'phone2', '0155443322', 'name_en', 'Al Salam'));
  perform tests.as_postgres();
  x := (select e from jsonb_array_elements(private.pos_customers_json(c, tests.tr_k(r, 'main'), v_at)) e where e ->> 'id' = cu::text);
  return next is(array[x ->> 'phone2', x ->> 'name_en'], array[(select phone2 from public.customers where id = cu), 'Al Salam'], 'a change of them reaches the till with the next delta');
  return next ok(x::text !~ 'NID-55|PASS-771|a@x.test|فلان|national|passport|email|contact', 'never his national ID, passport number, e-mail or contact');
end $$;
