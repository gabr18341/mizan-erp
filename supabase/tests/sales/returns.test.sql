-- T004 Task 3: sales returns (migration 20270112000003): sales_return_post with an original invoice. Quantity per line under the invoice lock, the goods back to the
-- ORIGINAL batches at the ORIGINAL cost, the proportional revenue / discount / tax reversal (O34), the separate cost entry, the open-amount rule, USD.
-- Rules, approvals, dates, idempotency and scope are in returns_rules.test.sql. Helpers: invoices.test.sql (tests.sinv_*), invoices_cancel.test.sql (tests.sinv_tracked).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.sret_lid(p_inv uuid, p_n int default 1)
returns uuid language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select id from public.sales_invoice_lines where invoice_id = p_inv and line_no = p_n);
end $$;

create or replace function tests.sret_l(p_line uuid, p_qty numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('original_line_id', p_line, 'qty', p_qty) || coalesce(p_extra, '{}'::jsonb) $$;

-- a payload with an invoice (a fresh request id unless p_extra names one)
create or replace function tests.sret_pl(p_inv uuid, p_lines jsonb, p_pay jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', p_inv, 'lines', p_lines, 'payments', p_pay) || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.sret_post(r jsonb, p_user text, p_payload jsonb, p_approval jsonb default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.sales_return_post(tests.tr_k(r, 'company'), p_payload, p_approval);
end $$;

create or replace function tests.sret_err(r jsonb, p_user text, p_payload jsonb, p_approval jsonb default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.sales_return_post(%L, %L::jsonb, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload, p_approval));
end $$;

-- the sum of the debit side of an entry, '0' when none
create or replace function tests.sret_cost(p_company uuid, p_ret uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return coalesce((select sum(l.debit) from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                    where e.company_id = p_company and e.source_type = 'sales_return_cogs' and e.source_id = p_ret), 0);
end $$;

-- ------------------------------------------------------------------ 01 return 2 of 5, then 4 (refused), then 3
create or replace function tests.test_sret_01_quantity_and_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); inv uuid; ln uuid; o jsonb; e jsonb; o2 jsonb; v_e uuid; v_req uuid := gen_random_uuid();
  v_val numeric;
begin
  perform tests.as_postgres();
  v_val := (select stock_value_base from public.item_costs where company_id = c and item_id = a);
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 5, 25))) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  perform tests.as_postgres();
  return next is((select balance_due || ':' || paid_amount from public.sales_invoices where id = inv), '0.00:125.00', 'the invoice: paid 125 in cash');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('request_id', v_req)));
  return next is(o ->> 'status', 'posted', 'return 2 of 5: posted');
  return next ok((o ->> 'number') ~ '^RET-[A-Z0-9]+-[0-9]{6}$', '... numbered RET-<branch>-<n>');
  return next is((o ->> 'total')::numeric, 50::numeric, '... total 2 x 25');
  return next is((o ->> 'cash_refund')::numeric || ':' || (o ->> 'balance_credit')::numeric, '50.00:0.00', '... refunded in cash');
  return next is(o ->> 'original_invoice_id', inv::text, '... against the invoice');
  return next is(tests.sinv_bal(c, a), 97::numeric, 'the stock: 100 - 5 + 2');
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is(tests.sinv_lines(v_e), 'cash:C:50 sales_returns:D:50', 'Dr sales returns / Cr cash, balanced');
  return next is(tests.sinv_balanced(v_e), true, '... the entry balances');
  return next is(tests.sinv_lines(tests.sinv_entry(c, (o ->> 'id')::uuid, 'sales_return_cogs')), 'cogs:C:20 inventory:D:20', 'the cost entry is separate: Dr inventory / Cr cogs at the original cost 2 x 10');
  return next is(o -> 'cogs_entry_id' is not null, true, 'the owner (cost view) is told the cost entry');
  return next is(o::text !~* 'cost_amount|unit_cost', true, 'no cost figure is returned');
  -- 4 more of the 3 left: refused with the field qty and the figures
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 4)), jsonb_build_array(tests.sinv_p('cash', 100))));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'then 4: VALIDATION_FAILED');
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"exceeds_returnable","sold":5,"returned":2,"returnable":3}]'::jsonb, '... {field: qty} with sold, returned, returnable');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_returns where original_invoice_id = inv), 1, 'nothing of the refused return was written');
  return next is(tests.sinv_bal(c, a), 97::numeric, '... the stock did not move');
  -- the replay of the first call: the same result, nothing written
  o2 := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 50)), jsonb_build_object('request_id', v_req)));
  return next is(o2 ->> 'replayed', 'true', 'the same request again: replayed');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_returns where original_invoice_id = inv), 1, '... still one return');
  return next is(tests.sinv_bal(c, a), 97::numeric, '... the stock moved once');
  -- the last 3
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 3)), jsonb_build_array(tests.sinv_p('cash', 75))));
  return next is(tests.sinv_bal(c, a), 100::numeric, 'all 5 are back: 100');
  return next is((select stock_value_base from public.item_costs where company_id = c and item_id = a), v_val, 'the stock value is exactly what it was before the sale');
  return next is(tests.stk_key_balance(c, 'sales_returns'), 125::numeric, 'sales returns holds the whole 125 (a debit)');
  return next is(tests.stk_key_balance(c, 'cogs'), 0::numeric, 'cost of goods sold nets to zero');
  return next is(tests.stk_key_balance(c, 'cash'), 0::numeric, 'the cash nets to zero');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"exceeds_returnable","sold":5,"returned":5,"returnable":0}]'::jsonb, 'nothing is left to return');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'sales_return_post'), 2, 'each return is audited once');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_type = 'sales_return' and move_type = 'sale_return'), 2, 'two sale_return moves; the original sale move is untouched');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_type = 'sales_invoice' and move_type = 'sale'), 1, '... the sale move stays (a returned sale still counts as a sale)');
