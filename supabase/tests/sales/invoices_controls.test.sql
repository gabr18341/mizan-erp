-- T004 Task 2, fix round 1: the controls of a sales invoice (migration 20270112000002): the list price and pos.price.override (I-1, ruling S18), the effective
-- discount against the list price and the limit (S19), approvals bound to the figures and to the draft's version (I-2), the due-date overdue test of
-- check_credit (I-3), change only out of cash tendered (I-4), the rate of the invoice date, ZERO_COST hidden from a caller without cost view, an expired quote.
-- Helpers: invoices (tests.sinv_*), invoices_payments (tests.sinv_tokc). Dates do not depend on the calendar: past dates are tests.dd_pd()
-- (20 December of last year) or 20 December two years ago; "today" is tests.dd_today().

-- a list price on the company's default list for the item's base unit (or for the unit `p_unit`, a factor-12 carton key such as 'carton')
create or replace function tests.sinv_price(r jsonb, p_item text, p_price numeric)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company');
begin
  perform tests.as_postgres();
  insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price)
  select c, (select l.id from public.price_lists l where l.company_id = c and l.is_default), i.id, iu.id, p_price
    from public.items i join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id and iu.unit_id = i.base_unit_id
   where i.company_id = c and i.id = tests.tr_k(r, p_item)
  on conflict (company_id, price_list_id, item_unit_id) do update set price = excluded.price;
end $$;

create or replace function tests.sinv_role(r jsonb, p_perm text, p_on boolean)
returns void language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(tests.tr_k(r, 'company'), 'branch_manager', p_perm, p_on);
end $$;

-- ------------------------------------------------------------------ 17 the list price, pos.price.override
create or replace function tests.test_sinv_17_list_price()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si17@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); cu uuid := tests.tr_k(r, 'cu');
  v_main uuid := tests.tr_k(r, 'main'); o jsonb; e jsonb; q jsonb;
begin
  perform tests.sinv_price(r, 'a', 25);
  perform tests.sinv_role(r, 'pos.price.override', false);
  -- at the list price: saved, and the list price is returned (and frozen) on the line
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), null));
  return next is((o -> 'lines' -> 0 ->> 'list_price')::numeric, 25::numeric, 'a line at the list price saves for a member without pos.price.override; list_price 25 is returned');
  -- below it, above it
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 24)), null));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"not_list_price","list_price":25}]'::jsonb, 'below the list price: unit_price/not_list_price {list_price}');
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 26)), null));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"not_list_price","list_price":25}]'::jsonb, 'above it too: any other price needs the override');
  -- an item with no list price: any price needs the override
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 40)), null));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"not_list_price","list_price":null}]'::jsonb, 'no list price at all: not_list_price {list_price: null}');
  -- a quote follows the same rule
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.sales_quote_save(%L, %L::jsonb)$q$, c, jsonb_build_object('branch_id', v_main, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 20)))::text));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"not_list_price","list_price":25}]'::jsonb, 'a quote line at another price: the same refusal');
  q := public.sales_quote_save(c, jsonb_build_object('branch_id', v_main, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25))));
  return next is((q -> 'lines' -> 0 ->> 'list_price')::numeric, 25::numeric, 'a quote line at the list price saves, with its list_price');
  -- the owner holds the override: any price, the list price is still resolved and stored
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 24)), null));
  return next is(((o -> 'lines' -> 0 ->> 'unit_price')::numeric, (o -> 'lines' -> 0 ->> 'list_price')::numeric), (24::numeric, 25::numeric), 'a holder of the override saves price 24 against the list price 25');
  -- granted back to the branch manager (a role override), he may too
  perform tests.sinv_role(r, 'pos.price.override', true);
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 24)), null));
  return next is((o -> 'lines' -> 0 ->> 'list_price')::numeric, 25::numeric, 'with the permission back, the manager saves a lower price');
  -- the branch price wins over the list price
  perform tests.as_postgres();
  insert into public.branch_item_prices (company_id, branch_id, price_list_id, item_unit_id, price)
  select c, v_main, (select l.id from public.price_lists l where l.company_id = c and l.is_default), iu.id, 30
    from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id and i.base_unit_id = iu.unit_id where i.id = a;
  perform tests.sinv_role(r, 'pos.price.override', false);
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null));
  return next is((o -> 'lines' -> 0 ->> 'list_price')::numeric, 30::numeric, 'the branch price 30 is the list price of the branch');
  -- a USD-priced item on an SDG invoice: price x the rate, rounded to the company step (10 x 2,651 = 26,510 -> step 50 -> 26,500)
  perform tests.as_postgres();
  update public.items set price_currency = 'USD' where id = a;
  delete from public.branch_item_prices where company_id = c;
  update public.item_prices set price = 10 where company_id = c and item_id = a;
  update public.companies set settings = settings || '{"price_rounding_step": 50}'::jsonb where id = c;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2651);
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 26500)), null));
  return next is((o -> 'lines' -> 0 ->> 'list_price')::numeric, 26500::numeric, 'a USD item on an SDG invoice: round_to_step(10 x 2,651, 50) = 26,500');
  -- on a USD invoice the same item keeps its USD price; an SDG item (B1, 26,500) becomes USD 26,500 / 2,651 = 10.00
  perform tests.sinv_price(r, 'bi', 26500);
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10), tests.sinv_l(bi, 1, 10)), null, jsonb_build_object('customer_id', cu)));
  return next is(((o -> 'lines' -> 0 ->> 'list_price')::numeric, (o -> 'lines' -> 1 ->> 'list_price')::numeric), (10::numeric, 10::numeric), 'a USD invoice: the USD item keeps 10; the SDG item 26,500 / 2,651 = 10.00');
