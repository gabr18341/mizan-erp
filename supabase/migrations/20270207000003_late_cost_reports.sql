-- T013 PR 5b, file 3: a cost that came after the sale, in the two reports that did not know it. New JSON keys only, and only when there is something: without a late cost each answer is, to the
-- letter, what it was. Today's app shows the higher cost without the line that explains it, and ignores the key of the card: safe alone.
-- Decisions:
--  A. Item profitability: the sum of cogs_amount of item_value_shifts by item (distributions, claims, undone receipts), by its own day and branch, joins the item's cost: the ledger's 5111 of that
--     month. late_cost on the row and in the totals. An item that was not sold in the month may stand there with a quantity of 0 and a margin below zero.
--     Goods sent back to a supplier: their share of an expense goes to 5111 with the return and is not read here, as before (the accountant's answer), so what an undo gives back of it is not read
--     either. An undo beyond what its source itself had put on 5111: the smaller of that and (units of the item sent back to any supplier between the two x the source's amount a unit) is left
--     out, all of it when nothing else left; the rest is the sold units'. Exact when one kind left or the item had no other stock; with other stock and both kinds it is the convention «the returned units first».
--  B. A supplier's price credit (purchase_return) is NOT read: the accountant's answer. The trace of an undone receipt leaves the credit's part out for the same reason.
--  C. plan_cache_mode = force_custom_plan on this function alone: from the sixth call of a session the server keeps one plan for any values, and it is two to four times slower (before this file
--     too). The answer and its order are the same with any plan. The item card and the two new reports do not have the fault.
--  D. The item card: value_changes for who sees costs, on the first page; the document's number and ids for who reads purchases.
-- Redefined, same signature, security and grants; what is added stands between the marks T13-5b (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ public.report_item_profitability (latest earlier body: 20270126000005_delivery_reports.sql)
create or replace function public.report_item_profitability(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'/*T13-5b>*/ set plan_cache_mode = 'force_custom_plan'/*<T13-5b*/
as $mzprof$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  select * into v_a from private.sales_report_args(p_company_id, v_member, p_filters, 'prof');

  with inv as (
    select i.id, i.exchange_rate from public.sales_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to),
  ret as (
    select r.id, r.exchange_rate from public.sales_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_a.o_from and v_a.o_to),
/*T13-5b>*/  late as (                           -- a cost that reached goods already gone, in the month of its entry: what distributions, claims and undone receipts put on 5111 or took off it
    select z.item_id, sum(z.c) as c from (
      select h.item_id, h.cogs_amount as c from public.item_value_shifts h
       where h.company_id = p_company_id and h.source_type in ('expense_distribution', 'purchase_claim', 'receipt_note') and h.shift_date between v_a.o_from and v_a.o_to and h.branch_id = any (v_a.o_branches)
      union all                                 -- «the returned units first»: of what an undo takes off 5111 beyond the source's own, the part of units sent back to a supplier since stays out, as it did on its way in
      select h.item_id, greatest(case when o.pool_qty + o.own_transit_qty + r.came - r.q <= h.pool_qty + h.own_transit_qty then - h.cogs_amount - w.own      -- nothing else left: all of it is theirs
                                      else least(- h.cogs_amount - w.own, round(r.q * w.amount / nullif(o.received_qty + w.awaited, 0), 2)) end, 0)
        from public.item_value_shifts h
        join public.item_value_shifts o on o.source_type = h.source_type and o.source_id = h.source_id and o.item_id = h.item_id and not o.undo
        cross join lateral (select coalesce(- sum(m.qty) filter (where m.source_type = 'purchase_return'), 0) as q, coalesce(sum(m.qty) filter (where m.source_type <> 'purchase_return'), 0) as came
                              from public.stock_moves m where m.company_id = p_company_id and m.item_id = h.item_id and m.created_at > o.created_at and m.created_at < h.created_at
                                                          and m.move_type in ('purchase_return', 'purchase_receipt', 'opening', 'opening_reversal', 'manual_receipt')) r
        cross join lateral (select sum(s.amount) as amount, sum(s.open_qty) as awaited, sum(case when s.arrived_qty = 0 then 0 when v.q = 0 then s.cogs_amount else round(s.cogs_amount * (s.arrived_qty - v.q) / s.arrived_qty, 2) end) as own
                              from public.purchase_cost_spreads s join public.purchase_line_receipts x on x.company_id = s.company_id and x.line_id = s.line_id and x.item_id = h.item_id
                              cross join lateral (select coalesce(sum(n.base_qty), 0) as q      -- arrived before the source, their receipt undone before its undo: their part of its own went back with them
                                                    from public.receipt_note_lines n join public.stock_moves i on i.company_id = n.company_id and i.id = n.stock_move_id and i.created_at < o.created_at
                                                    join public.stock_moves u on u.company_id = n.company_id and u.item_id = n.item_id and u.move_type = 'purchase_return' and u.source_type = 'receipt_note' and u.source_line_id = n.id
                                                                             and u.created_at > o.created_at and u.created_at < h.created_at
                                                   where n.company_id = p_company_id and n.invoice_line_id = s.line_id) v
                             where s.company_id = p_company_id and s.source_type = h.source_type and s.source_id = h.source_id and not s.undo) w
       where h.company_id = p_company_id and h.undo and h.cogs_amount < 0 and h.source_type in ('expense_distribution', 'purchase_claim') and h.shift_date between v_a.o_from and v_a.o_to
         and h.branch_id = any (v_a.o_branches) and r.q > 0) z
     group by z.item_id having sum(z.c) <> 0),
/*<T13-5b*/  f as (
    select l.item_id, l.base_qty as q, round(l.net * inv.exchange_rate, 2) as s, 0::numeric as c
      from inv join public.sales_invoice_lines l on l.company_id = p_company_id and l.invoice_id = inv.id
    union all
    select l.item_id, - l.base_qty, - round(l.net * ret.exchange_rate, 2), 0
      from ret join public.sales_return_lines l on l.company_id = p_company_id and l.return_id = ret.id
    union all
    select m.item_id, 0, 0, - mc.cost_amount
      from inv join public.stock_moves m on m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = inv.id and m.move_type = 'sale'
      join public.stock_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id
    union all
/*T12>*/    select m.item_id, 0, 0, - mc.cost_amount                                    -- a later delivery: the cost of its reservation, and of the rest cancelled
      from inv join public.stock_reservation_moves m on m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = inv.id and m.kind = 'reserve'
      join public.stock_reservation_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id
    union all
    select m.item_id, 0, 0, - mc.cost_amount
      from ret join public.stock_reservation_moves m on m.company_id = p_company_id and m.source_type = 'sales_return' and m.source_id = ret.id and m.kind = 'release'
      join public.stock_reservation_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id
    union all/*<T12*/
    select m.item_id, 0, 0, - mc.cost_amount
      from ret join public.stock_moves m on m.company_id = p_company_id and m.source_type = 'sales_return' and m.source_id = ret.id and m.move_type = 'sale_return'
      join public.stock_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id/*T13-5b>*/
    union all select late.item_id, 0, 0, late.c from late/*<T13-5b*/),
  g as (
    select it.id, it.code, it.name_ar, sum(f.q) as q, sum(f.s) as s, sum(f.c) as c
      from f join public.items it on it.company_id = p_company_id and it.id = f.item_id
     group by it.id, it.code, it.name_ar),
  o as (select g.*/*T13-5b>*/, late.c as late/*<T13-5b*/, row_number() over (order by g.s - g.c desc, g.code collate "C") as rn from g/*T13-5b>*/ left join late on late.item_id = g.id/*<T13-5b*/)
  select coalesce(jsonb_agg(jsonb_build_object('key', o.id, 'code', o.code, 'label', o.name_ar, 'qty', o.q, 'sales', o.s, 'cost', o.c,
                                               'margin', o.s - o.c, 'margin_pct', case when o.s <> 0 then round((o.s - o.c) * 100 / o.s, 2) end)/*T13-5b>*/ || case when o.late is not null then jsonb_build_object('late_cost', o.late) else '{}'::jsonb end/*<T13-5b*/
                            order by o.rn) filter (where o.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit,
         jsonb_build_object('sales', coalesce(sum(o.s), 0), 'cost', coalesce(sum(o.c), 0), 'margin', coalesce(sum(o.s - o.c), 0),
                            'margin_pct', case when coalesce(sum(o.s), 0) <> 0 then round(sum(o.s - o.c) * 100 / sum(o.s), 2) end)/*T13-5b>*/ || case when count(o.late) > 0 then jsonb_build_object('late_cost', sum(o.late)) else '{}'::jsonb end/*<T13-5b*/
    into v_rows, v_trunc, v_totals
    from o;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzprof$;

-- ================================================================ public.report_item_card (latest earlier body: 20270126000005_delivery_reports.sql)
create or replace function public.report_item_card(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_item public.items%rowtype;
  v_base text;
  v_cost boolean;
  v_from_ts timestamptz;
  v_to_ts timestamptz;
  v_open numeric;
  v_amd timestamptz;
  v_acr timestamptz;
  v_aid uuid;
  v_rows jsonb;
  v_trunc boolean;
  v_next jsonb;
  v_in numeric;
  v_out numeric;
/*T13-5b>*/  v_changes jsonb := '{}'::jsonb;/*<T13-5b*/
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'card');
  select * into v_item from public.items i where i.company_id = p_company_id and i.id = v_a.o_item;
  select u.name_ar into v_base from public.units u where u.company_id = p_company_id and u.id = v_item.base_unit_id;
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_from_ts := v_a.o_from::timestamp at time zone v_a.o_tz;
  v_to_ts := (v_a.o_to + 1)::timestamp at time zone v_a.o_tz;
  if v_a.o_after is not null then
    v_amd := (v_a.o_after ->> 'move_date')::timestamptz;
    v_acr := (v_a.o_after ->> 'created_at')::timestamptz;
    v_aid := (v_a.o_after ->> 'id')::uuid;
  end if;

  select coalesce(sum(m.qty), 0) into v_open
    from public.stock_moves m
   where m.company_id = p_company_id and m.item_id = v_a.o_item and m.warehouse_id = any (v_a.o_wh) and m.move_date < v_from_ts;

  with w as (
    select m.id, m.move_date, m.created_at, m.move_type, m.qty, m.warehouse_id, m.batch_id, m.source_type, m.source_id
      from public.stock_moves m
     where m.company_id = p_company_id and m.item_id = v_a.o_item and m.warehouse_id = any (v_a.o_wh)
       and m.move_date >= v_from_ts and m.move_date < v_to_ts),
  r as (
    select w.*, v_open + sum(w.qty) over (order by w.move_date, w.created_at, w.id) as bal,
           sum(w.qty) filter (where w.qty > 0) over () as tin,
           - sum(w.qty) filter (where w.qty < 0) over () as tout,
           (v_amd is null or (w.move_date, w.created_at, w.id) > (v_amd, v_acr, v_aid)) as keep
      from w),
  k as (select r.*, count(*) filter (where r.keep) over (order by r.move_date, r.created_at, r.id) as rn from r)
  select coalesce(jsonb_agg(jsonb_build_object('move_id', k.id, 'move_date', k.move_date, 'created_at', k.created_at,
                     'move_type', k.move_type, 'warehouse_code', wh.code, 'batch_no', b.batch_no, 'qty', k.qty::numeric(20, 6),
                     'balance', k.bal::numeric(20, 6), 'source_type', k.source_type, 'source_id', k.source_id)
                   || case when v_cost then jsonb_build_object('unit_cost_base', c.unit_cost_base, 'cost_amount', c.cost_amount,
                                                                'cost_diff_amount', c.cost_diff_amount, 'rounding_amount', c.rounding_amount)
                           else '{}'::jsonb end
                   order by k.move_date, k.created_at, k.id) filter (where k.keep and k.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) filter (where k.keep) > v_a.o_limit,
         (array_agg(jsonb_build_object('move_date', k.move_date, 'created_at', k.created_at, 'id', k.id)
                    order by k.move_date, k.created_at, k.id) filter (where k.keep and k.rn = v_a.o_limit))[1],
         coalesce(max(k.tin), 0), coalesce(max(k.tout), 0)
    into v_rows, v_trunc, v_next, v_in, v_out
    from k
    join public.warehouses wh on wh.company_id = p_company_id and wh.id = k.warehouse_id
    left join public.batches b on b.company_id = p_company_id and b.item_id = v_a.o_item and b.id = k.batch_id
    left join public.stock_move_costs c on v_cost and c.company_id = p_company_id and c.move_id = k.id;/*T13-5b>*/
  -- changes of the item's value without a move: a cost distributed, a claim, a price credit, each with its undo; the first page alone, the last 200. The trace of an undone receipt
  -- (`receipt_note`) is none of them: it moved nothing on stock, and the receipt is a move above
  if v_cost and v_a.o_after is null then
    select case when count(*) > 0 then jsonb_build_object('value_changes', jsonb_agg(jsonb_build_object('date', h.shift_date, 'source_type', h.source_type, 'undo', h.undo, 'amount', h.inventory_amount,
               'avg_before', h.avg_before, 'avg_after', h.avg_after) || case when h.opens then jsonb_build_object('source_id', h.source_id, 'number', coalesce(d.number, q.number, x.number),
               'invoice_id', coalesce(d.invoice_id, q.invoice_id, x.original_invoice_id)) else '{}'::jsonb end order by h.created_at, h.id)) else '{}'::jsonb end into v_changes
      from (select s.*, private.has_permission(p_company_id, 'purchases.invoice.post') or private.has_permission(p_company_id, 'purchases.order.create') as opens from public.item_value_shifts s
             where s.company_id = p_company_id and s.item_id = v_a.o_item and s.source_type in ('expense_distribution', 'purchase_claim', 'purchase_return') and s.inventory_amount <> 0
               and s.shift_date between v_a.o_from and v_a.o_to and private.can_access_branch(p_company_id, s.branch_id) order by s.created_at desc, s.id desc limit 200) h
      left join private.expense_distributions d on h.source_type = 'expense_distribution' and d.company_id = p_company_id and d.id = h.source_id
      left join public.purchase_claims q on h.source_type = 'purchase_claim' and q.company_id = p_company_id and q.id = h.source_id
      left join public.purchase_returns x on h.source_type = 'purchase_return' and x.company_id = p_company_id and x.id = h.source_id;
  end if;/*<T13-5b*/

  return jsonb_build_object('item', jsonb_build_object('id', v_item.id, 'code', v_item.code, 'name_ar', v_item.name_ar, 'base_unit', v_base),
    'from', v_a.o_from, 'to', v_a.o_to,/*T12>*/
    'now', (select jsonb_build_object('physical', x.p::numeric(20, 6), 'reserved', x.r::numeric(20, 6), 'available', (x.p - x.r)::numeric(20, 6))
              from (select (select coalesce(sum(sb.qty), 0) from public.stock_balances sb where sb.company_id = p_company_id and sb.item_id = v_a.o_item and sb.warehouse_id = any (v_a.o_wh)) as p,
                           (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = v_a.o_item and sr.warehouse_id = any (v_a.o_wh)) as r) x),/*<T12*/ 'opening', jsonb_build_object('qty', v_open::numeric(20, 6)), 'rows', v_rows,
    'totals', jsonb_build_object('in', v_in::numeric(20, 6), 'out', v_out::numeric(20, 6), 'closing', (v_open + v_in - v_out)::numeric(20, 6)),
    'cost_visible', v_cost, 'truncated', v_trunc, 'next', case when v_trunc then v_next end)/*T13-5b>*/ || v_changes/*<T13-5b*/;
end $$;
