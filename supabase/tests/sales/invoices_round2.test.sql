-- T004 Task 2, fix round 2 (migration 20270112000002): the price list and the tax follow the customer and the item (S21, S22), overdue honours payments on
-- account, the post-time rate warning, discounts booked to their own account (O34), who the discount limit binds (O35), and the cases the review found
-- missing (tax-inclusive line, carton line, change against the dollar tender, dollars beside a bank payment). Helpers: invoices.test.sql, invoices_controls.test.sql.
-- The dates do not depend on the calendar (tests.dd_*).

-- the signed base balance (credit - debit) of the accounts with a system key, over the whole company
create or replace function tests.sinv_key_net(p_company uuid, p_key text)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(sum(l.credit - l.debit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
           where l.company_id = p_company and a.system_key = p_key);
end $$;

-- the amounts of one entry on one system key, as 'D:x' / 'C:x' (null when no such leg)
create or replace function tests.sinv_leg(p_entry uuid, p_key text)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select string_agg(case when l.debit > 0 then 'D:' || trim(trailing '.' from trim(trailing '0' from l.debit::text))
                                 else 'C:' || trim(trailing '.' from trim(trailing '0' from l.credit::text)) end, ',' order by l.id)
            from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
           where l.entry_id = p_entry and a.system_key = p_key);
end $$;

-- ------------------------------------------------------------------ 24 the price list follows the customer (S21)
create or replace function tests.test_sinv_24_price_list_follows_customer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si24@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc');
  v_main uuid := tests.tr_k(r, 'main'); v_def uuid; v_w uuid; o jsonb; e jsonb;
begin
  perform tests.sinv_price(r, 'a', 25);
  perform tests.as_postgres();
  v_def := (select id from public.price_lists where company_id = c and is_default);
  insert into public.price_lists (company_id, name_ar) values (c, 'قائمة اختبار') returning id into v_w;
  insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price)
  select c, v_w, i.id, iu.id, 20 from public.items i join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id and iu.unit_id = i.base_unit_id
   where i.company_id = c and i.id = a;
  perform tests.sinv_role(r, 'pos.price.override', false);
  -- omitted: the server fills the customer's list (the cash customer and a customer without a list: the company default)
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25))));
  return next is(o ->> 'price_list_id', v_def::text, 'omitted: the default list is filled in');
  -- another list without pos.price.override: refused, with the allowed list
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 20)), null, jsonb_build_object('price_list_id', v_w)));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_def)),
                 'another list needs pos.price.override: not_customer_list {price_list_id: the allowed one}');
  -- the customer's own list is named explicitly: fine
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('price_list_id', v_def)));
  return next is(o ->> 'price_list_id', v_def::text, 'naming the allowed list is accepted');
  -- a holder of the override may name another list; its price is the list price
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 20)), null, jsonb_build_object('price_list_id', v_w)));
  return next is(concat_ws('|', o ->> 'price_list_id', o -> 'lines' -> 0 ->> 'list_price'), v_w::text || '|20.0000', 'a holder saves on the wholesale list: list price 20');
  -- the customer is moved to the wholesale list: omitted now means that list, and its price is the list price for everyone
  perform tests.as_postgres();
  update public.customers set price_list_id = v_w where id = cc;
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 20)), null, jsonb_build_object('customer_id', cc)));
  return next is(concat_ws('|', o ->> 'price_list_id', o -> 'lines' -> 0 ->> 'list_price'), v_w::text || '|20.0000', 'the customer''s list is used when omitted: wholesale, list price 20');
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('customer_id', cc, 'price_list_id', v_def)));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_w)),
                 'the company default list is "another list" for a customer on the wholesale list');
  -- a quote follows the same rule
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.sales_quote_save(%L, %L::jsonb)$q$, c,
         jsonb_build_object('branch_id', v_main, 'customer_id', cc, 'price_list_id', v_def, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)))::text));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_w)),
                 'a quote: the same refusal');
  o := public.sales_quote_save(c, jsonb_build_object('branch_id', v_main, 'customer_id', cc, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 20))));
  return next is(o ->> 'price_list_id', v_w::text, 'a quote with no list takes the customer''s');
end $$;