end $$;

-- ------------------------------------------------------------------ 18 the effective discount against the list price, the limit
create or replace function tests.test_sinv_18_effective_discount()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si18@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); main uuid := tests.tr_k(r, 'main');
  v_id uuid; o jsonb; e jsonb;
begin
  perform tests.sinv_price(r, 'a', 25);
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 10}'::jsonb where id = main;
  -- a lowered price is a discount against the list: 22.5 of 25 = 10% passes, 22 = 12% needs approval
  o := tests.sinv_post(r, 'mgr_u', tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 22.5)), jsonb_build_array(tests.sinv_p('cash', 45)))));
  return next is(o ->> 'status', 'posted', 'price 22.5 against the list 25 is a 10% discount: within the limit, no approval');
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 22)), jsonb_build_array(tests.sinv_p('cash', 44))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'price 22 is 12% below the list: a discount like any other, APPROVAL_REQUIRED');
  return next is((e -> 'detail') - 'context', jsonb_build_object('reason', 'discount', 'max_discount_pct', 10, 'effective_pct', 12), '... {reason, max_discount_pct, effective_pct}');
  -- a price above the list is never a discount; a small discount that leaves the line above the list is none either
  o := tests.sinv_post(r, 'mgr_u', tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 26, '{"discount":1}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 51)))));
  return next is(o ->> 'status', 'posted', 'price 26 with a discount of 1 leaves 51 > 50 (the list value): not a discount');
  -- the line discount and the invoice discount count together: 10% + 10% of the rest = 19%
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 15}'::jsonb where id = main;
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25, '{"discount":10}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 81)), '{"discount":9}'::jsonb));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e -> 'detail' ->> 'effective_pct', '19.0000', 'a 10% line discount + a 10% invoice discount is 19% effective: over a 15% limit');
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 20}'::jsonb where id = main;
  o := tests.sinv_post(r, 'mgr_u', v_id);
  return next is(o ->> 'status', 'posted', '... and inside a 20% limit it posts');
  -- an item with no list price: the discount is against its own gross
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 15}'::jsonb where id = main;
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 100, '{"discount":20}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 80))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e -> 'detail' ->> 'effective_pct', '20.0000', 'no list price: 20 of 100 is 20%');
  -- the list price is frozen at save: a later price change does not turn a plain sale into a discount (post does not re-resolve it)
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 50))));
  perform tests.as_postgres();
  update public.item_prices set price = 50 where company_id = c and item_id = a;
  o := tests.sinv_post(r, 'mgr_u', v_id);
  return next is(o ->> 'status', 'posted', 'the list price went to 50 after the save: the draft still posts on the price it was saved against (frozen at save)');
  -- the limit absent, malformed or above 100 is 0: any discount needs approval, no discount none
  perform tests.sinv_price(r, 'a', 25);
  perform tests.as_postgres();
  update public.branches set settings = settings - 'max_discount_pct' where id = main;
  o := tests.sinv_post(r, 'mgr_u', tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 50)))));
  return next is(o ->> 'status', 'posted', 'no limit configured and no discount: posts');
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":0.5}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 49.5))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e -> 'detail' ->> 'max_discount_pct', '0', 'no limit configured: the limit is 0 (ruling S19)');
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', '... a 1% discount needs approval');
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": "ten"}'::jsonb where id = main;
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a malformed limit ("ten") is 0 as well');
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 150}'::jsonb where id = main;
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a limit above 100 is 0 as well');
end $$;

