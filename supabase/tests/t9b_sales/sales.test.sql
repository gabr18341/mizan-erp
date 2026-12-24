-- T009 PR B (migration 20270123000014): what the items' fields change in the sales: not for sale, the lowest sale price and its approval.
-- Fixtures: tests.po_new, tests.sinv_* (sales), tests.t9a (t9a_parties), tests.t9b* (t9b_items), tests.t9b_pi (t9b_stock).

-- ------------------------------------------------------------------ 01 for sale
create or replace function tests.test_t9b_11_sellable()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); v_draft uuid; v_quote uuid; v_sold jsonb; e jsonb; v jsonb; fp text;
begin
  v_sold := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25)));
  v_draft := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 40), tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 65))));
  v_quote := (tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('branch_id', r -> 'main', 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)))) ->> 'id')::uuid;
  perform tests.t9b(r, 'user', 'a', '{"is_sellable":false}');
  fp := tests.po_fp(c);
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 40), tests.sinv_l(a, 1, 25))));
  return next is(e #> '{detail,errors}', '[{"line": 2, "field": "item_id", "code": "not_sellable"}]'::jsonb, 'a new draft with an item not for sale: refused, its line named');
  return next is((select count(*)::int from public.sales_invoice_lines where invoice_id = v_draft), 2, 'the draft saved before stays as it was');
  e := tests.sinv_perr(r, 'user', v_draft);
  return next is(e #> '{detail,errors}', '[{"line": 2, "field": "item_id", "code": "not_sellable"}]'::jsonb, '... it is not posted, the owner''s neither');
  return next is(tests.sinv_status(v_draft), 'draft', '... and is still a draft');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('branch_id', r -> 'main', 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)))) #>> '{detail,errors,0,code}', 'not_sellable', 'a quote: refused');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_quote, 'status', 'sent')) ->> 'status', 'sent', 'a quote made before is still sent');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.sales_quote_to_invoice(%L, %L)', c, v_quote));
  return next is(e #>> '{detail,errors,0,code}', 'not_sellable', '... and becomes no invoice');
  return next is(tests.po_fp(c), fp, 'no refusal moved stock or wrote an entry');
  -- where the flag has no say
  v := tests.t9a(r, 'user', 'stock_transfer_save_draft', jsonb_build_object('source_warehouse_id', r -> 'w', 'dest_warehouse_id', r -> 'w2', 'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'unit_id', r -> 'piece', 'qty', 1))));
  return next ok(v ? 'id', 'a transfer takes it');
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', tests.t9b_pi(r, 'a'));
  return next ok(v ? 'id', 'a purchase takes it');
  v := tests.t9a(r, 'user', 'sales_return_post', jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v_sold -> 'id', 'payments', jsonb_build_array(tests.sinv_p('cash', 25)),
         'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_sold #> '{lines,0,line_id}', 'qty', 1))));
  return next ok(v ? 'id', 'a return of what was sold is not stopped by it: ' || left(v::text, 200));
  -- back
  perform tests.t9b(r, 'user', 'a', '{"is_sellable":true}');
  return next is(tests.sinv_post(r, 'user', v_draft) ->> 'status', 'posted', 'for sale again: the draft posts');
end $$;

-- ------------------------------------------------------------------ 02 the lowest price: the comparison
create or replace function tests.test_t9b_12_min_price_lines()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b12@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); a uuid := tests.tr_k(r, 'a'); v jsonb; k uuid; w text;
begin
  k := (select iu.id from public.item_units iu where iu.item_id = bi and iu.unit_id = tests.tr_k(r, 'carton'));
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 100}'::jsonb where company_id = c;
  w := 'BELOW_MIN_PRICE';
  perform tests.t9b(r, 'user', 'bi', '{"min_sale_price":35}');
  -- at it: nothing; a cent under: said, per unit
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 3, 35), tests.sinv_l(a, 1, 0.01))));
  return next is(v -> 'warnings', '[]'::jsonb, 'at the lowest price: no word; an item without one is never asked about');
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 5), tests.sinv_l(bi, 3, 34.99))));
  return next is(v -> 'warnings', jsonb_build_array(jsonb_build_object('code', w, 'detail', jsonb_build_object('lines', jsonb_build_array(
                 jsonb_build_object('line', 2, 'item_id', bi, 'min_price', 35, 'net_price', 34.99, 'short', 0.03))))), 'a cent under: the draft is saved and names the line, the lowest and the net price');
  -- the carton of 12
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 419, jsonb_build_object('item_unit_id', k)))));
  return next is((v #> '{warnings,0,detail,lines,0}') - 'item_id'::text, '{"line": 1, "min_price": 420, "net_price": 419, "short": 1}'::jsonb, 'a carton: 12 x 35 = 420');
  -- after the line's discount and its share of the invoice's
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 40, '{"discount":10}'))));
  return next is(v -> 'warnings', '[]'::jsonb, '(80 - 10) / 2 = 35: at it');
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 40, '{"discount":10}')), null, '{"discount":1}'));
  return next is(v #>> '{warnings,0,detail,lines,0,net_price}', '34.5', 'the invoice discount counts too');
  -- a tax inside the price is part of the price, as in the list; one on top is not
  perform tests.sinv_itax(r, 'bi', (select id from public.taxes where company_id = c and is_inclusive and is_active limit 1));
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 35))));
  return next is(v -> 'warnings', '[]'::jsonb, 'a price with its tax inside is compared as it is written');
  perform tests.as_postgres(); update public.items set tax_id = null where id = bi;
  -- a dollar item in a pound invoice: at the document's rate, rounded as its price is
  perform tests.t9b(r, 'user', 'bi', '{"price_currency":"USD","min_sale_price":0.5}');
  update public.companies set settings = settings || '{"price_rounding_step": 50}'::jsonb where id = c;
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 1349))));
  return next is(v #>> '{warnings,0,detail,lines,0,min_price}', '1350', '0.5 x 2,650 = 1,325, to the step of 50: 1,350');
  -- ... and in a dollar invoice as it is; a pound item in a dollar invoice is divided
  perform tests.t9b(r, 'user', 'a', '{"min_sale_price":2650}');
  v := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 0.49), tests.sinv_l(a, 1, 0.99)), null, jsonb_build_object('customer_id', r -> 'cu')));
  return next is((select string_agg(x ->> 'min_price', ' ' order by (x ->> 'line')::int) from jsonb_array_elements(v #> '{warnings,0,detail,lines}') x), '0.5 1', 'a dollar invoice');
  -- a quote says the same and is saved
  v := tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('branch_id', r -> 'main', 'lines', jsonb_build_array(tests.sinv_l(a, 1, 2600))));
  return next is((v ->> 'status') || ' ' || (v #>> '{warnings,0,code}') || ' ' || (v #>> '{warnings,0,detail,lines,0,short}'), 'draft ' || w || ' 50.00', 'a quote is saved with the same warning');
  -- no rate at all: a dollar item cannot be compared
  perform tests.as_postgres();
  return next is(private.min_price_lines(c, 'SDG', null, jsonb_build_array(jsonb_build_object('line_no', 1, 'item_id', bi, 'qty', 1, 'factor', 1, 'gross', 1, 'discount', 0, 'header_discount', 0))), '[]'::jsonb, 'without a rate: not asked about');
  return next ok(not has_function_privilege('authenticated', 'private.min_price_lines(uuid, text, numeric, jsonb)', 'execute'), 'the comparison is nobody''s to call');
end $$;

-- ------------------------------------------------------------------ 03 the approval at the post
create or replace function tests.test_t9b_13_min_price_approval()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b13@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); v_id uuid; e jsonb; o jsonb; tok text; ctx jsonb; fp text; dctx jsonb;
begin
  perform tests.sinv_price(r, 'bi', 40);
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 50}'::jsonb where company_id = c;
  perform tests.t9b(r, 'user', 'bi', '{"min_sale_price":35}');
  -- 30 of 40 is a discount within 50 %, but under the lowest price
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 30)), jsonb_build_array(tests.sinv_p('cash', 60))));
  fp := tests.po_fp(c);
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  ctx := e #> '{detail,context}';
  return next is((e ->> 'code') || ' ' || (e #>> '{detail,reason}'), 'APPROVAL_REQUIRED min_price', 'a seller without the right: an approval is asked for');
  return next is(e #> '{detail,min_price_lines}', jsonb_build_array(jsonb_build_object('line', 1, 'item_id', bi, 'min_price', 35, 'net_price', 30, 'short', 10.00)), '... naming the line and the lowest price');
  return next ok((ctx ->> 'reason') ~ '^min_price:10\.00:60\.00:[0-9]+$', '... bound to what is missing, the total and the draft''s version');
  return next is(tests.po_fp(c), fp, '... and nothing is posted');
  -- wrong tokens
  return next is(tests.sinv_perr(r, 'mgr_u', v_id, '{"token":"nope"}') ->> 'code', 'INVALID_APPROVER', 'a made-up token');
  tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', ctx);
  return next is(tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', tok)) ->> 'code', 'INVALID_APPROVER', 'a token of another right');
  tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', ctx);
  -- the draft changes after the approval: lower still
  perform tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('id', v_id)));
  return next is(tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', tok)) ->> 'code', 'INVALID_APPROVER', 'an approval of 30 does not pass 25');
  -- the lowest price rises after the approval
  ctx := tests.sinv_perr(r, 'mgr_u', v_id) #> '{detail,context}';
  tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', ctx);
  perform tests.t9b(r, 'user', 'bi', '{"min_sale_price":36}');
  return next is(tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', tok)) ->> 'code', 'INVALID_APPROVER', '... nor one given before the lowest price went up');
  -- approved
  ctx := tests.sinv_perr(r, 'mgr_u', v_id) #> '{detail,context}';
  tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', ctx);
  o := tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('discount_token', tok));
  perform tests.as_postgres();
  return next is((o ->> 'status') || ' ' || (o ->> 'approved_by'), 'posted ' || (r ->> 'owner_m'), 'with the manager''s token: posted, approved by him');
  return next is((select jsonb_build_array(new_data -> 'min_price_approved_by', new_data -> 'self_approved_min_price', new_data -> 'self_approved_discount', new_data #> '{min_price_lines,0,min_price}')
                    from audit.log where company_id = c and action = 'sales_invoice_post' and record_id = v_id), jsonb_build_array(r -> 'owner_m', false, false, 36), 'the audit says who approved which price');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'approval_used' and new_data #>> '{context,reason}' = ctx ->> 'reason'), '... and the use of the token');
  return next is(tests.sinv_perr(r, 'mgr_u', tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 50)))),
                 jsonb_build_object('token', tok)) ->> 'code', 'INVALID_APPROVER', 'a token serves one document once');
  -- both limits crossed: one approval, bound to both
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 10}'::jsonb where company_id = c;
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 30)), jsonb_build_array(tests.sinv_p('cash', 60))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  dctx := e #> '{detail,context}';
  return next is((e #>> '{detail,reason}') || ' ' || (e #>> '{detail,effective_pct}') || ' ' || (e #>> '{detail,min_price_lines,0,min_price}'), 'discount 25.0000 36', 'both: one refusal with the discount and the lowest price');
  return next ok((dctx ->> 'reason') ~ '^discount:25\.0000:60\.00:[0-9]+:min_price:12\.00$', '... its context names both');
  tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', jsonb_set(dctx, '{reason}', to_jsonb(regexp_replace(dctx ->> 'reason', ':min_price:.*$', ''))));
  return next is(tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', tok)) ->> 'code', 'INVALID_APPROVER', 'an approval of the discount alone does not pass the price');
  tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', dctx);
  return next is(tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('token', tok)) ->> 'status', 'posted', 'one PIN for the two');
  -- the holder of the right approves by selling; it is written down
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 35)), jsonb_build_array(tests.sinv_p('cash', 35))));
  o := tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select jsonb_build_array(new_data -> 'self_approved_min_price', new_data -> 'min_price_approved_by') from audit.log where company_id = c and action = 'sales_invoice_post' and record_id = v_id),
                 jsonb_build_array(true, r -> 'owner_m'), 'the owner sells under it himself: posted, and the audit says he approved it');
  -- at or above it: as before, and the audit has no new key
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 40)), jsonb_build_array(tests.sinv_p('cash', 40))));
  return next is(tests.sinv_post(r, 'mgr_u', v_id) ->> 'status', 'posted', 'at the list price: no approval');
  perform tests.as_postgres();
  return next ok(not (select new_data ?| array['min_price_lines', 'min_price_approved_by', 'self_approved_min_price'] from audit.log where company_id = c and action = 'sales_invoice_post' and record_id = v_id), '... and an audit row as before');
