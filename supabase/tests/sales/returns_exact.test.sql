-- T004 Task 3, fix round 1: the arithmetic of partial returns pinned to exact figures (O34), the cost of units sold on negative stock (S23), per-batch splits,
-- a back-dated return against a posted count. Helpers from returns.test.sql (tests.sret_*) and invoices*.test.sql (tests.sinv_*).

-- ------------------------------------------------------------------ helpers
-- an invoice of the owner with the given lines, paid in full by one method (the total is read from a first save without payments); returns its id
create or replace function tests.sret_sell(r jsonb, p_lines jsonb, p_method text, p_extra jsonb default '{}'::jsonb, p_cur text default 'SDG')
returns uuid language plpgsql as $$
declare v_id uuid; v_t numeric;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, p_lines, null, p_extra));
  perform tests.as_postgres();
  v_t := (select total from public.sales_invoices where id = v_id);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, p_lines, jsonb_build_array(tests.sinv_p(p_method, v_t, jsonb_build_object('currency', p_cur))), p_extra || jsonb_build_object('id', v_id)));
  perform tests.sinv_post(r, 'user', v_id);
  return v_id;
end $$;

-- a return of the given lines paid by one method for exactly its total (read from the sum_mismatch of a first try)
create or replace function tests.sret_go(r jsonb, p_inv uuid, p_lines jsonb, p_method text default 'credit', p_cur text default 'SDG', p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare e jsonb;
begin
  e := tests.sret_err(r, 'user', tests.sret_pl(p_inv, p_lines, jsonb_build_array(tests.sinv_p(p_method, 0.01, jsonb_build_object('currency', p_cur))), p_extra));
  return tests.sret_post(r, 'user', tests.sret_pl(p_inv, p_lines, jsonb_build_array(tests.sinv_p(p_method, (e -> 'detail' -> 'errors' -> 0 ->> 'total')::numeric, jsonb_build_object('currency', p_cur))), p_extra));
end $$;

-- the revenue legs of an invoice (p_ret false) or of all the returns of it (p_ret true), as 'g:<gross> d:<discount> t:<tax> a:<receivable>' (base amounts)
create or replace function tests.sret_figs(p_company uuid, p_inv uuid, p_ret boolean)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select 'g:' || trim_scale(coalesce(sum(case when not p_ret and a.system_key = 'sales' then l.credit when p_ret and a.system_key = 'sales_returns' then l.debit else 0 end), 0))
               || ' d:' || trim_scale(coalesce(sum(case when not p_ret and a.system_key = 'sales_discount' then l.debit when p_ret and a.system_key = 'sales_discount' then l.credit else 0 end), 0))
               || ' t:' || trim_scale(coalesce(sum(case when not p_ret and a.system_key = 'tax_output' then l.credit when p_ret and a.system_key = 'tax_output' then l.debit else 0 end), 0))
               || ' a:' || trim_scale(coalesce(sum(case when not p_ret and a.system_key = 'ar' then l.debit when p_ret and a.system_key = 'ar' then l.credit else 0 end), 0))
            from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
            join public.journal_entries e on e.id = l.entry_id
           where e.company_id = p_company and a.system_key in ('sales', 'sales_returns', 'sales_discount', 'tax_output', 'ar')
             and ((not p_ret and e.source_type = 'sales_invoice' and e.source_id = p_inv)
               or (p_ret and e.source_type = 'sales_return' and e.source_id in (select x.id from public.sales_returns x where x.original_invoice_id = p_inv))));
end $$;

