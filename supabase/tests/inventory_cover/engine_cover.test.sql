-- T004 follow-ups Task 10 (N-4, ruling S27; migrations 20270113000022 and 20270113000023): the engine records on each cost row what the move did to
-- the company deficit (neg_qty on an outbound move, covered_qty on an inbound move) and which outbound move an inbound move reverses
-- (reverses_move_id); the return replay cancels a reversed outbound's own open deficit positions instead of crediting the reversal to the oldest
-- open positions (the returned sale's), so a return after a reversed outbound below zero books the exact cost.
-- Helpers: stock_engine.test.sql (tests.stk_*), transfers.test.sql (tests.tr_*), invoices.test.sql (tests.sinv_*), returns.test.sql (tests.sret_*),
-- sync.test.sql (tests.pos_*); the few helpers of returns_exact.test.sql it needs are repeated below (bundle size).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the small helpers of returns_exact.test.sql (sret_ni, _rcv, _va, _inv_ok, _go), repeated here so this bundle does not load that file (the
-- bundler follows every tests.<name> it reads, comments included)
create or replace function tests.cov_ni(r jsonb, p_code text)
returns uuid language plpgsql as $$
begin return tests.stk_item(tests.tr_k(r, 'company'), tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), p_code); end $$;
create or replace function tests.cov_rcv(r jsonb, p_item uuid, p_q numeric, p_cost numeric)
returns void language plpgsql as $$
begin perform tests.stk_doc(tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), p_item, p_q, p_cost); end $$;
create or replace function tests.cov_va(p_company uuid, p_item uuid)
returns text language plpgsql as $$
begin perform tests.as_postgres(); return (select stock_value_base::text || ':' || trim_scale(avg_cost_base) from public.item_costs where company_id = p_company and item_id = p_item); end $$;
create or replace function tests.cov_inv_ok(p_company uuid)
returns boolean language plpgsql as $$
begin perform tests.as_postgres(); return tests.stk_key_balance(p_company, 'inventory') = (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = p_company); end $$;
-- a return of the given lines paid by one method for exactly its total (read from the sum_mismatch of a first try)
create or replace function tests.cov_go(r jsonb, p_inv uuid, p_lines jsonb, p_method text default 'cash')
returns jsonb language plpgsql as $$
declare e jsonb;
begin
  e := tests.sret_err(r, 'user', tests.sret_pl(p_inv, p_lines, jsonb_build_array(tests.sinv_p(p_method, 0.01))));
  return tests.sret_post(r, 'user', tests.sret_pl(p_inv, p_lines, jsonb_build_array(tests.sinv_p(p_method, (e -> 'detail' -> 'errors' -> 0 ->> 'total')::numeric))));
end $$;

-- the cover record of a move as 'neg:covered' ('-' for null)
create or replace function tests.cov_rec(p_move uuid)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(trim_scale(k.neg_qty)::text, '-') || ':' || coalesce(trim_scale(k.covered_qty)::text, '-')
            from public.stock_move_costs k where k.move_id = p_move);
end $$;

-- the move an inbound move reverses
create or replace function tests.cov_rev(p_move uuid)
returns uuid language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select k.reverses_move_id from public.stock_move_costs k where k.move_id = p_move);
end $$;

-- the single move of a document of the given type (and batch, when given)
create or replace function tests.cov_mv(p_source_type text, p_source uuid, p_type text, p_wh uuid default null, p_batch uuid default null)
returns uuid language plpgsql as $$
declare v uuid; n int;
begin
  perform tests.as_postgres();
  select count(*), min(m.id::text)::uuid into n, v from public.stock_moves m
   where m.source_type = p_source_type and m.source_id = p_source and m.move_type = p_type
     and (p_wh is null or m.warehouse_id = p_wh) and (p_batch is null or m.batch_id = p_batch);
  if n <> 1 then
    raise exception 'cov_mv: % moves of % % %', n, p_source_type, p_source, p_type;
  end if;
  return v;
end $$;

