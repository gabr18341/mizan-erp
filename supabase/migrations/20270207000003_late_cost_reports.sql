-- T013 PR 5b, file 3: the item card tells who sees costs of the changes of cost that no move made. A new JSON key only, and only when there is something: without it each answer is, to the letter, what
-- it was. Today's app ignores the key: safe alone.
-- Decisions:
--  A. value_changes for who sees costs, on the first page; the document's number and ids for who reads purchases.
--  B. Item profitability is NOT touched here: the cost that reaches goods after they were sold comes to it in the next part (the file keeps the name it was announced with).
-- Redefined, same signature, security and grants; what is added stands between the marks T13-5b (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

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