-- ------------------------------------------------------------------ 25 the line's tax is the item's tax (S22)
create or replace function tests.test_sinv_25_tax_follows_item()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si25@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); main uuid := tests.tr_k(r, 'main');
  v_tx uuid; v_ti uuid; v_id uuid; o jsonb; e jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة 15","rate":15,"is_inclusive":false}'::jsonb) ->> 'id')::uuid;
  v_ti := (public.tax_upsert(c, '{"name_ar":"ضريبة شاملة","rate":15,"is_inclusive":true}'::jsonb) ->> 'id')::uuid;
  perform tests.sinv_price(r, 'a', 100);
  perform tests.sinv_itax(r, 'a', v_tx);
  -- omitted: the item's tax is applied
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100))));
  return next is((o ->> 'tax_total')::numeric, 15::numeric, 'omitted: the item''s exclusive 15% (list 100) is applied');
  -- the reviewer's example: the client swaps it for the inclusive tax; refused for the owner too
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100, jsonb_build_object('tax_id', v_ti)))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'tax_id', 'code', 'not_item_tax', 'tax_id', v_tx)),
                 'tax_id of another tax: not_item_tax {tax_id: the item''s}, no permission overrides it');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100, '{"tax_id":null}'::jsonb))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'tax_id', 'code', 'not_item_tax', 'tax_id', v_tx)),
                 'tax_id null on an item that has a tax is refused too');
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100, jsonb_build_object('tax_id', v_tx)))));
  return next is((o ->> 'tax_total')::numeric, 15::numeric, 'repeating the item''s own tax is accepted');
  -- a tax-inclusive line (list 115 includes 15%): net 100, tax 15; the discount measure is the same net of tax: 11.5 off 115 is 10%
  perform tests.sinv_itax(r, 'a', v_ti);
  perform tests.sinv_price(r, 'a', 115);
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 5}'::jsonb where id = main;
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 115, '{"discount":11.5}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 103.5))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(concat_ws('|', e ->> 'code', e -> 'detail' ->> 'effective_pct'), 'APPROVAL_REQUIRED|10.0000', 'inclusive line: 11.5 off 115 is 10% net of tax, above a 5% limit');
  o := tests.sinv_post(r, 'user', v_id);
  return next is(concat_ws('|', o -> 'lines' -> 0 ->> 'net', o ->> 'tax_total', o ->> 'total'), '90.00|13.50|103.50', 'the owner posts it: net 90, tax 13.50, total 103.50 (inclusive basis)');
  -- an item with no tax: the line has none; a sent tax is not the item's
  perform tests.sinv_itax(r, 'bi', null);
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 40, jsonb_build_object('tax_id', v_tx)))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'tax_id', 'code', 'not_item_tax', 'tax_id', null)),
                 'an item without tax: any tax_id is refused, the item''s tax is null');
end $$;

-- ------------------------------------------------------------------ 26 overdue honours payments on account
create or replace function tests.test_sinv_26_overdue_on_account()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si26@x.test'); c uuid := tests.tr_k(r, 'company'); box uuid := tests.tr_k(r, 'box');
  v_p2 date := make_date(extract(year from tests.dd_today())::int - 2, 12, 20);
  v_s uuid; v_c2 uuid; v_c3 uuid; v_a uuid; v_b uuid; v_v uuid;
begin
  perform tests.dd_cover(c, v_p2 - 5);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s := (public.item_upsert(c, tests.inv_item('S1', tests.tr_k(r, 'piece'), '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  v_c2 := (public.customer_upsert(c, '{"name":"عميل ٢","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_c3 := (public.customer_upsert(c, '{"name":"عميل ٣","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  -- two old credit invoices of 100 and 50 (A older)
  v_a := (tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 100)), jsonb_build_array(tests.sinv_p('credit', 100)),
           jsonb_build_object('customer_id', v_c2, 'invoice_date', v_p2)))) ->> 'id')::uuid;
  v_b := (tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 50)), jsonb_build_array(tests.sinv_p('credit', 50)),
           jsonb_build_object('customer_id', v_c2, 'invoice_date', v_p2 + 5)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, true, 'two old invoices, nothing paid: overdue');
  -- 100 on account (no allocation) clears the OLDEST invoice (A, 100): B (50) is still owed and overdue
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c2, 'amount', 100));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, true, '100 on account clears the oldest invoice only: the second (50) is still overdue');
  return next is((private.check_credit(c, v_c2, 0) ->> 'balance')::numeric, 50::numeric, '... the balance is 50');
  -- 30 more: 20 still owed
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c2, 'amount', 30));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, true, '30 more on account: 20 of the second invoice is still owed');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c2, 'amount', 20));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c2, 0) ->> 'overdue')::boolean, false, 'the last 20 on account: nothing is owed, not overdue');
  -- explicit allocation plus a remainder on account on ONE receipt: 150 = 100 allocated to A + 50 on account (clears B); nothing is subtracted twice
  v_a := (tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 100)), jsonb_build_array(tests.sinv_p('credit', 100)),
           jsonb_build_object('customer_id', v_c3, 'invoice_date', v_p2)))) ->> 'id')::uuid;
  v_b := (tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 50)), jsonb_build_array(tests.sinv_p('credit', 50)),
           jsonb_build_object('customer_id', v_c3, 'invoice_date', v_p2 + 5)))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c3, 'amount', 120,
           'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_a, 'amount', 100))));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c3, 0) ->> 'overdue')::boolean, true, '120 received, 100 allocated to A: 20 on account leaves 30 of B owed: overdue');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c3, 'amount', 30));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c3, 0) ->> 'overdue')::boolean, false, 'the payments on account total 50 = B: not overdue');
  return next is((select paid_amount::text || '|' || balance_due::text from public.sales_invoices where id = v_b), '0.00|50.00', 'paid_amount / balance_due are frozen at post (receipts never change them)');