-- the records account for the deficit: for every stock item of the company, sum(neg_qty) - sum(covered_qty) over the moves in normal warehouses
-- = greatest(-Q, 0) (every move of a test is posted after 20270113000022, so every record is written)
create or replace function tests.cov_deficit_ok(p_company uuid)
returns boolean language plpgsql as $$
begin
  perform tests.as_postgres();
  return not exists (
    select 1 from public.items i
     where i.company_id = p_company and i.kind = 'stock'
       and greatest(- tests.stk_qty(p_company, i.id), 0)
           <> (select coalesce(sum(coalesce(k.neg_qty, 0) - coalesce(k.covered_qty, 0)), 0)
                 from public.stock_moves m
                 join public.warehouses w on w.company_id = m.company_id and w.id = m.warehouse_id and w.kind <> 'transit'
                 join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
                where m.company_id = p_company and m.item_id = i.id));
end $$;

-- the N-4 shape (sret_21): an item N at 10 x 10 sold to zero (average 10), then the sale S of 10 below zero (booked 100), an auto-receive transfer of 5
-- from W to W2 (out 5: more deficit; in 5: its reversal), then a receipt of p_q at p_cost. Returns {item, sale, line, transfer, cogs0}.
create or replace function tests.cov_n4(r jsonb, p_code text, p_q numeric default 10, p_cost numeric default 20)
returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); i uuid; s uuid; x uuid; v_cogs0 numeric;
begin
  i := tests.cov_ni(r, p_code);
  perform tests.cov_rcv(r, i, 10, 10);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30)));
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;
  x := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(i, tests.tr_k(r, 'piece'), 5)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_send(c, x);
  if p_q > 0 then
    perform tests.cov_rcv(r, i, p_q, p_cost);
  end if;
  return jsonb_build_object('item', i, 'sale', s, 'line', tests.sret_lid(s), 'transfer', x, 'cogs0', v_cogs0);
end $$;

-- ------------------------------------------------------------------ cov_01 an outbound move records the part that went below zero
create or replace function tests.test_cov_01_outbound_neg_qty()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov01@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; s1 uuid; s2 uuid; s3 uuid;
begin
  i := tests.cov_ni(r, 'CV01');
  perform tests.cov_rcv(r, i, 10, 10);
  s1 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 7, 30))) ->> 'id')::uuid;
  s2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 5, 30))) ->> 'id')::uuid;
  s3 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;
  return next is(tests.cov_rec(tests.cov_mv('sales_invoice', s1, 'sale')), '0:-', 'a sale within the stock (Q 10, sells 7): neg_qty 0, no covered_qty');
  return next is(tests.cov_rec(tests.cov_mv('sales_invoice', s2, 'sale')), '2:-', 'a sale across zero (Q 3, sells 5): neg_qty 2');
  return next is(tests.cov_rec(tests.cov_mv('sales_invoice', s3, 'sale')), '10:-', 'a sale 10 below zero (Q -2, sells 10): neg_qty 10');
  return next is(tests.cov_rev(tests.cov_mv('sales_invoice', s3, 'sale')), null::uuid, 'an outbound move reverses nothing');
  return next ok(tests.cov_deficit_ok(c), 'sum(neg_qty) - sum(covered_qty) = the deficit (12)');
  return query select * from tests.stk_ties(c, 'cov_01: ');
end $$;

-- ------------------------------------------------------------------ cov_02 an inbound move records the part that filled the deficit
create or replace function tests.test_cov_02_inbound_covered_qty()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov02@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; m1 jsonb; m2 jsonb; m3 jsonb;
begin
  i := tests.cov_ni(r, 'CV02');
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30)));                                      -- Q -10
  m1 := tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 4, 20);
  m2 := tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 10, 20);
  m3 := tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 3, 20);
  return next is(tests.cov_rec((m1 ->> 'move_id')::uuid), '-:4', 'a receipt of 4 at Q = -10: covered_qty 4');
  return next is(tests.cov_rec((m2 ->> 'move_id')::uuid), '-:6', 'a receipt of 10 at Q = -6: covered_qty 6 (only the deficit)');
  return next is(tests.cov_rec((m3 ->> 'move_id')::uuid), '-:0', 'a receipt at Q >= 0: covered_qty 0');
  return next is(tests.cov_rev((m1 ->> 'move_id')::uuid), null::uuid, 'a receipt of its own source reverses nothing');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit (0)');
  return query select * from tests.stk_ties(c, 'cov_02: ');
