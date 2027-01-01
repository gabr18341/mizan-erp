-- T013 PR 5a: helpers of the tests of a claim that asks for the freight too, and of the trace of an undone receipt (t13_claim_freight); no test here. In plpgsql, for what they use is
-- in files read after this one.
-- an import in dollars, received later, from s2: lines as pin_l gives them
create or replace function tests.frt_buy(r jsonb, p_lines jsonb, p_rate numeric default 2500, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
declare v uuid;
begin
  v := tests.lat_buy(r, p_lines, jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', p_rate) || p_extra);
  perform tests.imp_set(r, v, '{"is_import": true, "incoterm": "CIF"}'); perform tests.as_postgres(); return v;
end $$;
-- the key of a claim with its freight
create or replace function tests.frt_with(p_extra jsonb default '{}'::jsonb) returns jsonb language sql immutable as $$ select '{"includes_expenses": true}'::jsonb || p_extra $$;
-- an expense distributed whole over one shipment
create or replace function tests.frt_exp(r jsonb, p_inv uuid, p_amount numeric, p_basis text default 'quantity') returns uuid language plpgsql as $$ begin return (select tests.dst_new(r, p_inv, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', p_amount), null, p_basis)))); end $$;
-- what a claim's row says: goods, freight, its pounds; what is open of all, of the freight, of the pounds; its state
create or replace function tests.frt_row(p_claim uuid) returns text language sql stable as $$
  select format('%s + %s = %s | %s %s %s | %s %s', goods_amount, freight_amount, amount_base, open_amount, open_freight, open_base, status, includes_expenses) from public.purchase_claims where id = p_claim $$;
-- 1144, 1156, 5113, 5515
create or replace function tests.frt_4(r jsonb) returns text language plpgsql stable as $$ begin return (select concat_ws(' ', tests.clm_bal(r, 'purchases_in_transit'), tests.clm_bal(r, 'supplier_claims'), tests.clm_bal(r, 'inventory_loss'), tests.clm_bal(r, 'rounding'))); end $$;
-- the trace rows of undone receipts: item's units, on stock, on the cost of sales
create or replace function tests.frt_trace(p_note uuid) returns text language sql stable as $$
  select string_agg(concat_ws(' ', trim_scale(received_qty), received_amount, inventory_amount, cogs_amount, trim_scale(kept_qty + pool_qty + own_transit_qty), coalesce(avg_before, avg_after), undo), ', ' order by cogs_amount) from public.item_value_shifts where source_type = 'receipt_note' and source_id = p_note $$;
-- FOR IMPORTS ONLY (no line tax), so it is no part of the shared invariants: on a local purchase with a taxed and an untaxed line and a price credit right code reads red. And it cannot see a
-- missing trace on an invoice with a price credit: example 7's second case (frx_07) pins that.
-- late cost on the cost of sales: the changes of value = the entries of 5111 that distributions, claims, their mirrors and adjustments and undone receipts made. The notes of an invoice that has a
-- price credit are out of BOTH sides (an undone receipt gives the credit's part back too, and the trace leaves it out on purpose), and so are the cents that a claim after a credit puts there itself
create or replace function tests.late_broken(r jsonb) returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); a numeric; b numeric;
begin
  perform tests.as_postgres();
  select coalesce(sum(h.cogs_amount), 0) into a from public.item_value_shifts h where h.company_id = c and h.source_type in ('expense_distribution', 'purchase_claim', 'receipt_note')
     and not exists (select 1 from public.receipt_notes n join public.purchase_returns x on x.original_invoice_id = n.invoice_id and x.kind = 'price_credit' where h.source_type = 'receipt_note' and n.id = h.source_id);
  select coalesce(sum(l.debit - l.credit), 0) into b from public.journal_lines l join public.accounts ac on ac.id = l.account_id and ac.system_key = 'cogs' join public.journal_entries e on e.id = l.entry_id left join public.journal_entries m on m.id = e.reversal_of
   where l.company_id = c and (coalesce(m.source_type, e.source_type) in ('expense_distribution', 'expense_distribution_adjust', 'purchase_claim', 'purchase_claim_adjust')
      or (e.source_type = 'receipt_note_adjust' and not exists (select 1 from public.receipt_notes n join public.purchase_returns x on x.original_invoice_id = n.invoice_id and x.kind = 'price_credit' where n.id = e.source_id)));
  return case when a <> b then format('late cost: the changes of value say %s, 5111 %s', a, b) end;
end $$;

-- example 2 of the spec, as far as the second claim (both open): {r, inv, ea, eb, k1, k2, fc: the freight's supplier, c0, l0, st0}; each step is checked by frx_01 through the steps kept in `s`
create or replace function tests.frt_ex1(p_email text) returns jsonb language plpgsql as $$
declare r jsonb := tests.dst_co(p_email); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); p uuid := tests.tr_k(r, 'piece'); v uuid; e1 uuid; e2 uuid; e3 uuid; s jsonb := '{}'; d date := tests.dd_today(); x uuid; f jsonb;
begin
  r := r || jsonb_build_object('ea', tests.stk_item(c, u, p, 'FRA'), 'eb', tests.stk_item(c, u, p, 'FRB')); perform tests.as_postgres();
  r := r || jsonb_build_object('c0', tests.dst_bal(r, '5111'), 'l0', tests.clm_bal(r, 'inventory_loss'), 'st0', tests.clm_bal(r, 'inventory'));
  perform tests.dst_jv(r, '[["1111", 5000000]]'); perform tests.exp_rate(r, 2550, 9);
  perform tests.tr_stock(r, 'w', 'ea', 20, 30000); perform tests.as_postgres();
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'ea'), 100, 10), tests.pin_l(tests.tr_k(r, 'eb'), 50, 40)), 2500, jsonb_build_object('invoice_date', d - 6));
  r := r || jsonb_build_object('inv', v, 'fc', tests.exp_sup(r, 'شركة الشحن', 'USD'));
  f := tests.exp_new(r, '5122', 600, tests.exp_to(r, tests.tr_k(r, 'fc')), jsonb_build_object('expense_date', d - 5)); e1 := tests.dst_lid((f ->> 'entry_id')::uuid, '5122'); s := s || jsonb_build_object('freight', tests.exp_e(f));
  e2 := tests.dst_lid((tests.exp_new(r, '5125', 250000, tests.exp_box(r, 'box')) ->> 'entry_id')::uuid, '5125'); e3 := tests.dst_lid((tests.exp_new(r, '5121', 900000, tests.exp_box(r, 'box')) ->> 'entry_id')::uuid, '5121');
  x := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e1, null, 'weight'), jsonb_build_array(e2, null, 'weight'), jsonb_build_array(e3, null, 'value')),
    jsonb_build_object('weights', jsonb_build_array(jsonb_build_object('invoice_line_id', tests.rcp_line(v, 1), 'weight_kg', 200), jsonb_build_object('invoice_line_id', tests.rcp_line(v, 2), 'weight_kg', 300))));
  s := s || jsonb_build_object('distributed', tests.dst_e(x), 'f1', tests.frt_fig(r));
  x := tests.lat_note(r, v, '[[1, 60], [2, 30]]'); s := s || jsonb_build_object('n1', (select tests.clm_entry(journal_entry_id) from public.receipt_notes where id = x), 'f2', tests.frt_fig(r));
  perform tests.lat_sell(r, 'ea', 50); perform tests.lat_sell(r, 'eb', 10); s := s || jsonb_build_object('f3', tests.frt_fig(r));
  x := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_lid((tests.exp_new(r, '5123', 300000, tests.exp_box(r, 'box')) ->> 'entry_id')::uuid, '5123'), null, 'value'))); s := s || jsonb_build_object('late', tests.dst_e(x), 'f4', tests.frt_fig(r));
  x := tests.lat_note(r, v, '[[1, 35], [2, 18]]'); s := s || jsonb_build_object('n2', (select tests.clm_entry(journal_entry_id) from public.receipt_notes where id = x), 'f5', tests.frt_fig(r));
  x := tests.clm_new(r, v, '[[1, 5]]'); r := r || jsonb_build_object('k1', x); s := s || jsonb_build_object('c1', tests.clx_e(x), 'f6', tests.frt_fig(r));
  f := tests.clm_post(r, tests.clm_pl(v, '[[2, 2, {"reason": "damaged"}]]', tests.frt_with())); x := (f ->> 'id')::uuid; r := r || jsonb_build_object('k2', x);
  s := s || jsonb_build_object('c2', tests.clx_e(x), 'f7', tests.frt_fig(r), 'a2', f - 'id' - 'entry_id' - 'branch_id' - 'invoice_id' - 'lines');
  return r || jsonb_build_object('s', s);
end $$;
-- 1144; A and B: value, average; 5111 since the start
create or replace function tests.frt_fig(r jsonb) returns text language plpgsql stable as $$ begin return (select concat_ws(' | ', tests.clm_bal(r, 'purchases_in_transit'), (select trim_scale(stock_value_base) || ' ' || trim_scale(round(avg_cost_base, 3)) from public.item_costs where item_id = tests.tr_k(r, 'ea')),
    coalesce((select trim_scale(stock_value_base) || ' ' || trim_scale(round(avg_cost_base, 3)) from public.item_costs where item_id = tests.tr_k(r, 'eb')), '-'), trim_scale(tests.dst_bal(r, '5111') - (r ->> 'c0')::numeric))); end $$;
-- «returns» of the purchases summary of today
create or replace function tests.frt_returns(r jsonb) returns numeric language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, 'user')); v := public.report_purchases_summary(tests.tr_k(r, 'company'), jsonb_build_object('from', tests.dd_today(), 'to', tests.dd_today())); perform tests.as_postgres();
  return trim_scale((v #>> '{totals,returns}')::numeric); end $$;