end $$;

-- ------------------------------------------------------------------ 27 PRICE_RATE_CHANGED, a malformed rounding step, carton line, change against the dollar tender
create or replace function tests.test_sinv_27_rate_step_carton_change()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si27@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  v_id uuid; v_id2 uuid; o jsonb; e jsonb; v_ct uuid;
begin
  -- a non-numeric rounding step does not break a save: the default step (round to 2 decimals) is used
  perform tests.as_postgres();
  update public.items set price_currency = 'USD' where id = a;
  update public.companies set settings = settings || '{"price_rounding_step": "abc"}'::jsonb where id = c;
  perform tests.sinv_price(r, 'a', 10);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2651);
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 26510))));
  return next is((o -> 'lines' -> 0 ->> 'list_price')::numeric, 26510::numeric, 'a string step is ignored: 10 x 2,651 = 26,510 (no step)');
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"price_rounding_step": 50}'::jsonb where id = c;
  -- the draft is saved at 2,651; the rate then changes: posting warns (never refuses) and the saved price stands
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 26500)), jsonb_build_array(tests.sinv_p('cash', 26500))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  o := tests.sinv_post(r, 'user', v_id);
  return next is(o -> 'warnings', '[{"code":"PRICE_RATE_CHANGED","detail":{"saved_rate":2651.00000000,"current_rate":2700.00000000}}]'::jsonb,
                 'PRICE_RATE_CHANGED {saved_rate, current_rate} when the rate moved between save and post');
  return next is((o ->> 'total')::numeric, 26500::numeric, '... the saved price stands');
  -- no warning when the rate is the one the prices were resolved at
  v_id2 := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 27000)), jsonb_build_array(tests.sinv_p('cash', 27000))));
  o := tests.sinv_post(r, 'user', v_id2);
  return next is(o -> 'warnings', '[]'::jsonb, 'same rate at save and post: no warning');
  -- a carton line against a base-unit list price: the price is resolved per unit (the carton has none: any price needs the override)
  perform tests.sinv_price(r, 'bi', 40);
  perform tests.as_postgres();
  v_ct := (select id from public.item_units where company_id = c and item_id = bi and factor = 12);
  perform tests.sinv_role(r, 'pos.price.override', false);
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 480, jsonb_build_object('item_unit_id', v_ct)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"not_list_price","list_price":null}]'::jsonb, 'a carton has no list price of its own (the base-unit price 40 is not used): not_list_price');
  perform tests.as_postgres();
  insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price)
  select c, (select l.id from public.price_lists l where l.company_id = c and l.is_default), bi, v_ct, 480;
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 480, jsonb_build_object('item_unit_id', v_ct)))));
  return next is(concat_ws('|', (o -> 'lines' -> 0 ->> 'list_price')::numeric, (o -> 'lines' -> 0 ->> 'base_qty')::numeric), '480.0000|24.000000', 'with a carton price of 480: list price 480, 2 cartons = 24 pieces');
  -- the change may never be as much as the dollar tender: a coarse step on a tiny remainder (total 100, USD 1 = 2,650; step 1,000 would give change 3,000)
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"price_rounding_step": 1000}'::jsonb where id = c;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2650);
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 100)), jsonb_build_array(tests.sinv_p('cash_usd', 1)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"overtender"}]'::jsonb, 'change (3,000) >= the dollar tender (2,650): overtender');
  -- dollars with change beside a bank payment: bank 10,000 + USD 6 (15,900) for 25,000 -> change 900 out of the SDG cash box
  perform tests.as_postgres();
  update public.companies set settings = settings - 'price_rounding_step' where id = c;
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(bi, 1, 25000)), jsonb_build_array(tests.sinv_p('bank', 10000), tests.sinv_p('cash_usd', 6)));
  return next is(concat_ws('|', o ->> 'status', o ->> 'change_amount'), 'posted|900.00', 'bank 10,000 + USD 6 for 25,000: posted with change 900');
  return next ok(tests.sinv_balanced((o ->> 'journal_entry_id')::uuid), '... and the entry balances');