-- ------------------------------------------------------------------ 10 O34 exact: line discounts + an invoice discount, an exclusive-tax line and an untaxed one
create or replace function tests.test_sret_10_exact_partials_exclusive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); b uuid := tests.tr_k(r, 'bi'); cc uuid := tests.tr_k(r, 'cc'); v_tx uuid;
  inv uuid; la uuid; lb uuid; o jsonb; v_inc jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة 15","rate":15,"is_inclusive":false}'::jsonb) ->> 'id')::uuid;
  perform tests.sinv_itax(r, 'a', v_tx);
  inv := tests.sret_sell(r, jsonb_build_array(tests.sinv_l(a, 7, 10, '{"discount":1}'::jsonb), tests.sinv_l(b, 3, 20)), 'credit', jsonb_build_object('customer_id', cc, 'discount', 8));
  la := tests.sret_lid(inv, 1); lb := tests.sret_lid(inv, 2);
  perform tests.as_postgres();
  return next is(tests.sret_figs(c, inv, false), 'g:130 d:9 t:9.71 a:130.71', 'the sale: gross 130 (70 + 60), discounts 1 + 8 (line 5.28 + 3.72 with the shares 4.28 / 3.72), tax 9.71, receivable 130.71');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(la, 2), tests.sret_l(lb, 1)));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:40.02 sales_discount:C:2.75 sales_returns:D:40 tax_output:D:2.77', 'return 1: 2 of the 7 and 1 of the 3');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(la, 2)));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:21.27 sales_discount:C:1.51 sales_returns:D:20 tax_output:D:2.78', 'return 2: 2 more of the 7 (cumulative 4/7)');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(la, 3), tests.sret_l(lb, 2)));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:69.42 sales_discount:C:4.74 sales_returns:D:70 tax_output:D:4.16', 'return 3: everything left: the remainder');
  return next is(tests.sret_figs(c, inv, true), tests.sret_figs(c, inv, false), 'the three returns together equal the invoice''s revenue, discount, tax and receivable legs exactly');
  return next is((select coalesce(sum(r2.gross), 0)::text || ':' || coalesce(sum(r2.net), 0) || ':' || coalesce(sum(r2.tax_amount), 0) from public.sales_return_lines r2 where r2.original_line_id in (la, lb)),
                 (select sum(l.gross)::text || ':' || sum(l.net) || ':' || sum(l.tax_amount) from public.sales_invoice_lines l where l.invoice_id = inv), 'and so do the stored return lines');
  return next is(tests.sinv_party_balance(c, cc), 0::numeric, 'the customer owes nothing');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inc := public.report_income_statement(c, '{}'::jsonb);
  return next is((v_inc -> 'totals' ->> 'revenue')::numeric, 0::numeric, 'the income statement after the full return: revenue, returns and discounts net to zero');
  return next is((v_inc -> 'totals' ->> 'expense')::numeric, 0::numeric, '... and the cost of goods sold is back too');
end $$;

-- ------------------------------------------------------------------ 11 O34 exact: a tax-INCLUSIVE line and an untaxed one, line discount and an invoice discount
create or replace function tests.test_sret_11_exact_partials_inclusive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); b uuid := tests.tr_k(r, 'bi'); cc uuid := tests.tr_k(r, 'cc'); v_tx uuid;
  inv uuid; lb uuid; la uuid; o jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة شاملة 15","rate":15,"is_inclusive":true}'::jsonb) ->> 'id')::uuid;
  perform tests.sinv_itax(r, 'bi', v_tx);
  inv := tests.sret_sell(r, jsonb_build_array(tests.sinv_l(b, 3, 11.5, '{"discount":1.5}'::jsonb), tests.sinv_l(a, 4, 10)), 'credit', jsonb_build_object('customer_id', cc, 'discount', 3));
  lb := tests.sret_lid(inv, 1); la := tests.sret_lid(inv, 2);
  perform tests.as_postgres();
  return next is(tests.sret_figs(c, inv, false), 'g:70 d:4.13 t:4.13 a:70', 'the sale: gross 70 (30 net of the inclusive tax + 40), discounts 4.13 (shares 1.36 / 1.64), tax 4.13, receivable 70');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(lb, 1), tests.sret_l(la, 1)));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:20.14 sales_discount:C:1.24 sales_returns:D:20 tax_output:D:1.38', 'return 1: 1 of the 3 (inclusive) and 1 of the 4');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(lb, 1)));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:10.54 sales_discount:C:0.83 sales_returns:D:10 tax_output:D:1.37', 'return 2: 1 more of the inclusive line');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(lb, 1), tests.sret_l(la, 3)));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:39.32 sales_discount:C:2.06 sales_returns:D:40 tax_output:D:1.38', 'return 3: the rest takes the remainder');
  return next is(tests.sret_figs(c, inv, true), tests.sret_figs(c, inv, false), 'the returns equal the invoice''s revenue, discount, tax and receivable legs exactly');
  return next is((select sum(r2.line_total)::text from public.sales_return_lines r2 where r2.original_line_id in (la, lb)),
                 (select sum(l.line_total)::text from public.sales_invoice_lines l where l.invoice_id = inv), 'the line totals add up to the invoice''s');
  return next is(tests.sinv_party_balance(c, cc), 0::numeric, 'the customer owes nothing');
end $$;