end $$;

-- ------------------------------------------------------------------ 02 batches and the original cost
create or replace function tests.test_sret_02_original_batches_and_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr02@x.test'); c uuid := tests.tr_k(r, 'company'); t jsonb := tests.sinv_tracked(r); i uuid := (t ->> 'item')::uuid;
  b1 uuid := (t ->> 'b1')::uuid; b2 uuid := (t ->> 'b2')::uuid; inv uuid; ln uuid; o jsonb; e jsonb; v_val numeric; v_ret uuid; v_c1 numeric; v_c2 numeric;
begin
  perform tests.as_postgres();
  v_val := (select stock_value_base from public.item_costs where company_id = c and item_id = i);
  -- 8 pieces: FEFO 5 from LOT-1 (cost 50) and 3 from LOT-2 (cost 36)
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 8, 30))) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 6)), jsonb_build_array(tests.sinv_p('cash', 180))));
  v_ret := (o ->> 'id')::uuid;
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b1, 'base_qty', 5), jsonb_build_object('line_no', 1, 'batch_id', b2, 'base_qty', 1)),
                 '6 back: 5 into LOT-1 (the earlier expiry, as sold) and 1 into LOT-2');
  return next is(tests.sinv_bal(c, i, b1), 5::numeric, 'the original batch LOT-1 regains its 5');
  return next is(tests.sinv_bal(c, i, b2), 8::numeric, 'LOT-2: 10 - 3 + 1');
  perform tests.as_postgres();
  v_c1 := tests.sret_cost(c, v_ret);
  v_c2 := (select - sum(k.cost_amount) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_id = inv and m.move_type = 'sale');
  return next is(v_c1, (select round(sum(- k.cost_amount) filter (where m.batch_id = b1), 2) + round(sum(- k.cost_amount) filter (where m.batch_id = b2) / 3, 2)
                          from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_id = inv and m.move_type = 'sale'),
                 'the cost of the return is the cost the original sale booked for those batches: all of LOT-1 and a third of LOT-2');
  -- the rest (2 of LOT-2 at its 12): the sale's cost comes back to the cent
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2)), jsonb_build_array(tests.sinv_p('cash', 60))));
  return next is(v_c1 + tests.sret_cost(c, (o ->> 'id')::uuid), v_c2, 'the two returns together give back exactly the cost of the sale, to the cent (the last part takes the remainder)');
  return next is((select sum(qty) from public.stock_balances where company_id = c and item_id = i), 15::numeric, 'all 15 pieces are back');
  return next is((select stock_value_base from public.item_costs where company_id = c and item_id = i), v_val, 'the stock value is what it was before the sale');
  return next is(tests.stk_key_balance(c, 'cogs'), 0::numeric, 'cost of goods sold nets to zero over the two returns');
  return next is(tests.stk_key_balance(c, 'inventory'), (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = c), 'the inventory account equals the stock value');
  -- a named batch: only one the line was sold from
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 7, 30))) ->> 'id')::uuid;       -- 5 from LOT-1 (it holds 5), 2 from LOT-2
  ln := tests.sret_lid(inv);
  perform tests.as_postgres();
  return next is((select string_agg(batch_id::text || ':' || base_qty, ',' order by batch_id::text collate "C") from public.sales_invoice_line_batches where invoice_id = inv),
                 (select string_agg(x, ',' order by x collate "C") from (select b1::text || ':5.000000' as x union all select b2::text || ':2.000000') q), 'the second sale: 5 + 2');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 3, jsonb_build_object('batch_id', b2))), jsonb_build_array(tests.sinv_p('cash', 90))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'qty', 'code', 'exceeds_returnable', 'sold', 7, 'returned', 0, 'returnable', 2, 'batch_id', b2)),
                 'naming LOT-2 for 3 when only 2 were sold from it: exceeds_returnable on the batch');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, jsonb_build_object('batch_id', gen_random_uuid()))), jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_original"}]'::jsonb, 'a batch the line was not sold from: batch_id/not_original');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 2, jsonb_build_object('batch_id', b2))), jsonb_build_array(tests.sinv_p('cash', 60))));
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b2, 'base_qty', 2)), 'a named batch is the one that receives');
  -- then 5 without a name: only LOT-1 has anything left to return
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 5)), jsonb_build_array(tests.sinv_p('cash', 150))));
  return next is(o -> 'batches', jsonb_build_array(jsonb_build_object('line_no', 1, 'batch_id', b1, 'base_qty', 5)), 'the unnamed rest goes to the batch with the quantity left');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1, jsonb_build_object('batch_id', 'x'))), jsonb_build_array(tests.sinv_p('cash', 30))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"invalid"}]'::jsonb, 'a malformed batch id');