end $$;

-- ------------------------------------------------------------------ cov_03 an invoice cancel's sale_return reverses the sale move (per batch)
create or replace function tests.test_cov_03_invoice_cancel_links_the_sale()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov03@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; t uuid; b1 uuid; b2 uuid; s uuid; s2 uuid; v_sale uuid; v_ret uuid;
begin
  i := tests.cov_ni(r, 'CV03');
  perform tests.cov_rcv(r, i, 4, 10);
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;                        -- Q 4 -> -6
  perform tests.sinv_cancel(r, 'user', s);
  v_sale := tests.cov_mv('sales_invoice', s, 'sale'); v_ret := tests.cov_mv('sales_invoice', s, 'sale_return');
  return next is(tests.cov_rev(v_ret), v_sale, 'the cancel''s sale_return move reverses the sale move');
  return next is(tests.cov_rec(v_sale) || ' ' || tests.cov_rec(v_ret), '6:- -:6', 'the sale went 6 below zero, its reversal covers 6');
  -- a FEFO sale of a tracked item from two batches: each sale_return reverses the sale move of ITS batch
  t := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'CV03T', true);
  b1 := tests.stk_batch(c, t, 'L1', tests.dd_today() + 30);
  b2 := tests.stk_batch(c, t, 'L2', tests.dd_today() + 60);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), t, 3, 10, b1);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), t, 2, 10, b2);
  s2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(t, 5, 30))) ->> 'id')::uuid;
  perform tests.sinv_cancel(r, 'user', s2);
  return next is(tests.cov_rev(tests.cov_mv('sales_invoice', s2, 'sale_return', null, b1)), tests.cov_mv('sales_invoice', s2, 'sale', null, b1),
                 'batch L1: its sale_return reverses the L1 sale move');
  return next is(tests.cov_rev(tests.cov_mv('sales_invoice', s2, 'sale_return', null, b2)), tests.cov_mv('sales_invoice', s2, 'sale', null, b2),
                 'batch L2: its sale_return reverses the L2 sale move');
  return next is(tests.cov_rec(tests.cov_mv('sales_invoice', s2, 'sale_return', null, b1)), '-:0', '... within the stock: covered 0');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
  return query select * from tests.stk_ties(c, 'cov_03: ');
end $$;

-- ------------------------------------------------------------------ cov_04 transfers: auto-receive and through transit
create or replace function tests.test_cov_04_transfer_links()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov04@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; s uuid; x uuid; y uuid; t uuid := tests.tr_k(r, 'transit');
  v_out uuid; v_in uuid; o jsonb; v_cogs0 numeric;
