-- T013 PR 2: helpers of the tests of a purchase that is received later (t13_later); no test here.
-- a posted later purchase from supplier s1 into warehouse w: lines as pin_l gives them
create or replace function tests.lat_pl(r jsonb, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$ select tests.pin_pl(r, 's1', p_lines, '{"receipt_mode": "later"}'::jsonb || p_extra) $$;
create or replace function tests.lat_buy(r jsonb, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$ declare v uuid; begin v := (tests.pin_posted(r, tests.lat_pl(r, p_lines, p_extra)) ->> 'id')::uuid; perform tests.as_postgres(); return v; end $$;
-- a receipt note's payload: [[invoice line number, quantity, {more keys}?], ...]
create or replace function tests.lat_np(r jsonb, p_inv uuid, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', p_inv, 'warehouse_id', r ->> 'w',
    'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', tests.rcp_line(p_inv, (e ->> 0)::int), 'qty', e -> 1) || coalesce(e -> 2, '{}'::jsonb) order by o) from jsonb_array_elements(p_lines) with ordinality q(e, o))) || p_extra;
end $$;
create or replace function tests.lat_npost(r jsonb, p_user text, p_note jsonb)
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.receipt_note_post(tests.tr_k(r, 'company'), p_note); perform tests.as_postgres(); return v; end $$;
create or replace function tests.lat_nerr(r jsonb, p_user text, p_note jsonb)
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.receipt_note_post(%L, %L::jsonb)', r ->> 'company', p_note)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.lat_note(r jsonb, p_inv uuid, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$ begin return (tests.lat_npost(r, 'user', tests.lat_np(r, p_inv, p_lines, p_extra)) ->> 'id')::uuid; end $$;
create or replace function tests.lat_rev(r jsonb, p_note uuid, p_user text default 'user', p_req uuid default null)
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.receipt_note_reverse(tests.tr_k(r, 'company'), p_note, 'وصلت خطأ', coalesce(p_req, gen_random_uuid())); perform tests.as_postgres(); return v; end $$;
create or replace function tests.lat_rerr(r jsonb, p_note uuid, p_user text default 'user', p_reason text default 'وصلت خطأ', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.receipt_note_reverse(%L, %L, %L, %L)', r ->> 'company', p_note, p_reason, p_req)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.lat_sell(r jsonb, p_item text, p_q numeric, p_wh text default 'w')
returns uuid language plpgsql as $$
declare v jsonb;
begin
  v := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, p_item), p_q, 500)), jsonb_build_array(tests.sinv_p('cash', p_q * 500)), jsonb_build_object('warehouse_id', r ->> p_wh))));
  perform tests.as_postgres();
  return (v ->> 'id')::uuid;