end $$;

-- ------------------------------------------------------------------ 03 discount and tax, proportional and exact to the cent
create or replace function tests.test_sret_03_discount_tax_proportional()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_tx uuid; inv uuid; ln uuid; o jsonb; e jsonb; v_e uuid; v_orig record;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة 15","rate":15,"is_inclusive":false}'::jsonb) ->> 'id')::uuid;
  perform tests.sinv_itax(r, 'a', v_tx);
  -- 7 x 10 = 70, line discount 1: net 69, tax 10.35 (exclusive 15%), total 79.35, discount leg 1
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 7, 10, '{"discount":1}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 79.35))) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  perform tests.as_postgres();
  return next is(tests.sinv_lines(tests.sinv_entry(c, inv)), 'cash:D:79.35 sales:C:70 sales_discount:D:1 tax_output:C:10.35', 'the sale: revenue 70 gross, discount 1, tax 10.35');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 3)), jsonb_build_array(tests.sinv_p('cash', 34.01))));
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is(tests.sinv_lines(v_e), 'cash:C:34.01 sales_discount:C:0.43 sales_returns:D:30 tax_output:D:4.44', '3 of 7: gross 30 (29.57 + 0.43), discount 0.43, tax 4.44, refund 34.01');
  return next is(tests.sinv_balanced(v_e), true, '... balanced exactly (no rounding line)');
  return next is((select count(*)::int from public.journal_lines l join public.accounts x on x.id = l.account_id where l.entry_id = v_e and x.system_key = 'rounding'), 0, '... no rounding leg');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 3)), jsonb_build_array(tests.sinv_p('cash', 34))));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'cash:C:34 sales_discount:C:0.43 sales_returns:D:30 tax_output:D:4.43', 'the next 3 of 7 (cumulative 6/7): the parts differ by a cent where the original rounds');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 11))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":11.34,"paid":11}]'::jsonb, 'the last 1 of 7 is worth 11.34 (the remainder), a wrong refund is sum_mismatch');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 11.34))));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'cash:C:11.34 sales_discount:C:0.14 sales_returns:D:10 tax_output:D:1.48', 'the last part takes the remainder: 9.86 + 0.14, tax 1.48');
  select sum(r2.net) as net, sum(r2.tax_amount) as tax, sum(r2.discount_net) as dn, sum(r2.line_total) as tot, sum(r2.gross) as gross, sum(r2.base_qty) as q into v_orig
    from public.sales_return_lines r2 where r2.original_line_id = ln;
  return next is(v_orig.net || ':' || v_orig.tax || ':' || v_orig.dn || ':' || v_orig.tot || ':' || v_orig.gross || ':' || v_orig.q, '69.00:10.35:1.00:79.35:70.00:7.000000',
                 'the three returns add up to the original line to the cent (net, tax, discount, total, gross, quantity)');
  return next is(tests.stk_key_balance(c, 'sales'), -70::numeric, 'revenue: the sale stays booked (gross 70 credited; the return goes to its own account)');
  return next is(tests.stk_key_balance(c, 'sales_returns'), 70::numeric, 'sales returns: the whole gross 70 came back');
  return next is(tests.stk_key_balance(c, 'sales_discount'), 0::numeric, 'the discount leg is reversed to the cent (1.00 debited by the sale, 0.43 + 0.43 + 0.14 credited)');
  return next is(tests.stk_key_balance(c, 'tax_output'), 0::numeric, 'the tax payable nets to zero');
  return next is(tests.stk_key_balance(c, 'cash'), 0::numeric, 'cash nets to zero');
  -- an invoice discount (header) is part of the line net: shares come back proportionally too
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 10)), jsonb_build_array(tests.sinv_p('cash', 46)), '{"discount":0}'::jsonb) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 11.5))));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'cash:C:11.5 sales_returns:D:10 tax_output:D:1.5', 'no discount, no discount leg');
end $$;