begin
  i := tests.cov_ni(r, 'CV04');
  perform tests.cov_rcv(r, i, 10, 10);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30)));
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30))) ->> 'id')::uuid;                        -- Q -10, booked 100
  -- auto-receive (W -> W2, one branch)
  x := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(i, tests.tr_k(r, 'piece'), 5)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_send(c, x);
  v_out := tests.cov_mv('stock_transfer', x, 'transfer_out'); v_in := tests.cov_mv('stock_transfer', x, 'transfer_in');
  return next is(tests.cov_rev(v_in), v_out, 'auto-receive: the transfer_in reverses its transfer_out');
  return next is(tests.cov_rec(v_out) || ' ' || tests.cov_rec(v_in), '5:- -:5', '... out 5 below zero, in covers 5');
  -- through transit (W -> WB, another branch): the transit legs record 0 and no link; the destination's transfer_in reverses the source's transfer_out
  y := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(i, tests.tr_k(r, 'piece'), 3)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_send(c, y);
  return next is(tests.cov_rec(tests.cov_mv('stock_transfer', y, 'transfer_in', t)), '-:0', 'sent: the transit transfer_in covers 0');
  return next is(tests.cov_rev(tests.cov_mv('stock_transfer', y, 'transfer_in', t)), null::uuid, '... and reverses nothing (quantity only, outside Q)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_receive(c, y, jsonb_build_array(tests.tr_rl(y, 1, 3)));
  return next is(tests.cov_rec(tests.cov_mv('stock_transfer', y, 'transfer_out', t)), '0:-', 'received: the transit transfer_out goes 0 below zero');
  return next is(tests.cov_rev(tests.cov_mv('stock_transfer', y, 'transfer_in', tests.tr_k(r, 'wb'))), tests.cov_mv('stock_transfer', y, 'transfer_out', tests.tr_k(r, 'w')),
                 'the destination''s transfer_in reverses the source''s transfer_out');
  return next is(tests.cov_rec(tests.cov_mv('stock_transfer', y, 'transfer_out', tests.tr_k(r, 'w'))) || ' '
                 || tests.cov_rec(tests.cov_mv('stock_transfer', y, 'transfer_in', tests.tr_k(r, 'wb'))), '3:- -:3', '... out 3 below zero, in covers 3');
  -- the sale's return after a receipt of 10 at 20: both reversals cancel their own outbound, the receipt refills the sale: 200
  perform tests.cov_rcv(r, i, 10, 20);
  o := tests.cov_go(r, s, jsonb_build_array(tests.sret_l(tests.sret_lid(s), 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 200::numeric, 'two reversed transfers between the sale and its receipt: the return books 200');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, '... cost of goods sold nets to zero');
  return next is(tests.cov_va(c, i), '200.00:20', '... the 10 pieces are valued 200');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
  return query select * from tests.stk_ties(c, 'cov_04: ');
end $$;

-- ------------------------------------------------------------------ cov_05 the sret_21 shape returns exactly 200
create or replace function tests.test_cov_05_n4_exact_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov05@x.test'); c uuid := tests.tr_k(r, 'company'); n jsonb; o jsonb;
begin
  n := tests.cov_n4(r, 'CV05');
  o := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 200::numeric, 'N-4 fixed: the return books 200 (the 10 were refilled at 20)');
  return next is(tests.stk_key_balance(c, 'cogs') - (n ->> 'cogs0')::numeric, 0::numeric, 'cost of goods sold nets to zero');
  return next is(tests.cov_va(c, tests.tr_k(n, 'item')), '200.00:20', 'the 10 returned pieces are valued 200 (average 20)');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_06 S27 in the N-4 shape: two half-returns = one full return
create or replace function tests.test_cov_06_two_halves_equal_one_full()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov06@x.test'); c uuid := tests.tr_k(r, 'company'); n jsonb; o1 jsonb; o2 jsonb;
begin
  n := tests.cov_n4(r, 'CV06');
  o1 := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 5)), 'cash');
  o2 := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 5)), 'cash');
  return next is(trim_scale(tests.sret_cost(c, (o1 ->> 'id')::uuid)) || ' ' || trim_scale(tests.sret_cost(c, (o2 ->> 'id')::uuid)), '100 100',
                 'two returns of one sale: 5 then 5, each at the receipt''s 20');
  return next is(tests.stk_key_balance(c, 'cogs') - (n ->> 'cogs0')::numeric, 0::numeric, 'together they equal one full return: COGS 0');
  return next is(tests.cov_va(c, tests.tr_k(n, 'item')), '200.00:20', '... and the pieces valued 200');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_07 a partial return after a receipt larger than the deficit
-- receipt 12 at 20 at Q -10: the sale's 10 are refilled (exact 200; the earlier replay credited 5 to the transfer-in: 150). A return of 4 books 80.
create or replace function tests.test_cov_07_partial_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov07@x.test'); c uuid := tests.tr_k(r, 'company'); n jsonb; o jsonb;
begin
  n := tests.cov_n4(r, 'CV07', 12, 20);
  o := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 4)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 80::numeric, 'a partial return of 4 books 80 (refilled at 20)');
  return next is(tests.stk_key_balance(c, 'cogs') - (n ->> 'cogs0')::numeric, 120::numeric, 'COGS: 100 booked + 100 receipt difference - 80 = 120 (the 6 kept cost 20)');
  return next is(tests.cov_va(c, tests.tr_k(n, 'item')), '120.00:20', '6 pieces valued 120 (2 left of the receipt + 4 returned)');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_08 a partly refilled sale: the unrefilled part first, then the refilled part