-- ------------------------------------------------------------------ 12 USD at a fractional rate: the base residual
create or replace function tests.test_sret_12_usd_fractional_rate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr12@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cu uuid := tests.tr_k(r, 'cu'); inv uuid; ln uuid; o jsonb; v_e uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700.125);
  inv := tests.sret_sell(r, jsonb_build_array(tests.sinv_l(a, 3, 3.34)), 'credit', jsonb_build_object('customer_id', cu), 'USD');       -- 10.02 USD
  ln := tests.sret_lid(inv);
  perform tests.as_postgres();
  return next is(tests.stk_key_balance(c, 'ar'), 27055.25::numeric, 'the sale: the receivable is round(10.02 x 2,700.125) = 27,055.25');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 1)), 'credit', 'USD');
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is((o ->> 'exchange_rate')::numeric, 2700.125::numeric, 'returned at the invoice''s own rate');
  return next is(tests.sinv_lines(v_e), 'ar:C:9018.42 sales_returns:D:9018.42', 'return 1: 3.34 USD = 9,018.42');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 1)), 'credit', 'USD');
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:9018.42 sales_returns:D:9018.42', 'return 2: 3.34 USD = 9,018.42 again (cumulative 6.68 = 18,036.84)');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 1)), 'credit', 'USD');
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:9018.42 sales_returns:D:9018.42', 'return 3: 9,018.42 again (the cent stays where the conversion rounds it)');
  return next is(tests.stk_key_balance(c, 'ar'), -0.01::numeric, 'the receivable in base: 27,055.25 - 3 x 9,018.42 = -0.01 (the conversion rounds each return alone)');
  return next is(tests.stk_key_balance(c, 'ar'), tests.sinv_party_balance(c, cu), 'N-3: the control account ar equals the sum of the party lines in base (no party-less correction line)');
  return next is((select (private.check_credit(c, cu, 0) ->> 'balance')::numeric), 0::numeric, 'the customer''s USD balance is exactly 0');
  return next is(tests.stk_key_balance(c, 'sales_returns') + tests.stk_key_balance(c, 'sales'), 0.01::numeric, 'the same cent on the returns account (3 x 9,018.42 against the sale''s 27,055.25)');
  return next is(tests.stk_key_balance(c, 'rounding'), 0::numeric, 'and nothing on the rounding account: every entry balances without it');
end $$;

-- ------------------------------------------------------------------ 13 S25: units sold on negative stock come back at the cost of the receipts that covered them
-- a new stock item (no stock) and a receipt of it into W; V = the item's stock value, A its average
create or replace function tests.sret_ni(r jsonb, p_code text)
returns uuid language plpgsql as $$
begin return tests.stk_item(tests.tr_k(r, 'company'), tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), p_code); end $$;
create or replace function tests.sret_rcv(r jsonb, p_item uuid, p_q numeric, p_cost numeric)
returns void language plpgsql as $$
begin perform tests.stk_doc(tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), p_item, p_q, p_cost); end $$;
create or replace function tests.sret_va(p_company uuid, p_item uuid)
returns text language plpgsql as $$
begin perform tests.as_postgres(); return (select stock_value_base::text || ':' || trim_scale(avg_cost_base) from public.item_costs where company_id = p_company and item_id = p_item); end $$;
create or replace function tests.sret_inv_ok(p_company uuid)
returns boolean language plpgsql as $$
begin perform tests.as_postgres(); return tests.stk_key_balance(p_company, 'inventory') = (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = p_company); end $$;

create or replace function tests.test_sret_13_negative_stock_exact_cover()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr13@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; j uuid; inv uuid; ln uuid; o jsonb; v_cogs0 numeric;
begin
  -- shape 1: 10 sold at zero stock (booked 0), then a receipt of exactly 10 at 20: the average stays 0, but the engine charged 200 to cost of goods sold
  i := tests.sret_ni(r, 'N1');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.sret_rcv(r, i, 10, 20);
  return next is(tests.sret_va(c, i), '0.00:0', 'shape 1 before the return: Q 0, value 0, average 0');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 200::numeric, '... the receipt charged 200 to cost of goods sold');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 4)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 80::numeric, 'return 4: 4 x 20 = 80 (the cost of the receipt that covered them), not the 0 the sale booked');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 120::numeric, 'cost of goods sold ends at 120 for the 6 kept');
  return next is(tests.sret_va(c, i), '80.00:20', 'value 80, average 20 as the engine has it (4 pieces back at 20)');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
  -- shape 2: 10 sold at zero stock, a receipt of 20 at 20 (covers 10), then 10 at 30: the average is 25 but the sale cost 200
  j := tests.sret_ni(r, 'N2');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(j, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.sret_rcv(r, j, 20, 20);
  perform tests.sret_rcv(r, j, 10, 30);
  return next is(tests.sret_va(c, j), '500.00:25', 'shape 2 before the return: Q 20, value 500, average 25');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 200::numeric, 'the full return books 200 (what the sale ended up costing), not 250 (the average)');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero for the fully returned sale');
  return next is(tests.sret_va(c, j), '700.00:23.3333333333', 'value 700 for 30 pieces: the average as the engine has it');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