end $$;

-- ------------------------------------------------------------------ 28 discounts booked to the discount account (O34)
create or replace function tests.test_sinv_28_discount_account()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si28@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  v_tx uuid; v_ti uuid; o jsonb; v_e uuid; v_id uuid; v_inc jsonb; v_row jsonb; v_before jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة 15","rate":15,"is_inclusive":false}'::jsonb) ->> 'id')::uuid;
  v_ti := (public.tax_upsert(c, '{"name_ar":"ضريبة شاملة","rate":15,"is_inclusive":true}'::jsonb) ->> 'id')::uuid;
  perform tests.sinv_price(r, 'a', 25);
  perform tests.sinv_price(r, 'bi', 115);
  perform tests.sinv_itax(r, 'a', v_tx);
  perform tests.sinv_itax(r, 'bi', v_ti);
  -- exclusive: 4 x 25 = 100, line discount 10, invoice discount 10: net 80, tax 12, total 92. Cr sales 100 (gross), Dr discounts 20.
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25, '{"discount":10}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 92)), '{"discount":10}'::jsonb));
  o := tests.sinv_post(r, 'user', v_id);
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is((o ->> 'total')::numeric, 92::numeric, 'total 92 as before');
  return next is(tests.sinv_leg(v_e, 'sales'), 'C:100', 'Cr sales = the gross net of tax: 100');
  return next is(tests.sinv_leg(v_e, 'sales_discount'), 'D:20', 'Dr sales_discount (4122) = the discounts: 20');
  return next is(tests.sinv_leg(v_e, 'tax_output'), 'C:12', 'tax unchanged: 12');
  return next ok(tests.sinv_balanced(v_e), 'the entry balances');
  perform tests.as_postgres();
  return next is((select a.code from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.entry_id = v_e and a.system_key = 'sales_discount'), '4122', 'the discount leg sits on account 4122');
  -- the income statement: revenue 100, discounts 20, net revenue 80 (the same net as before)
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inc := public.report_income_statement(c, '{}'::jsonb);
  return next is((v_inc -> 'totals' ->> 'revenue')::numeric, 80::numeric, 'report_income_statement: revenue is 80 net of the discounts');
  v_row := (select x from jsonb_array_elements(v_inc -> 'rows') x where x ->> 'code' = '4122');
  return next ok(v_row is not null and (v_row ->> 'debit')::numeric = 20, 'the statement shows the 4122 line with 20 of discounts');
  -- cancel reverses both legs
  perform tests.sinv_cancel(r, 'user', v_id);
  return next is(concat_ws('|', tests.sinv_key_net(c, 'sales'), tests.sinv_key_net(c, 'sales_discount')), '0.0000|0.0000', 'cancel: sales and the discount account are back to zero');
  -- inclusive: 2 x 115 = 230, line discount 23: total 207; net 180, tax 27; Cr sales 200 (230 / 1.15), Dr discounts 20
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(bi, 2, 115, '{"discount":23}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 207)));
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is(concat_ws('|', tests.sinv_leg(v_e, 'sales'), tests.sinv_leg(v_e, 'sales_discount'), tests.sinv_leg(v_e, 'tax_output')), 'C:200|D:20|C:27',
                 'tax-inclusive line: Cr sales 200, Dr discounts 20, tax 27');
  return next ok(tests.sinv_balanced(v_e), '... balanced');
  -- a price lowered by override is no booked discount: revenue at the price charged, no discount leg
  perform tests.sinv_itax(r, 'a', null);
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 20)), jsonb_build_array(tests.sinv_p('cash', 40)));
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is(concat_ws('|', tests.sinv_leg(v_e, 'sales'), tests.sinv_leg(v_e, 'sales_discount')), 'C:40', 'an override price (20 against 25): Cr sales 40, no discount leg');
  -- no discount, no leg
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25)));
  return next is(tests.sinv_leg((o ->> 'journal_entry_id')::uuid, 'sales_discount'), null, 'zero discount: no discount leg');
  -- an unmapped discount account refuses cleanly
  perform tests.as_postgres();
  delete from public.account_mappings where company_id = c and key = 'sales_discount';
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25, '{"discount":5}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 20))));
  return next is(tests.sinv_perr(r, 'user', v_id) -> 'detail' -> 'errors', '[{"field":"account_mapping","code":"missing","key":"sales_discount"}]'::jsonb, 'no sales_discount mapping: VALIDATION_FAILED account_mapping/missing');