-- ------------------------------------------------------------------ 04 credit invoices: the customer's balance, the open-amount rule
create or replace function tests.test_sret_04_credit_and_open_amount()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc'); cash_c uuid := tests.tr_k(r, 'cash_cust');
  inv uuid; ln uuid; o jsonb; e jsonb; v_e uuid; inv2 uuid; ln2 uuid; v_ck jsonb;
begin
  -- a credit invoice 4 x 25 = 100, nothing paid
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', cc)) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"refund_exceeds_paid","max":0}]'::jsonb, 'a cash refund on an unpaid credit invoice is refused (reduce the balance instead)');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('credit', 25))));
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is(o ->> 'customer_id', cc::text, 'the customer is the invoice''s');
  return next is((o ->> 'cash_refund')::numeric || ':' || (o ->> 'balance_credit')::numeric, '0.00:25.00', 'the whole value reduces the balance');
  return next is(tests.sinv_lines(v_e), 'ar:C:25 sales_returns:D:25', 'Cr receivable / Dr sales returns');
  perform tests.as_postgres();
  return next is((select party_type || ':' || party_id::text from public.journal_lines l join public.accounts x on x.id = l.account_id where l.entry_id = v_e and x.system_key = 'ar'), 'customer:' || cc::text,
                 'only the receivable line carries the customer');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e and party_id is not null), 1, '... and it is the only line with a party');
  return next is((select source_type from public.journal_entries where id = v_e), 'sales_return', 'the entry source is sales_return (not sales_invoice, not reversal)');
  return next is(tests.sinv_party_balance(c, cc), 75::numeric, 'the customer owes 75');
  return next is((select (private.check_credit(c, cc, 0) ->> 'balance')::numeric), 75::numeric, 'private.check_credit counts it (balance 75)');
  return next is((select balance_due || ':' || paid_amount || ':' || total from public.sales_invoices where id = inv), '100.00:0.00:100.00', 'THE OPEN-AMOUNT RULE: the invoice stays frozen (balance_due 100, paid 0)');
  return next is((select total || ':' || is_open from private.settlement_sales_invoices where id = inv), '100.00:true', '... and its settlement view is unchanged; the return is a credit on account');
  return next is((select count(*)::int from public.voucher_allocations where document_id = inv), 0, '... no allocation is written');
  return next ok(not exists (select 1 from private.settlement_sources where document_type = 'sales_return'), 'a return is not a settleable document');
  -- the cash customer cannot be credited
  inv2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25))) ->> 'id')::uuid;
  ln2 := tests.sret_lid(inv2);
  e := tests.sret_err(r, 'user', tests.sret_pl(inv2, jsonb_build_array(tests.sret_l(ln2, 1)), jsonb_build_array(tests.sinv_p('credit', 25))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"credit_cash_customer","line":1}]'::jsonb, 'the cash customer has no balance: credit_cash_customer');
  -- a mixed invoice: 30 cash + 70 credit for 4 x 25
  inv2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 30), tests.sinv_p('credit', 70)), jsonb_build_object('customer_id', cc)) ->> 'id')::uuid;
  ln2 := tests.sret_lid(inv2);
  e := tests.sret_err(r, 'user', tests.sret_pl(inv2, jsonb_build_array(tests.sret_l(ln2, 2)), jsonb_build_array(tests.sinv_p('cash', 40), tests.sinv_p('credit', 10))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"refund_exceeds_paid","max":30}]'::jsonb, 'cash 40 of a return worth 50 on an invoice paid 30 in cash: max 30');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv2, jsonb_build_array(tests.sret_l(ln2, 2)), jsonb_build_array(tests.sinv_p('cash', 30), tests.sinv_p('credit', 20))));
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:C:20 cash:C:30 sales_returns:D:50', 'cash 30 + credit 20 = 50');
  return next is((o ->> 'cash_refund')::numeric || ':' || (o ->> 'balance_credit')::numeric, '30.00:20.00', 'cash_refund 30, balance_credit 20');
  e := tests.sret_err(r, 'user', tests.sret_pl(inv2, jsonb_build_array(tests.sret_l(ln2, 1)), jsonb_build_array(tests.sinv_p('cash', 5), tests.sinv_p('credit', 20))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"refund_exceeds_paid","max":0}]'::jsonb, 'the cash already refunded counts: 30 of 30 gone, max 0');
  perform tests.as_postgres();
  return next is((select string_agg(method || ':' || amount, ',' order by line_no) from public.document_payments where document_type = 'sales_return' and document_id = (o ->> 'id')::uuid), 'cash:30.00,credit:20.00',
                 'the refund rows are stored (credit without a box)');
  return next is(tests.sinv_party_balance(c, cc), 75::numeric + 70 - 20, 'the customer''s balance: 75 + 70 - 20');
  -- a receipt on account first, then a return: both are credits on account
  v_ck := private.check_credit(c, cc, 0);
  return next is((v_ck ->> 'balance')::numeric, 125::numeric, 'check_credit balance 125');