create or replace function tests.test_sret_16_negative_stock_other_shapes()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr16@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; inv uuid; ln uuid; inv2 uuid; ln2 uuid; o jsonb; v_cogs0 numeric;
begin
  -- shape 3 and a sale partly above, partly below zero: 10 in stock at 10; A sells 4 (from stock, 40); B sells 10 (6 from stock at 10, 4 below zero booked at 10);
  -- a receipt of 4 at 20 refills B's deficit only (cost difference 40)
  i := tests.sret_ni(r, 'N3');
  perform tests.sret_rcv(r, i, 10, 10);
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 4, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  inv2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln2 := tests.sret_lid(inv2);
  perform tests.sret_rcv(r, i, 4, 20);
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 180::numeric, 'before the returns: cost of goods sold 40 (A) + 100 (B) + 40 (the refilled 4 cost 20, not 10)');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 4)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 40::numeric, 'shape 3: the sale made from stock keeps its booked cost although a later receipt had a cost difference');
  o := tests.sret_go(r, inv2, jsonb_build_array(tests.sret_l(ln2, 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 140::numeric, 'the sale partly below zero: 6 x 10 from stock + 4 x 20 refilled = 140');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero after both returns');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
  -- a deficit refilled by two receipts at different costs: 10 sold at zero stock; 4 at 20 then 6 at 30 arrive
  i := tests.sret_ni(r, 'N4');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.sret_rcv(r, i, 4, 20);
  perform tests.sret_rcv(r, i, 6, 30);
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 260::numeric, 'two receipts at different costs: 4 x 20 + 6 x 30 = 260 for the whole sale');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero');
  return next is(tests.sret_va(c, i), '260.00:26', '10 pieces worth 260: average 26');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
  -- a deficit not refilled yet: 10 sold at zero stock; only 4 at 20 arrived
  i := tests.sret_ni(r, 'N5');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.sret_rcv(r, i, 4, 20);
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 80::numeric, 'a part still open: the 4 refilled cost 20 each, the 6 not refilled keep the booked 0: 80');
  -- (h) the return takes the 6 UNREFILLED units first (booked cost 0), then the 4 refilled ones at 20: the 6 returned first refill the open deficit at their own cost (0),
  -- the engine charges nothing, and the 4 pieces left are worth what the receipt cost: 80, average 20
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero: nothing is charged for the returned units that refill the open deficit');
  return next is(tests.sret_va(c, i), '80.00:20', 'the 4 pieces on hand are worth 80, average 20 (the 6 unrefilled came back at the booked 0 into the deficit, the 4 refilled at 20)');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 14 M-2: a line sold from several batches: the caller's split, capped per batch
create or replace function tests.test_sret_14_batch_split()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr14@x.test'); c uuid := tests.tr_k(r, 'company'); t jsonb := tests.sinv_tracked(r); i uuid := (t ->> 'item')::uuid; b1 uuid := (t ->> 'b1')::uuid; b2 uuid := (t ->> 'b2')::uuid;
  v_b3 uuid; inv uuid; ln uuid; o jsonb; e jsonb;
begin
  v_b3 := tests.stk_batch(c, i, 'LOT-3', tests.dd_today() + 120);
  -- 8 sold: 5 from LOT-1 (cost 10), 3 from LOT-2 (cost 12)
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 8, 30))) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 4, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', b2, 'qty', 4))))), jsonb_build_array(tests.sinv_p('cash', 120))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'batches', 'code', 'exceeds_returnable', 'batch_id', b2, 'sold', 3, 'returned', 0, 'returnable', 3)),
                 'more into LOT-2 than was sold from it: batches/exceeds_returnable {batch_id, sold, returned, returnable}');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 4, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', b2, 'qty', 3))))), jsonb_build_array(tests.sinv_p('cash', 120))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batches","code":"sum_mismatch","qty":4}]'::jsonb, 'a split that does not add up to the quantity: batches/sum_mismatch');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', v_b3, 'qty', 1))))), jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batches","code":"not_original"}]'::jsonb, 'a batch the line was not sold from: batches/not_original');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, jsonb_build_object('batch_id', b1, 'batches', jsonb_build_array(jsonb_build_object('batch_id', b1, 'qty', 1))))), jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batches","code":"conflict"}]'::jsonb, 'batch_id and batches together: conflict');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', b1, 'qty', 1), jsonb_build_object('batch_id', b1, 'qty', 1))))), jsonb_build_array(tests.sinv_p('cash', 60))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batches","code":"duplicate"}]'::jsonb, 'a batch named twice: duplicate');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, '{"batches":[1]}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batches","code":"invalid"}]'::jsonb, 'a batches element that is not an object: invalid (no raw error)');
  -- 4 back as 3 into LOT-2 and 1 into LOT-1 (the caller's split, not FEFO order)
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 4, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', b2, 'qty', 3), jsonb_build_object('batch_id', b1, 'qty', 1))))), jsonb_build_array(tests.sinv_p('cash', 120))));
  return next is((select jsonb_agg(x order by x ->> 'batch_id' collate "C") from jsonb_array_elements(o -> 'batches') x), (select jsonb_agg(x order by x ->> 'batch_id' collate "C") from jsonb_array_elements(jsonb_build_array(
                   jsonb_build_object('line_no', 1, 'batch_id', b1, 'base_qty', 1), jsonb_build_object('line_no', 1, 'batch_id', b2, 'base_qty', 3))) x), 'the split is honoured: 3 into LOT-2, 1 into LOT-1');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 45.33::numeric, 'at the cost the sale booked for them (the average 11.3333: 34 for all of LOT-2''s 3, 11.33 for 1 of LOT-1''s 5)');
  return next is(tests.sinv_bal(c, i, b2), 10::numeric, 'LOT-2 is whole again (10 - 3 + 3)');
  -- LOT-2 is fully returned: naming it again is refused; without naming, the rest goes to the batch that still has something to take (never over a batch's own sale)
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', b2, 'qty', 1))))), jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'batches', 'code', 'exceeds_returnable', 'batch_id', b2, 'sold', 3, 'returned', 3, 'returnable', 0)),
                 'LOT-2 already came back whole: exceeds_returnable {returned 3, returnable 0}');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 4)), jsonb_build_array(tests.sinv_p('cash', 120))));
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b1, 'base_qty', 4)), 'unnamed: the remaining 4 go to LOT-1, capped at what it sold');
  return next is(tests.sinv_bal(c, i, b1), 5::numeric, 'LOT-1 is whole again');