-- ------------------------------------------------------------------ 19 an approval is bound to the figures and to the draft's version
create or replace function tests.test_sinv_19_approval_binding()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si19@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc'); main uuid := tests.tr_k(r, 'main');
  v_id uuid; o jsonb; e jsonb; v_tok text;
begin
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 15}'::jsonb where id = main;
  -- a 15% limit and a 20% discount (10 of 50): approved at 20%...
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":10}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 40))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next ok((e -> 'detail' -> 'context' ->> 'reason') ~ '^discount:20\.0000:40\.00:[0-9]+$', 'the context carries the maximum effective percentage and the total');
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  -- ... the draft is re-saved at 90% after the approval was requested
  perform tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":45}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 5)), jsonb_build_object('id', v_id)));
  e := tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'the token approved 20%: the draft at 90% is refused with it');
  perform tests.as_postgres();
  return next is((select status from public.sales_invoices where id = v_id), 'draft', '... and it is still a draft');
  -- a re-save with the SAME figures is a new version too
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":10}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 40))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  perform tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":10}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 40)), jsonb_build_object('id', v_id)));
  e := tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a draft saved after the approval was requested needs a new approval, even with equal figures');
  -- the new context, the new token: it posts
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  o := tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('token', v_tok));
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'owner_m'), 'the token of the current version posts it: approved_by the owner');
  -- the same for a credit: approved for 150,000 (a 100,000 limit), re-saved at 400,000
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 150000)), jsonb_build_array(tests.sinv_p('credit', 150000)), jsonb_build_object('customer_id', cc)));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'CREDIT_LIMIT_EXCEEDED', 'a 150,000 credit over the 100,000 limit asks for the credit override');
  return next ok((e -> 'detail' -> 'context' ->> 'reason') ~ '^credit:150000:150000\.00:[0-9]+$', 'the credit context: the credit amount, the total, the version');
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', e -> 'detail' -> 'context');
  perform tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 400000)), jsonb_build_array(tests.sinv_p('credit', 400000)), jsonb_build_object('id', v_id)));
  e := tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a credit approved for 150,000 does not carry a 400,000 draft');
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'CREDIT_LIMIT_EXCEEDED', '... which asks again with its own context');
end $$;

-- ------------------------------------------------------------------ 20 overdue follows the invoices' due dates
create or replace function tests.test_sinv_20_overdue_by_due_date()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si20@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc'); box uuid := tests.tr_k(r, 'box');
  v_t date := tests.dd_today(); v_p2 date := make_date(extract(year from tests.dd_today())::int - 2, 12, 20);
  v_s uuid; v_c2 uuid; v_id uuid; v_v uuid; o jsonb; e jsonb;
begin
  perform tests.dd_cover(c, v_p2 - 5);
  -- a service item: no stock, so the old dates need no stock history
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s := (public.item_upsert(c, tests.inv_item('S1', tests.tr_k(r, 'piece'), '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  v_c2 := (public.customer_upsert(c, '{"name":"عميل آخر","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  -- terms of 30 days, an explicit due date far ahead on an invoice dated two years ago: not overdue
  o := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 100)), jsonb_build_array(tests.sinv_p('credit', 100)),
         jsonb_build_object('customer_id', cc, 'invoice_date', v_p2, 'due_date', v_t + 60))));
  perform tests.as_postgres();
  return next is((private.check_credit(c, cc, 0) ->> 'overdue')::boolean, false, 'an explicit due date ahead: not overdue although invoice date + 30 days is long past');
  -- a due date of today is not overdue; yesterday's is
  perform tests.as_postgres();
  return next is(((select due_date from public.sales_invoices where id = (o ->> 'id')::uuid)), v_t + 60, 'the explicit due date is stored');
  o := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 50)), jsonb_build_array(tests.sinv_p('credit', 50)),
         jsonb_build_object('customer_id', v_c2, 'invoice_date', v_p2, 'due_date', v_t))));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, false, 'due today: not overdue');
  o := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 10)), jsonb_build_array(tests.sinv_p('credit', 10)),
         jsonb_build_object('customer_id', v_c2, 'invoice_date', v_p2, 'due_date', v_t - 1))));
  v_id := (o ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, true, 'a due date of yesterday: overdue');
  e := tests.sinv_perr(r, 'mgr_u', tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 5)), jsonb_build_array(tests.sinv_p('credit', 5)), jsonb_build_object('customer_id', v_c2))));
  return next is(e ->> 'code', 'CREDIT_LIMIT_EXCEEDED', 'an overdue customer is refused further credit by a manager without the override');
  return next is((e -> 'detail' ->> 'overdue')::boolean, true, '... detail.overdue = true');
  -- the overdue invoice settled by a receipt: not overdue again (the other invoice is due today)
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_v := tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c2, 'amount', 10,
           'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_id, 'amount', 10))));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, false, 'a receipt allocated to the overdue invoice settles it: no longer overdue');
  -- default due date: no due_date given = invoice date + the customer's terms; two years ago + 30 days is past
  o := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 20)), jsonb_build_array(tests.sinv_p('credit', 20)),
         jsonb_build_object('customer_id', cc, 'invoice_date', v_p2))));
  v_id := (o ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select due_date from public.sales_invoices where id = v_id), v_p2 + 30, 'no due date: invoice date + payment_terms_days');
  return next is((private.check_credit(c, cc, 0) ->> 'overdue')::boolean, true, '... and it is overdue');
  -- cancelling it clears the overdue flag (a cancelled invoice is no debt)
  perform tests.sinv_cancel(r, 'user', v_id, 'سبب');
  perform tests.as_postgres();
  return next is((private.check_credit(c, cc, 0) ->> 'overdue')::boolean, false, 'a cancelled invoice neither counts nor hides: not overdue again');
  -- the ledger rule for debits that are not invoices (opening balances) is untouched: see test_customers_06_overdue
