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
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:9018.42 ar:D:0.01 rounding:C:0.01 sales_returns:D:9018.42', 'return 3: the cumulative base of the receivable is 27,055.25, so this part is 9,018.41 (a 0.01 SDG correction on the receivable)');
  return next is(tests.stk_key_balance(c, 'ar'), 0::numeric, 'M-3: no residual is left on the receivable in base');
  return next is((select (private.check_credit(c, cu, 0) ->> 'balance')::numeric), 0::numeric, '... nor in the customer''s USD balance');
  return next is(tests.stk_key_balance(c, 'sales_returns') + tests.stk_key_balance(c, 'sales'), 0.01::numeric, 'the cent lands on the returns account (3 x 9,018.42 = 27,055.26 against the sale''s 27,055.25) ...');
  return next is(tests.stk_key_balance(c, 'rounding'), -0.01::numeric, '... and the engine''s rounding line offsets it');
end $$;

-- ------------------------------------------------------------------ 13 S23: units sold on negative stock come back at the cost finally attributed to them
create or replace function tests.test_sret_13_negative_stock_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr13@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid := tests.tr_k(r, 'ci'); inv uuid; ln uuid; o jsonb; v_inv0 numeric; v_cogs0 numeric;
begin
  -- C1 has no stock: 10 are sold on negative stock (booked at cost 0), then 20 arrive at 20 each: the engine charges the real cost (200) to cost of goods sold
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  perform tests.tr_stock(r, 'w', 'ci', 20, 20);
  perform tests.as_postgres();
  v_inv0 := tests.stk_key_balance(c, 'inventory'); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  return next is((select stock_value_base::text || ':' || avg_cost_base from public.item_costs where company_id = c and item_id = i), '200.00:20.0000000000', 'before the return: Q 10, value 200, average 20; the receipt charged 200 to cost of goods sold');
  return next is(v_cogs0, 200::numeric, '... the sale itself booked 0');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 4)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 80::numeric, 'return 4: the cost is 4 x 20 = 80, not the 0 the sale booked');
  return next is(tests.stk_key_balance(c, 'inventory') - v_inv0, 80::numeric, 'inventory +80');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, -80::numeric, 'cost of goods sold -80');
  return next is((select avg_cost_base from public.item_costs where company_id = c and item_id = i), 20::numeric, 'the average is unchanged (20)');
  o := tests.sret_go(r, inv, jsonb_build_array(tests.sret_l(ln, 6)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 120::numeric, 'the rest (6): 120, so the two returns give back the 200 the sale ended up costing');
  return next is(tests.stk_key_balance(c, 'cogs'), 0::numeric, 'cost of goods sold nets to zero for a fully returned sale');
  return next is((select stock_value_base::text || ':' || avg_cost_base from public.item_costs where company_id = c and item_id = i), '400.00:20.0000000000', 'the stock: 20 pieces at 20, the average undisturbed');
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
  -- 4 back as 3 into LOT-2 and 1 into LOT-1 (the caller's split, not FEFO order)
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 4, jsonb_build_object('batches', jsonb_build_array(jsonb_build_object('batch_id', b2, 'qty', 3), jsonb_build_object('batch_id', b1, 'qty', 1))))), jsonb_build_array(tests.sinv_p('cash', 120))));
  return next is((select jsonb_agg(x order by x ->> 'batch_id') from jsonb_array_elements(o -> 'batches') x), (select jsonb_agg(x order by x ->> 'batch_id') from jsonb_array_elements(jsonb_build_array(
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