end $$;

-- ------------------------------------------------------------------ 15 a back-dated return on or before a posted count of the item in the warehouse
create or replace function tests.test_sret_15_before_count()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr15@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_old date := tests.dd_od(); v_c date := tests.dd_pd(); inv uuid; ln uuid; k1 uuid; o jsonb; e jsonb;
begin
  perform tests.dd_cover(c, v_old - 5);
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 100)), jsonb_build_object('invoice_date', v_old)) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  k1 := tests.dd_count(r, 'w', '{}'::jsonb, jsonb_build_array(tests.cn_l(a, 90)), v_c);
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_c)));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'return_date', 'code', 'before_count', 'count_id', k1,
                   'count_number', (select number from public.stock_counts where id = k1), 'count_date', v_c)), 'on the day of a posted count: return_date/before_count {count_id, count_number, count_date}');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25)), jsonb_build_object('return_date', v_c + 1)));
  return next is(o ->> 'return_date', (v_c + 1)::text, 'the day after the count posts');
end $$;

-- ------------------------------------------------------------------ 17 the approval context of a return without an invoice binds the box the refund leaves from
create or replace function tests.test_sret_17_approval_binds_the_box()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr17@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); v_b2 uuid; e1 jsonb; e2 jsonb; p jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_b2 := (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', tests.tr_k(r, 'main'), 'name', 'خزينة ثانية')) ->> 'id')::uuid;
  perform tests.sinv_price(r, 'a', 25);
  perform tests.sinv_role(r, 'sales.return.approve', false);
  p := jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', w, 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)));
  e1 := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('payments', jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', tests.tr_k(r, 'box'))))));
  e2 := tests.sret_err(r, 'mgr_u', p || jsonb_build_object('payments', jsonb_build_array(tests.sinv_p('cash', 25, jsonb_build_object('cash_account_id', v_b2)))));
  return next is(e1 ->> 'code' || ':' || (e2 ->> 'code'), 'APPROVAL_REQUIRED:APPROVAL_REQUIRED', 'both need an approval');
  return next isnt(e1 -> 'detail' -> 'context' ->> 'reason', e2 -> 'detail' -> 'context' ->> 'reason', 'a token for the refund from one box does not cover the refund from another: the context differs');
end $$;

-- ------------------------------------------------------------------ 18 S27: below-zero sales of two invoices interleaved, refilled at 20 then 30
create or replace function tests.test_sret_18_interleaved_sales()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr18@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; p0 uuid; p1 uuid; p2 uuid; l1 uuid; l2 uuid; o jsonb; v_cogs0 numeric;
begin
  i := tests.sret_ni(r, 'N18');
  perform tests.sret_rcv(r, i, 10, 10);
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  p0 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;                      -- the stock goes to zero, average 10
  p1 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 4, 30))) ->> 'id')::uuid; l1 := tests.sret_lid(p1);   -- 4 below zero (booked 40)
  p2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 6, 30))) ->> 'id')::uuid; l2 := tests.sret_lid(p2);   -- 6 more below zero (booked 60)
  perform tests.sret_rcv(r, i, 4, 20);                                                                        -- refills the first invoice's 4
  perform tests.sret_rcv(r, i, 6, 30);                                                                        -- refills the second invoice's 6
  o := tests.sret_go(r, p2, jsonb_build_array(tests.sret_l(l2, 6)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 180::numeric, 'the second invoice''s 6 were refilled at 30: 180 (not 20)');
  o := tests.sret_go(r, p1, jsonb_build_array(tests.sret_l(l1, 4)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 80::numeric, 'the first invoice''s 4 were refilled at 20: 80');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 100::numeric, 'cost of goods sold: only the first invoice of 10 pieces at 10 is left');
  return next is(tests.sret_va(c, i), '260.00:26', '10 pieces worth 80 + 180');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 19 S27: a second return after a return into a negative balance
create or replace function tests.test_sret_19_second_return_after_negative_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr19@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; p0 uuid; s uuid; ln uuid; o jsonb; v_cogs0 numeric; v_k1 numeric; v_k2 numeric;
begin
  i := tests.sret_ni(r, 'N19');
  perform tests.sret_rcv(r, i, 10, 10);
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  p0 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(s);     -- 10 below zero, booked 100
  perform tests.sret_rcv(r, i, 4, 20);                                                                               -- 4 of them refilled at 20
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 5)), 'cash');                                          -- into the open deficit: from the 6 unrefilled
  v_k1 := tests.sret_cost(c, (o ->> 'id')::uuid);
  return next is(v_k1, 50::numeric, 'the first return of 5: the unrefilled units come back at the booked cost 10');
  perform tests.sret_rcv(r, i, 7, 30);                                                                               -- the quantity was -1: 1 more of the sale is refilled, at 30
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 5)), 'cash');
  v_k2 := tests.sret_cost(c, (o ->> 'id')::uuid);
  return next is(v_k2, 110::numeric, 'the second return of 5: 4 x 20 + 1 x 30 (the own first return is not a cover)');
  return next is(v_k1 + v_k2, 160::numeric, 'together 50 (5 x 10) + 110 = the whole sale: 5 x 10 + 4 x 20 + 1 x 30');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 100::numeric, 'cost of goods sold: the first sale of 10 at 10 is all that is left');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 20 S27: two half-returns = one full return