end $$;

-- ------------------------------------------------------------------ 21 change only out of cash tendered
create or replace function tests.test_sinv_21_change_rules()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si21@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc');
  v_id uuid; o jsonb; e jsonb;
begin
  -- the plan's example stays exact: 25,000 with USD 10 at 2,650 = change 1,500
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash_usd', 10)));
  return next is((o ->> 'change_amount')::numeric, 1500::numeric, 'USD 10 for 25,000: change 1,500');
  -- no change beside a credit portion
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)),
         jsonb_build_array(tests.sinv_p('credit', 20000), tests.sinv_p('cash_usd', 10)), jsonb_build_object('customer_id', cc))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"change_with_credit"}]'::jsonb, 'credit 20,000 + USD 10 would pay out 21,500: change_with_credit');
  -- a dollar tender that covers the rest exactly (no change) can sit beside a credit
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('credit', 19700), tests.sinv_p('cash_usd', 2)), jsonb_build_object('customer_id', cc));
  return next is((o ->> 'change_amount')::numeric, 0::numeric, 'credit 19,700 + USD 2 (5,300) pays the total exactly: no change, allowed');
  -- the dollars are not needed: the other methods already cover the total
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)),
         jsonb_build_array(tests.sinv_p('cash', 25000), tests.sinv_p('cash_usd', 10)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":2,"code":"overtender"}]'::jsonb, 'cash 25,000 + USD 10: the dollars are not needed (overtender)');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)),
         jsonb_build_array(tests.sinv_p('bank', 25000), tests.sinv_p('cash_usd', 1)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":2,"code":"overtender"}]'::jsonb, 'bank 25,000 + a dollar: overtender');
  -- a non-dollar method can never exceed the amount due
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)),
         jsonb_build_array(tests.sinv_p('bank', 30000), tests.sinv_p('cash_usd', 1)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":25000,"paid":30000}]'::jsonb, 'bank 30,000 beside a dollar: sum_mismatch (never above the amount due)');
  -- the change is paid from the branch's SDG cash box and the dollars enter the dollar box (the entry of the first sale)
  return next is(tests.sinv_lines(tests.sinv_entry(c, (o ->> 'id')::uuid)), 'ar:D:19700 sales:C:25000 usd:D:5300', 'the credit + dollars sale: Dr receivables / Dr the dollar box / Cr sales');
end $$;

-- ------------------------------------------------------------------ 22 the rate of the invoice date, ZERO_COST, an expired quote, total_base
create or replace function tests.test_sinv_22_dates_rates_quotes()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si22@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); cu uuid := tests.tr_k(r, 'cu');
  main uuid := tests.tr_k(r, 'main'); v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1);
  v_id uuid; o jsonb; e jsonb; q jsonb; v_q uuid;