end $$;

-- ------------------------------------------------------------------ 04 the rate a price is judged at, and whose approval it was
create or replace function tests.test_t9b_19_min_price_rate_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b19@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); v_id uuid; v_old uuid; e jsonb;
begin
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 100}'::jsonb where company_id = c;
  perform tests.t9b(r, 'user', 'bi', '{"price_currency":"USD","min_sale_price":0.5}');
  -- a price typed for an item no list prices: its draft holds no rate
  v_old := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 1325)), jsonb_build_array(tests.sinv_p('cash', 1325))));
  perform tests.sinv_price(r, 'bi', 0.5);
  -- drafted at 2,650 (the lowest is 1,325), posted when the dollar is at 2,700 (1,350)
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 1325)), jsonb_build_array(tests.sinv_p('cash', 1325))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  perform tests.as_postgres();
  return next is((select jsonb_agg(trim_scale(price_rate) order by id = v_old) from public.sales_invoices where id in (v_id, v_old)), '[2650, null]'::jsonb, 'a draft holds the rate its list prices were made at; a typed price has none');
  return next is(tests.sinv_post(r, 'mgr_u', v_id) ->> 'status', 'posted', '... and is judged at it: at its lowest price, posted with no approval');
  -- the draft with no rate of its own: the rate in force
  e := tests.sinv_perr(r, 'mgr_u', v_old);
  return next is(jsonb_build_array(e -> 'code', e #> '{detail,min_price_lines,0,min_price}'), '["APPROVAL_REQUIRED", 1350]'::jsonb, 'without a rate of its own: the one in force');
  -- the holder of the right sells under the lowest price, within the discount limit: his approval of the price, not of a discount
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 1200)), jsonb_build_array(tests.sinv_p('cash', 1200))));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select jsonb_build_array(new_data -> 'self_approved_min_price', new_data -> 'self_approved_discount') from audit.log where company_id = c and action = 'sales_invoice_post' and record_id = v_id),
                 '[true, false]'::jsonb, 'the audit: he approved the price himself, and no discount');
end $$;