create or replace function tests.test_sret_20_two_halves_equal_one_full()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr20@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; j uuid; inv uuid; ln uuid; o jsonb; v_cogs0 numeric; v_ka numeric; v_kb numeric; v_va text; v_ca numeric;
begin
  -- a sale of 10 at zero stock with 4 refilled at 20: two returns of 5
  i := tests.sret_ni(r, 'N20A');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.sret_rcv(r, i, 4, 20);
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 5)), 'cash'); v_ka := tests.sret_cost(c, (o ->> 'id')::uuid);
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 5)), 'cash'); v_ka := v_ka + tests.sret_cost(c, (o ->> 'id')::uuid);
  v_va := tests.sret_va(c, i); v_ca := tests.stk_key_balance(c, 'cogs') - v_cogs0;
  -- the same sale returned at once
  j := tests.sret_ni(r, 'N20B');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(j, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(inv);
  perform tests.sret_rcv(r, j, 4, 20);
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 10)), 'cash'); v_kb := tests.sret_cost(c, (o ->> 'id')::uuid);
  return next is(v_ka, v_kb, 'the cost booked by two returns of 5 equals the cost booked by one return of 10');
  return next is(v_kb, 80::numeric, '... 80: the 6 unrefilled at the booked 0 and the 4 refilled at 20');
  return next is(v_va, tests.sret_va(c, j), 'the stock value and average are the same');
  return next is(v_ca, tests.stk_key_balance(c, 'cogs') - v_cogs0, 'and so is the cost of goods sold (zero)');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 21 S27 N-4 (known limitation, not fixed): pins today's figure
-- An outbound posted AFTER the returned sale while the company quantity is negative and its REVERSING inbound (here an auto-receive transfer between two warehouses of a
-- branch: out 5, in 5), both before the receipt that
-- refills the returned sale's deficit: the transfer-out adds 5 positions to the deficit queue and the transfer-in refills the oldest 5 (the sale's own), but the engine
-- does not record the covered quantity or a link between the two moves (stock_move_costs has neither), so the replay credits the transfer-in to the sale. The sale
-- is booked 100 + 100 (the receipt of 10 at 20 refills 10 positions) = 200 but the return books 150: COGS ends at +50 and the 10 pieces are valued 150, not 200.
-- The ledger invariants hold and the total cost is conserved. The exact fix (follow-up task): the engine records the covered quantity and a reversal link (TRD 03).
create or replace function tests.test_sret_21_n4_reversing_inbound_limitation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr21@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; s uuid; ln uuid; o jsonb; x uuid; v_cogs0 numeric;
begin
  i := tests.sret_ni(r, 'N21');
  perform tests.sret_rcv(r, i, 10, 10);
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30)));                                 -- the stock goes to zero, average 10
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(s);   -- 10 below zero, booked 100
  x := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(i, tests.tr_k(r, 'piece'), 5)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_send(c, x);                                                               -- out 5 (more deficit), in 5 (auto receive)
  perform tests.sret_rcv(r, i, 10, 20);                                                                   -- the receipt that refills
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 150::numeric, 'N-4 as it is today: the return books 150 (5 x 10 for the transfer-in + 5 x 20); the exact figure is 200');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 150::numeric, 'cost of goods sold ends at 100 (the first sale) + 50 too much (it would be 100 with the exact return cost)');
  return next is(tests.sret_va(c, i), '150.00:15', 'the 10 returned pieces are valued 150 (average 15) instead of 200');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 22 I-1: one return of two lines of the same item, both below zero, one partly refilled