begin
  -- the USD rate of a back-dated invoice: none before the date = today's rate (2,650); then a rate of that day
  perform tests.dd_cover(c, v_c - 5);
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 1)), jsonb_build_array(tests.sinv_p('cash', 1, '{"currency":"USD"}'::jsonb)),
         jsonb_build_object('customer_id', cu, 'invoice_date', v_p)));
  return next is((o ->> 'exchange_rate')::numeric, 2650::numeric, 'a date before the first rate: today''s rate');
  perform tests.as_postgres();
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', 2400, (v_p::timestamp + time '10:00') at time zone 'Africa/Khartoum');
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 1)), jsonb_build_array(tests.sinv_p('cash', 1, '{"currency":"USD"}'::jsonb)),
         jsonb_build_object('customer_id', cu, 'invoice_date', v_p)));
  v_id := (o ->> 'id')::uuid;
  return next is((o ->> 'exchange_rate')::numeric, 2400::numeric, 'the draft shows the rate in force on its date (2,400)');
  o := tests.sinv_post(r, 'user', v_id);
  return next is(((o ->> 'exchange_rate')::numeric, (o ->> 'total_base')::numeric), (2400::numeric, 2400::numeric), 'posted at the rate of the invoice date: total_base = 1 x 2,400');
  perform tests.as_postgres();
  return next is((select l.exchange_rate from public.journal_lines l join public.accounts x on x.id = l.account_id where l.entry_id = (o ->> 'journal_entry_id')::uuid and x.system_key = 'sales'), 2400::numeric, 'the entry carries it');
  -- a day later than that rate, and today
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 1)), jsonb_build_array(tests.sinv_p('cash', 1, '{"currency":"USD"}'::jsonb)), jsonb_build_object('customer_id', cu, 'invoice_date', v_p + 3));
  return next is((o ->> 'exchange_rate')::numeric, 2400::numeric, 'three days after the rate: still 2,400 (the latest on or before the date)');
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 1)), jsonb_build_array(tests.sinv_p('cash', 1, '{"currency":"USD"}'::jsonb)), jsonb_build_object('customer_id', cu));
  return next is((o ->> 'exchange_rate')::numeric, 2650::numeric, 'today: today''s rate');
  -- total_base is rounded: USD 3.33 at 2,651.55 = 8,829.6615 -> 8,829.66
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2651.55);
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 3.33)), jsonb_build_array(tests.sinv_p('cash', 3.33, '{"currency":"USD"}'::jsonb)), jsonb_build_object('customer_id', cu));
  return next is((o ->> 'total_base')::numeric, 8829.66::numeric, 'total_base = round_money(3.33 x 2,651.55) = 8,829.66');
  -- ZERO_COST is a cost signal: only a caller with inventory.cost.view sees it
  -- C1 has never had a cost (and no stock: a sale into negative stock is allowed by default): the engine warns ZERO_COST
  perform tests.sinv_role(r, 'inventory.cost.view', false);
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(ci, 1, 10)));
  return next ok(o -> 'warnings' @> '[{"code":"ZERO_COST"}]'::jsonb, 'the owner (cost view) is told the item has no cost (ZERO_COST)');
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(ci, 1, 10)), jsonb_build_array(tests.sinv_p('cash', 10))));
  o := tests.sinv_post(r, 'mgr_u', v_id);
  return next is(o ->> 'status', 'posted', 'a manager without cost view sells the same item');
  return next ok(not (o -> 'warnings')::text ~* 'ZERO_COST', '... and is not told it has no cost');
  -- an expired quote does not convert
  perform tests.as_user(tests.tr_k(r, 'user'));
  q := public.sales_quote_save(c, jsonb_build_object('branch_id', main, 'quote_date', v_p, 'valid_until', v_p + 5, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25))));
  v_q := (q ->> 'id')::uuid;
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q));
  return next is(e -> 'detail' -> 'errors', '[{"field":"valid_until","code":"expired"}]'::jsonb, 'a quote past valid_until: valid_until/expired');
  perform public.sales_quote_save(c, jsonb_build_object('id', v_q, 'valid_until', v_t));
  return next ok(public.sales_quote_to_invoice(c, v_q) is not null, 'valid until today converts (the day itself is still valid)');
end $$;

-- ------------------------------------------------------------------ 23 a stale rate is a warning, not a refusal
create or replace function tests.test_sinv_23_rate_stale()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si23@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cu uuid := tests.tr_k(r, 'cu'); o jsonb;
begin
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 2)), jsonb_build_array(tests.sinv_p('cash', 2, '{"currency":"USD"}'::jsonb)), jsonb_build_object('customer_id', cu));
  return next is(o -> 'warnings', '[]'::jsonb, 'a fresh rate: no warning');
  perform tests.as_postgres();
  update public.exchange_rates set effective_at = now() - interval '3 days' where company_id = c;
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 2)), jsonb_build_array(tests.sinv_p('cash', 2, '{"currency":"USD"}'::jsonb)), jsonb_build_object('customer_id', cu));
  return next is(o -> 'warnings' -> 0 ->> 'code', 'RATE_STALE', 'a rate older than 24 hours: RATE_STALE, and the invoice still posts');
  return next is((o -> 'warnings' -> 0 -> 'detail' ->> 'age_minutes')::int >= 4320, true, '... detail.age_minutes is the age');
end $$;