end $$;

-- ------------------------------------------------------------------ 29 the limit binds callers without sales.discount.approve (O35)
create or replace function tests.test_sinv_29_discount_limit_binds()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si29@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); main uuid := tests.tr_k(r, 'main');
  v_id uuid; o jsonb; e jsonb; v_tok text; v_tokid uuid;
begin
  perform tests.sinv_price(r, 'a', 100);
  perform tests.as_postgres();
  update public.branches set settings = settings - 'max_discount_pct' where id = main;      -- no setting: the limit is 0
  -- a caller without the approval permission: 5% needs approval
  perform tests.sinv_role(r, 'sales.discount.approve', false);
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100, '{"discount":5}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 95))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(concat_ws('|', e ->> 'code', e -> 'detail' ->> 'max_discount_pct'), 'APPROVAL_REQUIRED|0', 'no setting = limit 0: 5% needs approval from a caller without sales.discount.approve');
  -- with a token from a holder (the owner) it posts, approved_by = the approver
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  o := tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('token', v_tok));
  v_tokid := v_id;
  return next is(o ->> 'approved_by', (r ->> 'owner_m'), 'with the owner''s token: posted, approved_by = the owner');
  -- a holder (as seeded: owner and branch manager) posts his own invoice with any discount, approved_by = himself, the audit says self_approved
  perform tests.sinv_role(r, 'sales.discount.approve', true);
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100, '{"discount":5}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 95))));
  o := tests.sinv_post(r, 'mgr_u', v_id);
  return next is(o ->> 'approved_by', (r ->> 'mgr_m'), 'a branch manager holding the permission posts without a token: approved_by = himself');
  perform tests.as_postgres();
  return next is((select (new_data ->> 'self_approved_discount') || '|' || (new_data ->> 'self_approved_credit') from audit.log where record_id = v_id and action = 'sales_invoice_post'),
                  'true|false', 'the audit entry says self_approved_discount true, self_approved_credit false (explicit per kind)');
  return next is((select (new_data ->> 'self_approved_discount') from audit.log where record_id = v_tokid and action = 'sales_invoice_post'), 'false', 'a posting approved by a token: self_approved_discount false');
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100, '{"discount":30}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 70))));
  o := tests.sinv_post(r, 'user', v_id);
  return next is(o ->> 'approved_by', (r ->> 'owner_m'), 'the owner posts a 30% discount himself: approved_by = the owner');
  return next ok(not exists (select 1 from public.role_permissions g where g.role_code = 'cashier' and g.permission = 'sales.discount.approve'), 'a cashier does not hold sales.discount.approve by default');
end $$;

-- ------------------------------------------------------------------ 30 payments on account settle the oldest debits of ANY kind (I-5)
create or replace function tests.test_sinv_30_overdue_single_list()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si30@x.test'); c uuid := tests.tr_k(r, 'company'); box uuid := tests.tr_k(r, 'box'); main uuid := tests.tr_k(r, 'main');
  v_old date := make_date(extract(year from tests.dd_today())::int - 2, 12, 20);
  v_s uuid; v_a uuid; v_b uuid; v_c uuid; v_d uuid; v_e uuid; v_inv uuid;