end $$;
-- the figures of the worked examples: 1141 (without the fixture's other items), the item's V, Q and average, 1144
create or replace function tests.lat_fig(r jsonb, p_item text default 'x')
returns text language sql stable as $$
  select format('%s | V %s Q %s A %s | 1144 %s', trim_scale(tests.stk_key_balance(k.company_id, 'inventory') - (select coalesce(sum(o.stock_value_base), 0) from public.item_costs o where o.company_id = k.company_id and o.item_id <> k.item_id)), trim_scale(k.stock_value_base), trim_scale(tests.stk_qty(k.company_id, k.item_id)), trim_scale(k.avg_cost_base),
           trim_scale(tests.stk_key_balance(tests.tr_k(r, 'company'), 'purchases_in_transit')))
    from public.item_costs k where k.item_id = tests.tr_k(r, p_item) $$;
create or replace function tests.lat_1144(r jsonb) returns numeric language sql stable as $$ select tests.stk_key_balance(tests.tr_k(r, 'company'), 'purchases_in_transit')::numeric(20, 2) $$;
-- the first invariant of the design (§4.6) that does not hold, or null
create or replace function tests.lat_broken(r jsonb)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v text;
begin
  perform tests.as_postgres();
  if exists (select 1 from public.purchase_line_receipts x join public.purchase_line_costs k on k.line_id = x.line_id
              where x.company_id = c and (x.ordered_qty <> x.received_qty + x.short_qty + x.open_qty or (x.open_qty = 0 and k.goods_transit + k.expense_transit <> 0)
                                          or (x.received_qty = 0 and x.short_qty = 0 and (k.goods_transit <> k.goods_total or k.expense_transit <> k.expense_total)))) then return '1: the line'; end if;
  if (select count(*) from public.purchase_line_receipts where company_id = c) <> (select count(*) from public.purchase_invoice_lines l join public.purchase_invoices i on i.id = l.invoice_id where i.company_id = c and i.receipt_mode = 'later' and i.status = 'posted') then return '1: a row for each line of a posted later invoice'; end if;
  if tests.stk_key_balance(c, 'purchases_in_transit') <> (select coalesce(sum(goods_transit + expense_transit), 0) from public.purchase_line_costs where company_id = c) then return '2: 1144 ' || tests.stk_key_balance(c, 'purchases_in_transit'); end if;
  select '2: 1144 below zero on ' || q.d into v from (select e.entry_date as d, sum(sum(l.debit - l.credit)) over (order by e.entry_date) as b from public.journal_lines l join public.journal_entries e on e.id = l.entry_id join public.accounts a on a.id = l.account_id
     where l.company_id = c and a.system_key = 'purchases_in_transit' group by e.entry_date) q where q.b < 0 limit 1;
  if v is not null then return v; end if;
  if tests.stk_ledger(c) <> tests.stk_value(c) then return '3: 1141 - 1143 ' || tests.stk_ledger(c) || ' <> V ' || tests.stk_value(c); end if;
  select '3: V and A of ' || k.item_id into v from public.item_costs k where k.company_id = c and ((tests.stk_qty(c, k.item_id) = 0 and k.stock_value_base <> 0)
     or (tests.stk_qty(c, k.item_id) > 0 and abs(k.stock_value_base - tests.stk_qty(c, k.item_id) * k.avg_cost_base) > 0.01)) limit 1;
  if v is not null then return v; end if;
  if exists (select 1 from (select warehouse_id, item_id, batch_id, sum(q) as q from (select warehouse_id, item_id, batch_id, qty as q from public.stock_balances where company_id = c
               union all select warehouse_id, item_id, batch_id, - qty from public.stock_moves where company_id = c) u group by 1, 2, 3) z where q <> 0) then return '6: the balances and the moves'; end if;
  if exists (select 1 from public.purchase_line_receipts x where x.company_id = c and x.received_qty <> coalesce((select sum(m.qty) from public.stock_moves m join public.receipt_note_lines l on l.id = m.source_line_id where m.source_type = 'receipt_note' and l.invoice_line_id = x.line_id), 0)) then return '6: received and the moves'; end if;
  if exists (select 1 from public.purchase_order_lines o where o.company_id = c and exists (select 1 from public.purchase_invoice_lines l join public.purchase_invoices i on i.id = l.invoice_id where l.order_line_id = o.id and i.receipt_mode = 'later' and i.status = 'posted')
              and (o.received_qty, o.in_transit_qty) <> (select round(sum(coalesce(x.received_qty, l.base_qty)) / o.factor, 6), round(coalesce(sum(x.open_qty), 0) / o.factor, 6) from public.purchase_invoice_lines l join public.purchase_invoices i on i.id = l.invoice_id and i.status = 'posted'
                   left join public.purchase_line_receipts x on x.line_id = l.id where l.order_line_id = o.id)) then return '8: the order line'; end if;
  if exists (select 1 from public.purchase_invoice_receipts s where s.company_id = c and s.status <> (select case when sum(open_qty) = 0 then 'done' when sum(received_qty) = 0 then 'none' else 'partial' end from public.purchase_line_receipts x where x.invoice_id = s.invoice_id)) then return 'the receipt status'; end if;
  if exists (select 1 from public.journal_lines where company_id = c group by entry_id having sum(debit) <> sum(credit)) then return '9: an entry'; end if;
  return null;
end $$;
-- the whole of what a refusal must leave as it was
create or replace function tests.lat_print(r jsonb)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); t text; o text := ''; v text;
begin
  perform tests.as_postgres();
  foreach t in array array['purchase_invoices', 'purchase_invoice_lines', 'purchase_orders', 'purchase_order_lines', 'purchase_line_receipts', 'purchase_line_costs', 'purchase_invoice_receipts', 'receipt_notes', 'receipt_note_lines', 'receipt_note_line_costs',
                           'purchase_returns', 'stock_moves', 'stock_balances', 'item_costs', 'journal_entries', 'journal_lines', 'document_sequences', 'batches', 'units', 'items', 'warehouses', 'branches', 'account_mappings'] loop
    execute format('select count(*) || md5(coalesce(string_agg(x::text, '','' order by x::text), '''')) from public.%I x where company_id = $1', t) into v using c;
    o := o || t || ':' || v || ' ';
  end loop;
  return o || (select count(*) from audit.log where company_id = c);
end $$;
-- a refusal in one line: its code, then each field error as line.field/code(reason)
create or replace function tests.lat_errs(e jsonb) returns text language sql immutable as $$
  select coalesce(e ->> 'code', 'ok') || coalesce(' ' || (select string_agg(coalesce((x ->> 'line') || '.', '') || (x ->> 'field') || '/' || (x ->> 'code') || coalesce('(' || (x ->> 'reason') || ')', ''), ' ' order by o) from jsonb_array_elements(e #> '{detail,errors}') with ordinality q(x, o)), '') $$;