-- 10 at 10 then sold to zero (average 10); one invoice: line 1 sells 10 below zero, line 2 sells 10 more below zero (Q -20, value -200); a receipt of 4 at 20 refills
-- 4 of line 1 (the engine charges +40). The full return: line 1 = 6 unrefilled at 10 + 4 refilled at 20 = 140, line 2 = 10 unrefilled at 10 = 100. Every unrefilled
-- part (16 at the booked 10) is posted before the refilled 4 at 20: the 16 bring Q from -16 to 0 with no cost difference, then the 4 arrive at 80.
-- Exact: COGS 0 for the returned invoice, the 4 pieces worth 80 (average 20). (Line 1's refilled part posted before line 2's unrefilled part gave COGS 40 and 4 pieces at 10.)
create or replace function tests.test_sret_22_two_lines_same_item_unrefilled_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr22@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; s uuid; l1 uuid; l2 uuid; o jsonb; v_cogs0 numeric;
begin
  i := tests.sret_ni(r, 'N22');
  perform tests.sret_rcv(r, i, 10, 10);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30)));                                 -- to zero, average 10
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30), tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;
  l1 := tests.sret_lid(s, 1); l2 := tests.sret_lid(s, 2);
  perform tests.sret_rcv(r, i, 4, 20);
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 240::numeric, 'before the return: 200 booked + 40 (the 4 refilled cost 20, not 10)');
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(l1, 10), tests.sret_l(l2, 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 240::numeric, 'the full return books 240: 16 unrefilled at 10 + 4 refilled at 20');
  perform tests.as_postgres();
  return next is((select string_agg(trim_scale(m.qty) || '@' || k.cost_amount, ' ' order by m.created_at, m.id) from public.stock_moves m
                    join public.stock_move_costs k on k.move_id = m.id where m.source_type = 'sales_return' and m.source_id = (o ->> 'id')::uuid),
                 (select string_agg(x, ' ' order by n) from (values (1, '6@60.00'), (2, '10@100.00'), (3, '4@80.00')) v(n, x)),
                 'posted as: line 1 unrefilled 6 @ 60, line 2 unrefilled 10 @ 100, then line 1 refilled 4 @ 80');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero for the returned invoice (not 40)');
  return next is(tests.sret_va(c, i), '80.00:20', 'the 4 pieces on hand are worth 80, average 20 (not 40 at 10)');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 23 I-1, two batches: the same shape with a tracked item, line 1 from LOT-A, line 2 from LOT-B
-- The return names the batches, so both lines arrive in the batch order of the sale (the line refilled first comes first): its refilled part must still wait for the
-- other batch's unrefilled part.
create or replace function tests.test_sret_23_two_batches_unrefilled_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr23@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; ba uuid; bb uuid; b1 uuid; b2 uuid; s uuid; l1 uuid; l2 uuid; o jsonb; v_cogs0 numeric;
begin
  i := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'N23', true);
  ba := tests.stk_batch(c, i, 'LOT-A', tests.dd_today() + 30);
  bb := tests.stk_batch(c, i, 'LOT-B', tests.dd_today() + 60);
  -- the first-posted line is the one whose batch has the smaller id (the invoice posts by item, batch, line): name it line 1
  if bb < ba then b1 := bb; b2 := ba; else b1 := ba; b2 := bb; end if;
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 10, 10, b1);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30, jsonb_build_object('batch_id', b1))));    -- to zero, average 10
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30, jsonb_build_object('batch_id', b1)), tests.sinv_l(i, 10, 30, jsonb_build_object('batch_id', b2)))) ->> 'id')::uuid;
  l1 := tests.sret_lid(s, 1); l2 := tests.sret_lid(s, 2);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 4, 20, b1);
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(l1, 10, jsonb_build_object('batch_id', b1)), tests.sret_l(l2, 10, jsonb_build_object('batch_id', b2))), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 240::numeric, 'two batches: the full return books 240 (16 unrefilled at 10 + 4 refilled at 20)');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero for the returned invoice');
  return next is(tests.sret_va(c, i), '80.00:20', 'the 4 pieces on hand are worth 80, average 20');
  return next is(trim_scale(tests.sinv_bal(c, i, b1))::text || ':' || trim_scale(tests.sinv_bal(c, i, b2)), '4:0', 'LOT of line 1 holds the 4 received, LOT of line 2 is back to 0');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 24 I-2: an own return into an older open deficit of another document