begin
  perform tests.dd_cover(c, v_old - 5);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s := (public.item_upsert(c, tests.inv_item('S1', tests.tr_k(r, 'piece'), '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  v_a := (public.customer_upsert(c, '{"name":"أ","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_b := (public.customer_upsert(c, '{"name":"ب","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_c := (public.customer_upsert(c, '{"name":"ج","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_d := (public.customer_upsert(c, '{"name":"د","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_e := (public.customer_upsert(c, '{"name":"هـ","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  -- the reviewer's example: an old opening debit 100, a receipt of 100 on account, a credit invoice of 100 today: nothing is overdue
  perform tests.sal_post(c, main, v_a, v_old, 100);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_a, 'amount', 100));
  perform tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 100)), jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', v_a))));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_a, 0) ->> 'overdue')::boolean, false, 'old opening 100 + receipt 100 on account + invoice 100 today: the receipt cleared the OLDEST debit, not overdue');
  -- opening 100 old + receipt 60: 40 of the old debt is unpaid
  perform tests.sal_post(c, main, v_b, v_old, 100);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_b, 'amount', 60));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_b, 0) ->> 'overdue')::boolean, true, 'opening 100 old, 60 received: 40 of an old debit is unpaid: overdue');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_b, 'amount', 40));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_b, 0) ->> 'overdue')::boolean, false, '... the last 40: not overdue');
  -- an invoice explicitly allocated while an older opening debit stays unpaid: overdue
  perform tests.sal_post(c, main, v_c, v_old, 100);
  v_inv := (tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(v_s, 1, 100)), jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', v_c)))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_c, 'amount', 100,
           'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_inv, 'amount', 100))));
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_c, 0) ->> 'overdue')::boolean, true, 'the receipt was allocated to the new invoice: the old opening debit is still unpaid: overdue');
  -- a refund to the customer (a payment voucher with the customer as the party) is a debit of the same list; a non-voucher credit is a credit
  perform tests.sal_post(c, main, v_d, v_old, 100);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_d, 'amount', 100));
  perform tests.vc_post(c, jsonb_build_object('type', 'payment', 'cash_account_id', box, 'party_type', 'customer', 'party_id', v_d, 'amount', 100));
  perform tests.as_postgres();
  return next is(((private.check_credit(c, v_d, 0) ->> 'balance')::numeric, (private.check_credit(c, v_d, 0) ->> 'overdue')::boolean)::text, '(100.0000,f)',
                 'old debt 100 paid, then refunded 100: the refund is a new debit (balance 100), recent, so not overdue');
  perform tests.sal_post(c, main, v_e, v_old, 100);
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_e, 0) ->> 'overdue')::boolean, true, 'an old manual debit alone: overdue');
  perform tests.sal_post(c, main, v_e, tests.dd_today(), -100);
  perform tests.as_postgres();
  return next is((private.check_credit(c, v_e, 0) ->> 'overdue')::boolean, false, 'a non-voucher credit (a manual entry) clears the oldest debit too: not overdue');
end $$;

-- ------------------------------------------------------------------ 31 a stopped customer list, a stopped item tax
create or replace function tests.test_sinv_31_inactive_list_and_item_tax()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si31@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc'); main uuid := tests.tr_k(r, 'main');
  v_def uuid; v_w uuid; v_tx uuid; v_id uuid; o jsonb; e jsonb;
begin
  perform tests.sinv_price(r, 'a', 25);
  perform tests.as_postgres();
  v_def := (select id from public.price_lists where company_id = c and is_default);
  insert into public.price_lists (company_id, name_ar) values (c, 'قائمة موقوفة') returning id into v_w;
  update public.customers set price_list_id = v_w where id = cc;
  update public.price_lists set is_active = false where id = v_w;
  -- the customer's list is stopped: the company default list is used and the response says so
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('customer_id', cc)));
  return next is(concat_ws('|', o ->> 'price_list_id', o -> 'warnings' -> 0 ->> 'code', o -> 'warnings' -> 0 -> 'detail' ->> 'price_list_id'), v_def::text || '|CUSTOMER_LIST_INACTIVE|' || v_w::text,
                 'a stopped customer list: fall back to the company default list + warning CUSTOMER_LIST_INACTIVE {price_list_id}');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.sales_quote_save(c, jsonb_build_object('branch_id', main, 'customer_id', cc, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25))));
  return next is(concat_ws('|', o ->> 'price_list_id', o -> 'warnings' -> 0 ->> 'code'), v_def::text || '|CUSTOMER_LIST_INACTIVE', 'a quote: the same');
  -- an item whose tax was stopped after the draft was saved: post refuses with item_tax_inactive {line, field, code, tax_id}
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة","rate":10,"is_inclusive":false}'::jsonb) ->> 'id')::uuid;
  perform tests.sinv_itax(r, 'a', v_tx);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 27.5))));
  perform public.tax_upsert(c, jsonb_build_object('id', v_tx, 'is_active', false));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', v_tx)), 'post: item_tax_inactive {line, field, code, tax_id}');
end $$;