-- receipt 4 at 20 at Q -10 (after the reversed transfer): the sale has 6 unrefilled (60) and 4 refilled (80): the full return is posted 6 @ 60 then 4 @ 80.
-- (The earlier replay counted the transfer-in as 5 refilled at 10: 1 @ 10 then 9 @ 130, which left COGS 22.22 and the 4 pieces at 57.78.)
create or replace function tests.test_cov_08_partly_refilled()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov08@x.test'); c uuid := tests.tr_k(r, 'company'); n jsonb; o jsonb;
begin
  n := tests.cov_n4(r, 'CV08', 4, 20);
  o := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 140::numeric, 'the full return books 140 (6 unrefilled at 10 + 4 refilled at 20)');
  perform tests.as_postgres();
  return next is((select string_agg(trim_scale(m.qty) || '@' || k.cost_amount, ' ' order by m.created_at, m.id) from public.stock_moves m
                    join public.stock_move_costs k on k.move_id = m.id where m.source_type = 'sales_return' and m.source_id = (o ->> 'id')::uuid),
                 '6@60.00 4@80.00', 'posted as the unrefilled 6 @ 60, then the refilled 4 @ 80');
  return next is(tests.stk_key_balance(c, 'cogs') - (n ->> 'cogs0')::numeric, 0::numeric, 'COGS nets to zero');
  return next is(tests.cov_va(c, tests.tr_k(n, 'item')), '80.00:20', 'the 4 pieces are worth 80');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_09 a return after a later purchase changed the average cost
create or replace function tests.test_cov_09_after_average_changed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov09@x.test'); c uuid := tests.tr_k(r, 'company'); n jsonb; o jsonb;
begin
  n := tests.cov_n4(r, 'CV09');
  perform tests.cov_rcv(r, tests.tr_k(n, 'item'), 10, 40);                                                     -- Q 0 -> 10, average 40
  o := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 200::numeric, 'the return still books the covering receipt''s 200, not the new average');
  return next is(tests.stk_key_balance(c, 'cogs') - (n ->> 'cogs0')::numeric, 0::numeric, 'COGS nets to zero');
  return next is(tests.cov_va(c, tests.tr_k(n, 'item')), '600.00:30', '20 pieces valued 600 (200 + 400), average 30');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_10 batches: the sale, the reversed transfer and the return in batch L1, the receipt in L2
create or replace function tests.test_cov_10_batches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov10@x.test'); c uuid := tests.tr_k(r, 'company'); i uuid; b1 uuid; b2 uuid; s uuid; x uuid; o jsonb; v_cogs0 numeric;
begin
  i := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'CV10', true);
  b1 := tests.stk_batch(c, i, 'L1', tests.dd_today() + 30);
  b2 := tests.stk_batch(c, i, 'L2', tests.dd_today() + 60);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 10, 10, b1);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30, jsonb_build_object('batch_id', b1))));
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  s := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(i, 10, 30, jsonb_build_object('batch_id', b1)))) ->> 'id')::uuid;
  x := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(i, tests.tr_k(r, 'piece'), 5, jsonb_build_object('batch_id', b1))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_send(c, x);
  return next is(tests.cov_rev(tests.cov_mv('stock_transfer', x, 'transfer_in')), tests.cov_mv('stock_transfer', x, 'transfer_out'),
                 'the L1 transfer_in reverses the L1 transfer_out');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), i, 10, 20, b2);                          -- refills the company deficit
  o := tests.cov_go(r, s, jsonb_build_array(tests.sret_l(tests.sret_lid(s), 10, jsonb_build_object('batch_id', b1))), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 200::numeric, 'batch L1 returned at the receipt''s 20 (received in L2): 200');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'COGS nets to zero');
  return next is(tests.cov_va(c, i), '200.00:20', 'the 10 pieces are valued 200');
  return next is(trim_scale(tests.sinv_bal(c, i, b1))::text || ':' || trim_scale(tests.sinv_bal(c, i, b2)), '0:10', 'L1 back to 0 (W -5, W2 +5), L2 holds the 10 received');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_11 a device sale below zero in a strict company (NEGATIVE_STOCK_SOLD), then the N-4 shape