-- Average 10, Q 0. X sells 5 below zero (queue [0,5)), the line L sells 10 below zero ([5,15), booked 100). L returns 5 (unrefilled: 50): it gives back 5 of L's
-- OWN positions, not X's. A receipt of 10 at 20 refills X's 5 and L's remaining 5 (the engine charges +100). L returns its last 5: those were refilled at 20: 100.
-- Exact: COGS 100 (X's 5 at 20), the 5 pieces worth 100 (average 20). (Treating the own return as filling the oldest positions gave 150, COGS 50, 5 pieces at 30.)
create or replace function tests.test_sret_24_own_return_into_older_deficit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr24@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; s uuid; ln uuid; o jsonb; v_cogs0 numeric; v_k1 numeric;
begin
  i := tests.sret_ni(r, 'N24');
  perform tests.sret_rcv(r, i, 10, 10);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30)));                                 -- to zero, average 10
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 5, 30)));                                  -- X: 5 below zero (booked 50)
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(s);   -- L: 10 below zero (booked 100)
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 5)), 'cash');
  v_k1 := tests.sret_cost(c, (o ->> 'id')::uuid);
  return next is(v_k1, 50::numeric, 'the first return of 5: unrefilled, at the booked 10');
  perform tests.sret_rcv(r, i, 10, 20);                                                                   -- Q -10 -> 0: refills X's 5 and L's remaining 5
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 200::numeric, 'before the second return: 50 + 100 - 50 + 100 (the 10 refilled cost 20, not 10)');
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 5)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 100::numeric, 'the second return of 5: refilled at 20 = 100 (not 150: the own return did not take X''s positions)');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 100::numeric, 'cost of goods sold: X''s 5 at 20 = 100 is all that is left');
  return next is(tests.sret_va(c, i), '100.00:20', 'the 5 pieces on hand are worth 100, average 20');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;

-- ------------------------------------------------------------------ 25 I-3: an own return of one batch's REFILLED units while another batch of the line is still open
-- Tracked item, average 10, Q 0 (LOT-A 3 and LOT-B 2 in stock, LOT-C at -5). One line of 10 sold by FEFO: LOT-A 3, LOT-B 7 (positions A [0,3), B [3,10), booked 100).
-- Receipt 3 at 20 refills A (COGS +30). Return 3 (FEFO takes LOT-A): its refilled units at 60, posted into Q -7: as an inbound at 20 they refill 3 of B's positions
-- (the engine charges +30). Receipt 4 at 30 refills B's last 4 (COGS +80). Return LOT-B 7: 3 refilled at 20 by A's returned units + 4 at 30 = 180.
-- Exact: COGS 0, the 7 pieces worth 180. (Shrinking B's range with A's returned units gave 150 and COGS 30.)
create or replace function tests.test_sret_25_own_return_refilled_batch_covers_other_batch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr25@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; ba uuid; bb uuid; bc uuid; s uuid; ln uuid; o jsonb; v_cogs0 numeric;
begin
  i := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'N25', true);
  ba := tests.stk_batch(c, i, 'LOT-A', tests.dd_today() + 30);
  bb := tests.stk_batch(c, i, 'LOT-B', tests.dd_today() + 60);
  bc := tests.stk_batch(c, i, 'LOT-C', tests.dd_today() + 90);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 3, 10, ba);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 2, 10, bb);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 5, 30, jsonb_build_object('batch_id', bc))));   -- LOT-C -5: Q 0, average 10
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid; ln := tests.sret_lid(s);
  perform tests.as_postgres();
  return next is((select string_agg(trim_scale(m.qty)::text, ',' order by m.created_at, m.id) from public.stock_moves m where m.source_id = s),
                 '-3,-7', 'the line is sold by FEFO: 3 from LOT-A, 7 from LOT-B (the shortfall on the last batch)');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 3, 20, bc);                          -- refills A's 3
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 3)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 60::numeric, 'return 3 (FEFO: LOT-A): refilled at 20 = 60');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 4, 30, bc);                          -- Q -4 -> 0
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 180::numeric, 'before the last return: 100 + 30 - 60 + 30 + 80 = 180 (the sale''s exact cost)');
  o := tests.sret_go(r, s, jsonb_build_array(tests.sret_l(ln, 7, jsonb_build_object('batch_id', bb))), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 180::numeric, 'return LOT-B 7: 3 x 20 (refilled by LOT-A''s returned units) + 4 x 30 = 180 (not 150)');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'cost of goods sold nets to zero for the fully returned line (not 30)');
  return next is(tests.sret_va(c, i), '180.00:25.7142857143', 'the 7 pieces on hand are worth 180');
  return next ok(tests.sret_inv_ok(c), 'valuation = the inventory account');
end $$;