end $$;

-- ------------------------------------------------------------------ 05 USD
create or replace function tests.test_sret_05_usd()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sr05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cu uuid := tests.tr_k(r, 'cu'); inv uuid; ln uuid; o jsonb; e jsonb; v_e uuid;
begin
  inv := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 10)), jsonb_build_array(tests.sinv_p('credit', 20, '{"currency":"USD"}'::jsonb)), jsonb_build_object('customer_id', cu)) ->> 'id')::uuid;
  ln := tests.sret_lid(inv);
  perform tests.as_postgres();
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 3000);          -- the rate moves after the sale
  e := tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('credit', 10))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"currency_mismatch","line":1}]'::jsonb, 'the refund is in the invoice currency (USD)');
  o := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(ln, 1)), jsonb_build_array(tests.sinv_p('credit', 10, '{"currency":"USD"}'::jsonb))));
  v_e := (o ->> 'journal_entry_id')::uuid;
  return next is((o ->> 'exchange_rate')::numeric, 2650::numeric, 'the return is booked at the invoice''s own rate 2,650, not today''s 3,000');
  return next is((o ->> 'total_base')::numeric, 26500::numeric, 'total_base = 10 x 2,650');
  perform tests.as_postgres();
  return next is((select string_agg(x.system_key || ':' || l.currency || ':' || l.amount_currency || ':' || l.exchange_rate || ':' || (l.debit + l.credit), ',' order by x.system_key collate "C")
                    from public.journal_lines l join public.accounts x on x.id = l.account_id where l.entry_id = v_e),
                 'ar:USD:10.0000:2650.00000000:26500.0000,sales_returns:USD:10.0000:2650.00000000:26500.0000', 'USD lines at the invoice rate, no rounding difference');
  return next is((select (private.check_credit(c, cu, 0) ->> 'balance')::numeric), 10::numeric, 'the customer''s USD balance: 20 - 10');
end $$;