-- A1 100 at 10 in W; the company does not allow negative stock. Device sale P1 of 100 (to zero), device sale P2 of 10 (Q -10, NEGATIVE_STOCK_SOLD), device
-- sale P3 of 5 (Q -15), P3 cancelled (its sale_return reverses P3's sale), a receipt of 10 at 20: the return of P2 books 200 (the cancel is not a cover of P2).
create or replace function tests.test_cov_11_pos_sale_below_zero()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('cov11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p1 jsonb; p2 jsonb; p3 jsonb; o jsonb; v_cogs0 numeric;
  v_p2 uuid; v_p3 uuid;
begin
  perform tests.stk_neg_off(c, 'false');
  p1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(a, 100, 25)), 2500);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(p1)));
  return next is(tests.pos_st(o), 'posted', 'P1 sells the stock to zero');
  perform tests.as_postgres(); v_cogs0 := tests.stk_key_balance(c, 'cogs');
  p2 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(a, 10, 25)), 250);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(p2)));
  return next ok(tests.pos_st(o) = 'posted' and o -> 'results' -> 0 -> 'warnings' @> '[{"code":"NEGATIVE_STOCK_SOLD"}]'::jsonb,
                 'P2 posts 10 below zero with NEGATIVE_STOCK_SOLD');
  v_p2 := (p2 ->> 'client_uuid')::uuid;
  return next is(tests.cov_rec(tests.cov_mv('sales_invoice', v_p2, 'sale')), '10:-', '... its sale move records neg_qty 10');
  p3 := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(a, 5, 25)), 125);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(p3)));
  v_p3 := (p3 ->> 'client_uuid')::uuid;
  -- a till's sale cancelled before 20270129000001 refused it: by the function without that refusal, which is put back at once
  perform tests.as_postgres(); execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if v_doc.origin = ''pos'' then', 'if false then');
  perform tests.sinv_cancel(r, 'user', v_p3);
  perform tests.as_postgres(); execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if false then', 'if v_doc.origin = ''pos'' then');
  return next is(tests.cov_rev(tests.cov_mv('sales_invoice', v_p3, 'sale_return')), tests.cov_mv('sales_invoice', v_p3, 'sale'),
                 'P3 cancelled: its sale_return reverses P3''s sale');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), a, 10, 20);
  o := tests.cov_go(r, v_p2, jsonb_build_array(tests.sret_l(tests.sret_lid(v_p2), 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 200::numeric, 'the return of the device sale books 200 (refilled at 20; the earlier replay booked 150)');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cogs0, 0::numeric, 'COGS nets to zero for P2 (P3 is cancelled)');
  return next is(tests.cov_va(c, a), '200.00:20', 'the 10 pieces are valued 200');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
  return next ok(tests.cov_deficit_ok(c), 'the records account for the deficit');
end $$;

-- ------------------------------------------------------------------ cov_12 a reversal without a link (posted before 20270113000022) keeps the earlier replay
-- Open decision 7 (no backfill): a cost row without reverses_move_id is not a reversal, so the replay treats the inbound move as before (FIFO cover).
-- Simulated by clearing the link of the transfer-in inside this test's transaction (the guard trigger is disabled for the update only).
create or replace function tests.test_cov_12_unlinked_move_keeps_old_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cov12@x.test'); c uuid := tests.tr_k(r, 'company'); n jsonb; o jsonb; v_in uuid;
begin
  n := tests.cov_n4(r, 'CV12');
  v_in := tests.cov_mv('stock_transfer', tests.tr_k(n, 'transfer'), 'transfer_in');
  perform tests.as_postgres();
  alter table public.stock_move_costs disable trigger stock_move_costs_guard;
  update public.stock_move_costs set reverses_move_id = null, covered_qty = null where move_id = v_in;
  alter table public.stock_move_costs enable trigger stock_move_costs_guard;
  o := tests.cov_go(r, tests.tr_k(n, 'sale'), jsonb_build_array(tests.sret_l(tests.tr_k(n, 'line'), 10)), 'cash');
  return next is(tests.sret_cost(c, (o ->> 'id')::uuid), 150::numeric, 'an unlinked reversal: the earlier figure (150), as documented for moves before the migration');
  return next ok(tests.cov_inv_ok(c), 'valuation = the inventory account');
end $$;
