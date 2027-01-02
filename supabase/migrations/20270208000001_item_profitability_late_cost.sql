-- T013 PR 5c: a cost that came after the sale, in item profitability. One body, same signature, security and grants. New JSON keys only, and only when there is something: without a late cost each
-- answer is, to the letter, what it was. Today's app shows the higher cost without the line that explains it: safe alone.
-- Decisions:
--  A. The sum of cogs_amount of item_value_shifts by item (distributions, claims, undone receipts), by its own day and branch, joins the item's cost. late_cost on the row and in the totals. An item
--     that was not sold in the month may stand there with a quantity of 0 and a margin below zero.
--     Goods sent back to a supplier: their share of an expense goes to 5111 with the return and is not read here, as before (the accountant's answer), so what an undo gives back of it is not read
--     either: «the returned units first». Of an undo beyond what its source itself had put on 5111: units of the item sent back to any supplier between the two x the source's amount a unit, never less
--     than their share of the units that left nor more than there is, and all of it when nothing else left. The rest is the sold units'. Where it is not exact: docs/ops/apply-t013-5c.md §5.
--  B. A supplier's price credit (purchase_return) is NOT read: the accountant's answer. The trace of an undone receipt leaves the credit's part out for the same reason.
--  C. plan_cache_mode = force_custom_plan on this function alone: from the sixth call of a session the server keeps one plan for any values, and it is two to four times slower (before this file
--     too). The answer and its order are the same with any plan.
-- What is added stands between the marks T13-5c (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ public.report_item_profitability (latest earlier body: 20270126000005_delivery_reports.sql)
create or replace function public.report_item_profitability(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'/*T13-5c>*/ set plan_cache_mode = 'force_custom_plan'/*<T13-5c*/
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
/*T13-5c>*/  late as (                           -- a cost that reached goods already gone, in the month of its entry: what distributions, claims and undone receipts put on 5111 or took off it
    select z.item_id, sum(z.c) as c from (
      select h.item_id, h.cogs_amount as c from public.item_value_shifts h
       where h.company_id = p_company_id and h.source_type in ('expense_distribution', 'purchase_claim', 'receipt_note') and h.shift_date between v_a.o_from and v_a.o_to and h.branch_id = any (v_a.o_branches)
      union all                                 -- «the returned units first»: of what an undo takes off 5111 beyond the source's own, the part of units sent back to a supplier since stays out, as it did on its way in
      select h.item_id, greatest(case when o.pool_qty + o.own_transit_qty + r.came - r.q <= h.pool_qty + h.own_transit_qty then - h.cogs_amount - w.own      -- nothing else left: all of it is theirs
                                      else least(- h.cogs_amount - w.own, greatest(round(r.q * w.amount / nullif(o.received_qty + w.awaited, 0), 2),      -- never less than their share of the units that left
                                             round((- h.cogs_amount - w.own) * r.q / (o.pool_qty + o.own_transit_qty + r.came - h.pool_qty - h.own_transit_qty), 2))) end, 0)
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
/*<T13-5c*/  f as (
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
      join public.stock_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id/*T13-5c>*/
    union all select late.item_id, 0, 0, late.c from late/*<T13-5c*/),
  g as (
    select it.id, it.code, it.name_ar, sum(f.q) as q, sum(f.s) as s, sum(f.c) as c
      from f join public.items it on it.company_id = p_company_id and it.id = f.item_id
     group by it.id, it.code, it.name_ar),
  o as (select g.*/*T13-5c>*/, late.c as late/*<T13-5c*/, row_number() over (order by g.s - g.c desc, g.code collate "C") as rn from g/*T13-5c>*/ left join late on late.item_id = g.id/*<T13-5c*/)
  select coalesce(jsonb_agg(jsonb_build_object('key', o.id, 'code', o.code, 'label', o.name_ar, 'qty', o.q, 'sales', o.s, 'cost', o.c,
                                               'margin', o.s - o.c, 'margin_pct', case when o.s <> 0 then round((o.s - o.c) * 100 / o.s, 2) end)/*T13-5c>*/ || case when o.late is not null then jsonb_build_object('late_cost', o.late) else '{}'::jsonb end/*<T13-5c*/
                            order by o.rn) filter (where o.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit,
         jsonb_build_object('sales', coalesce(sum(o.s), 0), 'cost', coalesce(sum(o.c), 0), 'margin', coalesce(sum(o.s - o.c), 0),
                            'margin_pct', case when coalesce(sum(o.s), 0) <> 0 then round(sum(o.s - o.c) * 100 / sum(o.s), 2) end)/*T13-5c>*/ || case when count(o.late) > 0 then jsonb_build_object('late_cost', sum(o.late)) else '{}'::jsonb end/*<T13-5c*/
    into v_rows, v_trunc, v_totals
    from o;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzprof$;
