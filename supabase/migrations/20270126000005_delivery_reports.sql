-- T012 file 5 of 7: the reports, the alerts and the till read the reserved and the available beside the physical. New JSON keys only; with nothing reserved every
-- figure is what it was, so this file is safe alone (the app of before ignores the keys).
--   report_stock_balances    + reserved, available: of the item in the warehouse (a reservation names no batch, so the rows of its batches repeat them)
--   report_stock_valuation   value = the available's (1141 - 1143); + reserved, available; totals + reserved_value (what 1143 holds of these warehouses)
--   report_item_card         + now {physical, reserved, available}; a delivery is a move of the card at its invoice's cost
--   report_low_stock, alerts_counts, purchase_order_from_shortages: judged on the available
--   report_negative_stock    + the items sold beyond what is here though no balance is below zero; + reserved, available
--   report_item_profitability, report_slow_moving: a 'later' invoice's cost and sale come from its reservation
--   report_stock_slips       a delivery note is a slip of its own (source delivery_note), a later invoice's slips are its notes', and an immediate invoice's slip
--                            carries the number of its note
--   pos_bootstrap            the till sells the available
set local lock_timeout = '5s';

-- ================================================================ public.report_stock_balances (latest earlier body: 20270123000017_stock_report_brand.sql)
create or replace function public.report_stock_balances(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_rows jsonb;
  v_trunc boolean;
  v_next jsonb;
/*T12>*/  v_held uuid[];/*<T12*/
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'bal');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

/*T12>*/  -- the rows shown because of what is reserved, found from the reservations (few) and not from the balances (many). A row that names no batch stands only alone
  select coalesce(array_agg(sb.id), '{}') into v_held
    from public.stock_reserved sr
    join public.stock_balances sb on sb.company_id = sr.company_id and sb.warehouse_id = sr.warehouse_id and sb.item_id = sr.item_id
    cross join lateral (select sum(x2.qty) as q, bool_or(x2.qty <> 0) as some, count(*) as n from public.stock_balances x2
                         where x2.company_id = sr.company_id and x2.warehouse_id = sr.warehouse_id and x2.item_id = sr.item_id) a
   where sr.company_id = p_company_id and sr.qty > 0 and sr.warehouse_id = any (v_a.o_wh) and (v_a.o_item is null or sr.item_id = v_a.o_item)
     and not a.some and (sb.batch_id is not null or a.n = 1);/*<T12*/
/*T12 was "  select coalesce(jsonb_agg(x.j order by x.ord) filter"*/  select coalesce(jsonb_agg(x.j || (select jsonb_build_object('reserved', rs.q::numeric(20, 6), 'available', (tq.q - rs.q)::numeric(20, 6))
             from (select (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = x.item_id and sr.warehouse_id = x.warehouse_id) as q) rs,
                  (select sum(x2.qty) as q from public.stock_balances x2 where x2.company_id = p_company_id and x2.warehouse_id = x.warehouse_id and x2.item_id = x.item_id) tq)
           order by x.ord) filter/*<T12*/ (where x.ord <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit,
         (array_agg(x.nxt order by x.ord) filter (where x.ord = v_a.o_limit))[1]
    into v_rows, v_trunc, v_next
    from (
      select row_number() over (order by i.code, w.code, coalesce(b.batch_no, '')) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'warehouse_id', w.id, 'warehouse_code', w.code,
               'warehouse_name', w.name_ar, 'batch_id', sb.batch_id, 'batch_no', b.batch_no, 'expiry_date', b.expiry_date,
               'qty', sb.qty::numeric(20, 6), 'base_unit', bu.name_ar, 'display_unit', coalesce(d.uname, bu.name_ar),
               'display_qty', trim_scale(round(sb.qty / coalesce(d.factor, 1), 6))) as j,
             jsonb_build_object('code', i.code, 'warehouse_code', w.code, 'batch_no', coalesce(b.batch_no, '')) as nxt/*T12>*/, sb.warehouse_id, sb.item_id/*<T12*/
        from public.stock_balances sb
        join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
        left join public.batches b on b.company_id = sb.company_id and b.item_id = sb.item_id and b.id = sb.batch_id
        left join public.units bu on bu.company_id = i.company_id and bu.id = i.base_unit_id
        left join lateral (
          select u2.name_ar as uname, iu.factor
            from public.item_units iu
            join public.units u2 on u2.company_id = iu.company_id and u2.id = iu.unit_id
           where iu.company_id = sb.company_id and iu.item_id = sb.item_id and iu.factor <= abs(sb.qty)
           order by iu.factor desc, iu.id limit 1) d on true
       where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh)
         and (v_a.o_zero or sb.qty <> 0/*T12>*/ or sb.id = any (v_held)/*<T12*/)
         and (v_a.o_item is null or sb.item_id = v_a.o_item)
         and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
         and (v_a.o_after is null
              or (i.code, w.code, coalesce(b.batch_no, '')) > (v_a.o_after ->> 'code', v_a.o_after ->> 'warehouse_code', v_a.o_after ->> 'batch_no'))
       order by i.code, w.code, coalesce(b.batch_no, '')
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('rows', v_rows, 'truncated', v_trunc, 'next', case when v_trunc then v_next end);
end $$;

-- ================================================================ public.report_stock_valuation (latest earlier body: 20270123000017_stock_report_brand.sql)
create or replace function public.report_stock_valuation(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_rows jsonb;
  v_trunc boolean;
  v_next jsonb;
  v_value numeric;
  v_items bigint;
  v_transit numeric;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'val');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

  with s as (
    select sb.item_id, sum(sb.qty) as qty/*T12>*/, (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = sb.item_id and sr.warehouse_id = any (v_a.o_wh)) as rq/*<T12*/
      from public.stock_balances sb
      join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
     where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh)
       and (v_a.o_item is null or sb.item_id = v_a.o_item)
       and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
     group by sb.item_id),
  ids as (
    select s.item_id from s
    union
    select ic.item_id from public.item_costs ic
      join public.items i on i.company_id = ic.company_id and i.id = ic.item_id
     where v_a.o_whole and ic.company_id = p_company_id and ic.stock_value_base <> 0
       and (v_a.o_item is null or ic.item_id = v_a.o_item)
       and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/),
  q as (
    select i.id as item_id, i.code, i.name_ar, coalesce(s.qty, 0) as qty,/*T12>*/ coalesce(s.rq, 0) as rq,/*<T12*/ coalesce(ic.avg_cost_base, 0) as avg,
           case when v_a.o_whole then coalesce(ic.stock_value_base, 0)
                else /*T12 was "round(coalesce(s.qty, 0) * coalesce(ic.avg_cost_base, 0), 2) end as val"*/round((coalesce(s.qty, 0) - coalesce(s.rq, 0)) * coalesce(ic.avg_cost_base, 0), 2) end as val/*<T12*/
      from ids
      join public.items i on i.company_id = p_company_id and i.id = ids.item_id
      left join s on s.item_id = ids.item_id
      left join public.item_costs ic on ic.company_id = p_company_id and ic.item_id = ids.item_id),
  t as (
    select q.*, sum(q.val) over () as tv, count(*) over () as tc,
           (v_a.o_after is null or q.code > (v_a.o_after ->> 'code')) as keep
      from q where q.qty <> 0 or q.val <> 0/*T12>*/ or q.rq <> 0/*<T12*/),
  r as (select t.*, count(*) filter (where t.keep) over (order by t.code) as rn from t)
  select coalesce(jsonb_agg(jsonb_build_object('item_id', r.item_id, 'code', r.code, 'name_ar', r.name_ar, 'qty', r.qty::numeric(20, 6),
                                               'avg_cost_base', r.avg, 'value', r.val::numeric(20, 2)/*T12>*/, 'reserved', r.rq::numeric(20, 6), 'available', (r.qty - r.rq)::numeric(20, 6)/*<T12*/) order by r.code)
                    filter (where r.keep and r.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) filter (where r.keep) > v_a.o_limit,
         (array_agg(jsonb_build_object('code', r.code) order by r.code) filter (where r.keep and r.rn = v_a.o_limit))[1],
         coalesce(max(r.tv), 0), coalesce(max(r.tc), 0)
    into v_rows, v_trunc, v_next, v_value, v_items
    from r;

  v_totals := jsonb_build_object('value', v_value::numeric(20, 2), 'items', v_items);
/*T12>*/  -- what customers have bought and not taken: in 1141 still, taken off by 1143, and no part of the value above
  v_totals := v_totals || jsonb_build_object('reserved_value', (
    select coalesce(sum(k.reserved_value), 0) from public.sales_line_reservations r2
      join public.sales_line_reservation_costs k on k.company_id = r2.company_id and k.line_id = r2.line_id
      join public.items i on i.company_id = r2.company_id and i.id = r2.item_id
     where r2.company_id = p_company_id and r2.reserved_qty > 0 and r2.warehouse_id = any (v_a.o_wh) and (v_a.o_item is null or r2.item_id = v_a.o_item)
       and (v_a.o_cats is null or i.category_id = any (v_a.o_cats)) and (v_brand is null or lower(i.brand) = v_brand)));/*<T12*/
  if v_a.o_whole then
    -- what the open (sent, not received) transfers carry: outside the item value, inside goods_in_transit
    select coalesce(sum(c.cost_amount), 0) into v_transit
      from public.stock_transfers t
      join public.stock_transfer_line_costs c on c.company_id = t.company_id and c.transfer_id = t.id
      join public.stock_transfer_lines l on l.company_id = c.company_id and l.id = c.line_id
     where t.company_id = p_company_id and t.status = 'sent'
       and (v_a.o_item is null or l.item_id = v_a.o_item)
       and (v_a.o_cats is null or exists (select 1 from public.items i where i.company_id = l.company_id and i.id = l.item_id
                                            and i.category_id = any (v_a.o_cats)))/*T9-B>*/
       and (v_brand is null or exists (select 1 from public.items i where i.company_id = l.company_id and i.id = l.item_id and lower(i.brand) = v_brand))/*<T9-B*/;
    v_totals := v_totals || jsonb_build_object('in_transit_value', v_transit);
  end if;

  return jsonb_build_object('exact', v_a.o_whole, 'rows', v_rows, 'truncated', v_trunc, 'next', case when v_trunc then v_next end,
                            'totals', v_totals);
end $$;

-- ================================================================ public.report_item_card (latest earlier body: 20261218000011_inv_imports_reports.sql)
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
    left join public.stock_move_costs c on v_cost and c.company_id = p_company_id and c.move_id = k.id;

  return jsonb_build_object('item', jsonb_build_object('id', v_item.id, 'code', v_item.code, 'name_ar', v_item.name_ar, 'base_unit', v_base),
    'from', v_a.o_from, 'to', v_a.o_to,/*T12>*/
    'now', (select jsonb_build_object('physical', x.p::numeric(20, 6), 'reserved', x.r::numeric(20, 6), 'available', (x.p - x.r)::numeric(20, 6))
              from (select (select coalesce(sum(sb.qty), 0) from public.stock_balances sb where sb.company_id = p_company_id and sb.item_id = v_a.o_item and sb.warehouse_id = any (v_a.o_wh)) as p,
                           (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = v_a.o_item and sr.warehouse_id = any (v_a.o_wh)) as r) x),/*<T12*/ 'opening', jsonb_build_object('qty', v_open::numeric(20, 6)), 'rows', v_rows,
    'totals', jsonb_build_object('in', v_in::numeric(20, 6), 'out', v_out::numeric(20, 6), 'closing', (v_open + v_in - v_out)::numeric(20, 6)),
    'cost_visible', v_cost, 'truncated', v_trunc, 'next', case when v_trunc then v_next end);
end $$;

-- ================================================================ public.report_low_stock (latest earlier body: 20270123000017_stock_report_brand.sql)
create or replace function public.report_low_stock(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_rows jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'low');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_rows, v_trunc
    from (
      select row_number() over (order by u.code, u.level, u.wcode) as ord,
             jsonb_build_object('item_id', u.item_id, 'code', u.code, 'name_ar', u.name_ar, 'level', u.level, 'warehouse_code', u.wcode,
                                'min_stock', u.mn::numeric(20, 6), 'qty', u.q::numeric(20, 6), 'shortage', (u.mn - u.q)::numeric(20, 6)) as j
        from (
          select i.id as item_id, i.code, i.name_ar, 'item' as level, null::text as wcode, i.min_stock as mn, coalesce(sum(sb.qty), 0)/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = any (v_a.o_wh))/*<T12*/ as q
            from public.items i
            left join public.stock_balances sb on sb.company_id = i.company_id and sb.item_id = i.id and sb.warehouse_id = any (v_a.o_wh)
           where v_a.o_whole and i.company_id = p_company_id and i.is_active and i.kind = 'stock' and i.min_stock > 0
             and (v_a.o_item is null or i.id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
           group by i.id
          /*T12 was "having coalesce(sum(sb.qty), 0) < i.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = any (v_a.o_wh)) < i.min_stock/*<T12*/
          union all
          select i.id, i.code, i.name_ar, 'warehouse', w.code, s.min_stock, coalesce(sum(sb.qty), 0)/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = w.id)/*<T12*/
            from public.item_warehouse_settings s
            join public.items i on i.company_id = s.company_id and i.id = s.item_id
            join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
            left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
           where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
             and (v_a.o_item is null or i.id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
           group by i.id, w.id, s.min_stock
          /*T12 was "having coalesce(sum(sb.qty), 0) < s.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = w.id) < s.min_stock/*<T12*/) u
       order by u.code, u.level, u.wcode
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('item_level', v_a.o_whole, 'rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.alerts_counts (latest earlier body: 20270123000021_supplier_invoice_date.sql)
create or replace function public.alerts_counts(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql volatile security definer set search_path = '' set statement_timeout = '10s'
as $mzalerts$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_role text;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_inv boolean;
  v_ar boolean;
  v_ap boolean;
  v_scope uuid[];
  v_nall int;
  v_arg uuid[];
  v_today date;
  v_a record;
  v_n int;
  v_out jsonb := jsonb_build_object('as_of', now());
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- D. the filters
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k <> 'branch_ids' then
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- B. the rights: the caller's effective permissions (my_effective_permissions' source) and the reports' own tests
  select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  v_inv := exists (select 1
                     from (select rp.permission from public.role_permissions rp where rp.role_code = v_role
                           union
                           select o.permission from public.company_role_overrides o where o.company_id = p_company_id and o.role_code = v_role) p
                    where (p.permission like 'inventory.%' or p.permission = 'pos.use')
                      and private.role_grants(p_company_id, v_role, p.permission));
  v_ar := private.has_permission(p_company_id, 'sales.customers.view');
  v_ap := (private.has_permission(p_company_id, 'purchases.payment.post') or private.has_permission(p_company_id, 'purchases.suppliers.manage'))
          and private.has_permission(p_company_id, 'inventory.cost.view');

  -- low_stock, expiry: the inventory reports' scope (their own helper) and their statements, counted (stop at 1000, decision E)
  if v_inv then
    select * into v_a from private.inv_report_args(p_company_id, v_member,
      case when v_req is null then '{}'::jsonb else jsonb_build_object('branch_ids', to_jsonb(v_req)) end, 'low');

    select count(*)::int into v_n from (
      select 1
        from public.items i
        left join public.stock_balances sb on sb.company_id = i.company_id and sb.item_id = i.id and sb.warehouse_id = any (v_a.o_wh)
       where v_a.o_whole and i.company_id = p_company_id and i.is_active and i.kind = 'stock' and i.min_stock > 0
       group by i.id
      /*T12 was "having coalesce(sum(sb.qty), 0) < i.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = any (v_a.o_wh)) < i.min_stock/*<T12*/
      union all
      select 1
        from public.item_warehouse_settings s
        join public.items i on i.company_id = s.company_id and i.id = s.item_id
        join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
        left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
       where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
       group by i.id, w.id, s.min_stock
      /*T12 was "having coalesce(sum(sb.qty), 0) < s.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = w.id) < s.min_stock/*<T12*/
       limit 1000) x;
    v_out := v_out || jsonb_build_object('low_stock', v_n);

    select count(*)::int into v_n from (
      select 1
        from public.batches b
        join public.items i on i.company_id = b.company_id and i.id = b.item_id
        join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
       where b.company_id = p_company_id and b.expiry_date is not null
         and b.expiry_date <= v_a.o_today + i.expiry_alert_days
         and sb.warehouse_id = any (v_a.o_wh) and sb.qty > 0
       limit 1000) x;
    v_out := v_out || jsonb_build_object('expiry', v_n);
  end if;

  if not (v_ar or v_ap) then
    return v_out;
  end if;

  -- C. the agings' scope: the caller's branches of this company, then the requested ones inside them; null = every branch
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;
  v_arg := case when cardinality(v_scope) = v_nall then null else v_scope end;
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;

  -- ar_overdue: report_ar_aging's customers (all branches, or one of the scope) with an overdue item
  if v_ar then
    select count(*)::int into v_n
      from (select o.customer_id
              from private.customer_open_items(p_company_id, null, v_arg) o
             where o.kind <> 'credit' and o.owed > 0
               and not (o.kind = 'debit' and o.due_date is null)              -- O38: never overdue
               and v_today - coalesce(o.due_date, o.doc_date) >= 1
             group by o.customer_id) x
      join public.customers c on c.company_id = p_company_id and c.id = x.customer_id
     where c.all_branches or exists (select 1 from public.customer_branches cb
                                      where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope));
    v_out := v_out || jsonb_build_object('ar_overdue', v_n);
  end if;

  -- ap_overdue: report_ap_aging's suppliers (company-wide) with an overdue item
  if v_ap then
    select count(*)::int into v_n
      from (select o.supplier_id
              from private.supplier_open_items(p_company_id, null, v_arg) o/*T9-C>*/
              left join public.purchase_invoices ki on o.kind = 'invoice' and ki.company_id = p_company_id and ki.id = o.doc_id/*<T9-C*/
             where o.kind <> 'advance' and o.owed > 0
               and not (o.kind = 'credit' and o.due_date is null)             -- a credit line without a due date never falls due
               and v_today - coalesce(/*T9-C>*/ki.known_due_date, /*<T9-C*/o.due_date, o.doc_date) >= 1
             group by o.supplier_id) x
      join public.suppliers s on s.company_id = p_company_id and s.id = x.supplier_id;
    v_out := v_out || jsonb_build_object('ap_overdue', v_n);
  end if;

  return v_out;
end $mzalerts$;

-- ================================================================ public.purchase_order_from_shortages (latest earlier body: 20270123000016_purchase_item_rules.sql)
create or replace function public.purchase_order_from_shortages(p_company_id uuid, p_warehouse_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpo_short$
declare
  v_uid uuid := auth.uid();
  v_wh public.warehouses%rowtype;
  v_tz text;
  v_today date;
  v_short jsonb;
/*T9-B>*/  v_np jsonb;   -- the short items that are not bought/*<T9-B*/
  v_s record;
  v_doc public.purchase_orders%rowtype;
  v_orders jsonb := '[]'::jsonb;
  v_n int;
begin
  perform private.authorize(p_company_id, 'purchases.order.create');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_warehouse_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'required')))::text;
  end if;
  select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = p_warehouse_id for key share;
  if not found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'not_found')))::text;
  end if;
  if v_wh.kind <> 'normal' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'transit')))::text;
  end if;
  perform private.authorize(p_company_id, 'purchases.order.create', v_wh.branch_id);
  if not v_wh.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive')))::text;
  end if;
  -- one call at a time per warehouse: a second tap waits, then sees the drafts of the first as `on_order`
  perform pg_advisory_xact_lock(hashtextextended('purchase_order_from_shortages:' || p_company_id::text || ':' || p_warehouse_id::text, 0));
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
  v_today := (now() at time zone v_tz)::date;

  -- the short items: minimum (the warehouse's, else the item's), balance, quantity rounded up by R54, the last supplier, on order
  with mins as (
    select i.id as item_id, i.code, i.base_unit_id, i.is_weighed,/*T9-B>*/ i.is_purchasable, i.purchase_unit_id, i.reorder_qty, i.preferred_supplier_id,/*<T9-B*/
           coalesce(nullif(s.min_stock, 0), nullif(i.min_stock, 0)) as mn
      from public.items i
      left join public.item_warehouse_settings s on s.company_id = i.company_id and s.item_id = i.id and s.warehouse_id = p_warehouse_id
     where i.company_id = p_company_id and i.is_active and i.kind = 'stock'
       and (coalesce(s.min_stock, 0) > 0 or coalesce(i.min_stock, 0) > 0)),
  bal as (
    select m.*, coalesce((select sum(b.qty) from public.stock_balances b
                           /*T12 was "where b.company_id = p_company_id and b.warehouse_id = p_warehouse_id and b.item_id = m.item_id), 0) as q"*/where b.company_id = p_company_id and b.warehouse_id = p_warehouse_id and b.item_id = m.item_id), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = m.item_id and sr.warehouse_id = p_warehouse_id) as q/*<T12*/
      from mins m),
  short as (
    select b.*, /*T9-B was "b.mn * 2 - b.q as raw_qty"*/coalesce(b.reorder_qty, b.mn * 2 - b.q) as raw_qty/*<T9-B*/,
           exists (select 1 from public.purchase_order_lines l
                     join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
                    where l.company_id = p_company_id and l.item_id = b.item_id and o.warehouse_id = p_warehouse_id
                      and o.status in ('draft', 'sent', 'partly_received')
                      and l.received_qty < l.qty) as on_order,                         -- T5-4: a fully received line is no longer on order
           -- T5-4: the last supplier of the item = the latest of its purchase order lines (not cancelled) and its POSTED purchase invoice lines
           (select z.supplier_id from (
              select o.supplier_id, o.order_date as d, o.created_at as t, o.id
                from public.purchase_order_lines l
                join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
               where l.company_id = p_company_id and l.item_id = b.item_id and o.status <> 'cancelled'
              union all
              select pi.supplier_id, pi.invoice_date, pi.posted_at, pi.id
                from public.purchase_invoice_lines l
                join public.purchase_invoices pi on pi.company_id = l.company_id and pi.id = l.invoice_id
               where l.company_id = p_company_id and l.item_id = b.item_id and pi.status = 'posted') z
             order by z.d desc, z.t desc, z.id desc limit 1) as last_supplier
      from bal b
     where b.q < b.mn),
  sized as (
    select sh.*, u.allows_fractions,
           case when sh.is_weighed then ceil(sh.raw_qty * 1000) / 1000
                when coalesce(u.allows_fractions, false) then sh.raw_qty
                else ceil(sh.raw_qty) end as qty,
           sup.is_active as sup_active/*T9-B>*/, pre.is_active as pre_active, pu.factor as pu_factor/*<T9-B*/
      from short sh
      join public.units u on u.company_id = p_company_id and u.id = sh.base_unit_id
      left join public.suppliers sup on sup.company_id = p_company_id and sup.id = sh.last_supplier/*T9-B>*/
      left join public.suppliers pre on pre.company_id = p_company_id and pre.id = sh.preferred_supplier_id
      left join public.item_units pu on pu.company_id = p_company_id and pu.item_id = sh.item_id and pu.unit_id = sh.purchase_unit_id/*<T9-B*/)
  select coalesce(jsonb_agg(jsonb_build_object('item_id', z.item_id, 'code', z.code, /*T9-B was "'unit_id', z.base_unit_id, 'qty', z.qty,"*/'unit_id', coalesce(z.purchase_unit_id, z.base_unit_id), 'np', not z.is_purchasable,
                                               'qty', case when z.purchase_unit_id is null then z.qty else ceil(z.qty / z.pu_factor) end, 'factor', coalesce(z.pu_factor, 1),/*<T9-B*/
                                               'supplier_id', /*T9-B was "case when z.sup_active then z.last_supplier end"*/case when z.pre_active then z.preferred_supplier_id when z.sup_active then z.last_supplier end/*<T9-B*/, 'on_order', z.on_order)
                            order by z.code collate "C", z.item_id), '[]'::jsonb)
    into v_short
    from sized z;
/*T9-B>*/  -- an item that is not bought is never ordered; the answer names it, so its shortage is not lost
  select coalesce(jsonb_agg(x) filter (where not (x ->> 'np')::boolean), '[]'::jsonb), coalesce(jsonb_agg(x -> 'item_id') filter (where (x ->> 'np')::boolean), '[]'::jsonb)
    into v_short, v_np from jsonb_array_elements(v_short) x;/*<T9-B*/

  -- one draft per supplier (200 lines each), suppliers in id order (each row FOR KEY SHARE while its draft is written)
  for v_s in
    select g.supplier_id, g.chunk, jsonb_agg(g.x order by g.x ->> 'code' collate "C", g.x ->> 'item_id') as items
      from (select (x ->> 'supplier_id')::uuid as supplier_id, x,
                   ((row_number() over (partition by x ->> 'supplier_id' order by x ->> 'code' collate "C", x ->> 'item_id') - 1) / 200)::int as chunk
              from jsonb_array_elements(v_short) x
             where not (x ->> 'on_order')::boolean and x ->> 'supplier_id' is not null) g
     group by g.supplier_id, g.chunk
     order by g.supplier_id, g.chunk
  loop
    perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_s.supplier_id for key share;
    insert into public.purchase_orders (company_id, branch_id, warehouse_id, number, supplier_id, currency, order_date, status, source,
                                        created_by, updated_by)
    select p_company_id, v_wh.branch_id, v_wh.id, private.next_number(p_company_id, v_wh.branch_id, 'po'), s.id, s.currency, v_today,
           'draft', 'shortages', v_uid, v_uid
      from public.suppliers s where s.company_id = p_company_id and s.id = v_s.supplier_id
    returning * into v_doc;
    insert into public.purchase_order_lines (company_id, order_id, line_no, item_id, unit_id, qty, factor, base_qty)
    select p_company_id, v_doc.id, e.n::int, (e.x ->> 'item_id')::uuid, (e.x ->> 'unit_id')::uuid, /*T9-B was "(e.x ->> 'qty')::numeric, 1,
           (e.x ->> 'qty')::numeric"*/(e.x ->> 'qty')::numeric, (e.x ->> 'factor')::numeric,
           (e.x ->> 'qty')::numeric * (e.x ->> 'factor')::numeric/*<T9-B*/
      from jsonb_array_elements(v_s.items) with ordinality e(x, n);
    v_n := jsonb_array_length(v_s.items);
    perform private.audit_event(p_company_id, 'purchase_order_save', 'purchase_orders', v_doc.id, v_doc.number,
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'status', v_doc.status, 'source', 'shortages', 'created', true, 'lines', v_n));
    v_orders := v_orders || jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'supplier_id', v_doc.supplier_id, 'lines', v_n);
  end loop;

  perform private.audit_event(p_company_id, 'purchase_order_from_shortages', 'warehouses', v_wh.id, v_wh.code,
    jsonb_build_object('orders', jsonb_array_length(v_orders),
                       'items', (select count(*) from jsonb_array_elements(v_short) x where not (x ->> 'on_order')::boolean),
                       'unassigned', (select count(*) from jsonb_array_elements(v_short) x
                                       where not (x ->> 'on_order')::boolean and x ->> 'supplier_id' is null),
                       'on_order', (select count(*) from jsonb_array_elements(v_short) x where (x ->> 'on_order')::boolean)));
  return jsonb_build_object(
    'orders', v_orders,
    'unassigned', (select coalesce(jsonb_agg(x -> 'item_id' order by x ->> 'code' collate "C", x ->> 'item_id'), '[]'::jsonb)
                     from jsonb_array_elements(v_short) x where not (x ->> 'on_order')::boolean and x ->> 'supplier_id' is null),
    'on_order', (select coalesce(jsonb_agg(x -> 'item_id' order by x ->> 'code' collate "C", x ->> 'item_id'), '[]'::jsonb)
                   from jsonb_array_elements(v_short) x where (x ->> 'on_order')::boolean))/*T9-B>*/ || case when v_np <> '[]'::jsonb then jsonb_build_object('not_purchasable', v_np) else '{}'::jsonb end/*<T9-B*/;
end $mzpo_short$;

-- ================================================================ public.report_negative_stock (latest earlier body: 20270123000017_stock_report_brand.sql)
create or replace function public.report_negative_stock(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_rows jsonb;
  v_trunc boolean;
/*T12>*/  v_held uuid[];/*<T12*/
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'neg');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

/*T12>*/  -- the rows shown because of what is reserved, found from the reservations (few) and not from the balances (many). A row that names no batch stands only alone
  select coalesce(array_agg(sb.id), '{}') into v_held
    from public.stock_reserved sr
    join public.stock_balances sb on sb.company_id = sr.company_id and sb.warehouse_id = sr.warehouse_id and sb.item_id = sr.item_id
    cross join lateral (select sum(x2.qty) as q, bool_or(x2.qty <> 0) as some, count(*) as n from public.stock_balances x2
                         where x2.company_id = sr.company_id and x2.warehouse_id = sr.warehouse_id and x2.item_id = sr.item_id) a
   where sr.company_id = p_company_id and sr.qty > 0 and sr.warehouse_id = any (v_a.o_wh) and (v_a.o_item is null or sr.item_id = v_a.o_item)
     and a.q < sr.qty and (sb.batch_id is not null or a.n = 1);
  -- and the rows below zero, by their own index: the report then reads the rows it shows and no other
  v_held := v_held || array(select sb.id from public.stock_balances sb
                             where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh) and sb.qty < 0 and (v_a.o_item is null or sb.item_id = v_a.o_item));/*<T12*/
  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_rows, v_trunc
    from (
      select row_number() over (order by i.code, w.code, coalesce(b.batch_no, '')) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'warehouse_code', w.code, 'batch_no', b.batch_no,
                                'qty', sb.qty::numeric(20, 6), 'warehouse_qty', wq.q::numeric(20, 6)/*T12>*/, 'reserved', rs.q::numeric(20, 6), 'available', (wq.q - rs.q)::numeric(20, 6)/*<T12*/) as j
        from public.stock_balances sb
        cross join lateral (select coalesce(sum(t.qty), 0) as q from public.stock_balances t
                             where t.company_id = sb.company_id and t.warehouse_id = sb.warehouse_id and t.item_id = sb.item_id) wq
/*T12>*/        cross join lateral (select (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = sb.item_id and sr.warehouse_id = sb.warehouse_id) as q) rs/*<T12*/
        join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
        left join public.batches b on b.company_id = sb.company_id and b.item_id = sb.item_id and b.id = sb.batch_id
       where sb.company_id = p_company_id and /*T12 was "sb.warehouse_id = any (v_a.o_wh) and sb.qty < 0"*/sb.id = any (v_held)/*<T12*/
         and (v_a.o_item is null or sb.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
       order by i.code, w.code, coalesce(b.batch_no, '')
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.report_item_profitability (latest earlier body: 20270112000007_sales_reports_dashboard.sql)
create or replace function public.report_item_profitability(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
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
  f as (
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
      join public.stock_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id),
  g as (
    select it.id, it.code, it.name_ar, sum(f.q) as q, sum(f.s) as s, sum(f.c) as c
      from f join public.items it on it.company_id = p_company_id and it.id = f.item_id
     group by it.id, it.code, it.name_ar),
  o as (select g.*, row_number() over (order by g.s - g.c desc, g.code collate "C") as rn from g)
  select coalesce(jsonb_agg(jsonb_build_object('key', o.id, 'code', o.code, 'label', o.name_ar, 'qty', o.q, 'sales', o.s, 'cost', o.c,
                                               'margin', o.s - o.c, 'margin_pct', case when o.s <> 0 then round((o.s - o.c) * 100 / o.s, 2) end)
                            order by o.rn) filter (where o.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit,
         jsonb_build_object('sales', coalesce(sum(o.s), 0), 'cost', coalesce(sum(o.c), 0), 'margin', coalesce(sum(o.s - o.c), 0),
                            'margin_pct', case when coalesce(sum(o.s), 0) <> 0 then round(sum(o.s - o.c) * 100 / sum(o.s), 2) end)
    into v_rows, v_trunc, v_totals
    from o;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzprof$;

-- ================================================================ public.report_slow_moving (latest earlier body: 20270123000017_stock_report_brand.sql)
create or replace function public.report_slow_moving(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_since timestamptz;
  v_rows jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'slow');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/
  v_since := (v_a.o_today - v_a.o_days + 1)::timestamp at time zone v_a.o_tz;     -- the start of the window: the last `days` days, today included

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_rows, v_trunc
    from (
      select row_number() over (order by ls.d nulls first, i.code) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'qty', s.q::numeric(20, 6),
               'last_sale_date', (ls.d at time zone v_a.o_tz)::date,
               'days_since', v_a.o_today - (ls.d at time zone v_a.o_tz)::date) as j
        from (select sb.item_id, sum(sb.qty) as q
                from public.stock_balances sb
               where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh)
                 and (v_a.o_item is null or sb.item_id = v_a.o_item)
               group by sb.item_id
              having sum(sb.qty) > 0) s
        join public.items i on i.company_id = p_company_id and i.id = s.item_id
        left join lateral /*T12 was "(select max(m.move_date) as d from public.stock_moves m"*/(select max(m.move_date) as d from (select sm.company_id, sm.item_id, sm.move_type, sm.warehouse_id, sm.move_date from public.stock_moves sm union all select rm.company_id, rm.item_id, 'sale', rm.warehouse_id, rm.move_date from public.stock_reservation_moves rm where rm.kind = 'reserve') m/*<T12*/
                            where m.company_id = p_company_id and m.item_id = s.item_id and m.move_type = 'sale'
                              and m.warehouse_id = any (v_a.o_wh)) ls on true
       where (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
         and (ls.d is null or ls.d < v_since)
       order by ls.d nulls first, i.code
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('days', v_a.o_days, 'rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.pos_bootstrap (latest earlier body: 20270112000006_pos_server.sql)
create or replace function public.pos_bootstrap(p_company_id uuid, p_terminal_id uuid)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_t public.pos_terminals%rowtype;
  v_rule record;
  v_wh uuid;
begin
  perform private.authorize(p_company_id, 'pos.use', null, false);
  v_t := private.pos_terminal(p_company_id, p_terminal_id);
  perform private.authorize(p_company_id, 'pos.use', v_t.branch_id, false);
  select * into v_rule from private.rate_limit_rules r where r.scope = 'rpc:pos_bootstrap';
  if found then
    perform private.hit('term:' || v_t.id::text || ':pos_bootstrap', v_rule.max_hits, v_rule.window_seconds);
  end if;
  update public.pos_terminals t set last_seen_at = clock_timestamp() where t.company_id = p_company_id and t.id = v_t.id;
  select w.id into v_wh from public.warehouses w
   where w.company_id = p_company_id and w.branch_id = v_t.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active limit 1;
  return private.pos_common_json(p_company_id, v_t) || jsonb_build_object(
    'items', private.pos_items_json(p_company_id, v_t.branch_id, null),
    'stock', (select coalesce(jsonb_agg(jsonb_build_object('item_id', s.item_id, 'qty', s.qty, 'batches', s.batches) order by s.item_id), '[]'::jsonb)
                from (select sb.item_id, sum(sb.qty)/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = sb.item_id and sr.warehouse_id = v_wh)/*<T12*/ as qty,
                             coalesce(jsonb_agg(jsonb_build_object('batch_id', bt.id, 'batch_no', bt.batch_no, 'expiry_date', bt.expiry_date, 'qty', sb.qty)
                                                order by bt.expiry_date nulls last, bt.batch_no) filter (where sb.batch_id is not null and sb.qty <> 0), '[]'::jsonb) as batches
                        from public.stock_balances sb
                        left join public.batches bt on bt.company_id = sb.company_id and bt.id = sb.batch_id
                       where sb.company_id = p_company_id and sb.warehouse_id = v_wh
                       group by sb.item_id) s),
    'customers', private.pos_customers_json(p_company_id, v_t.branch_id, null),
    'server_time', clock_timestamp() - interval '1 minute');
end $$;

-- ================================================================ public.report_stock_slips (latest earlier body: 20270125000001_stock_slips.sql)
create or replace function public.report_stock_slips(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
  set plan_cache_mode = force_custom_plan set jit = off      -- the plan sees the values of this call; compiling it took longer than running it
as $$
declare
  c_known constant text[] := array['sales_invoice', 'sales_return', 'purchase_invoice', 'purchase_return', 'stock_transfer', 'stock_transfer_cancel',
                                   'stock_count', 'stock_adjustment', 'stock_adjustment_reversal', /*T12 was "'opening_stock', 'opening_stock_undo', 'stock_voucher'];"*/'opening_stock', 'opening_stock_undo', 'stock_voucher', 'delivery_note'];/*<T12*/
  c_sources constant text[] := array['sales_invoice', 'pos', 'sales_return', 'purchase_invoice', 'purchase_return', 'stock_transfer', 'stock_count',
                                     /*T12 was "'write_off', 'opening', 'manual_issue', 'manual_receipt', 'other'];"*/'write_off', 'opening', 'manual_issue', 'manual_receipt', 'delivery_note', 'other'];/*<T12*/
  c_allowed constant text[] := array['branch_ids', 'warehouse_ids', 'item_id', 'from', 'to', 'source', 'direction', 'user_id', 'number', 'source_id',
                                     'source_type', 'shift_id', 'lines', 'limit', 'after'];
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errs jsonb := '[]'::jsonb;
  v_member uuid;
  v_a record;
  v_k text;
  v_id uuid;
  v_source text;
  v_dir boolean;                 -- true: into the warehouse
  v_user uuid;
  v_number text;
  v_doc uuid;
  v_type text;
  v_shift uuid;
  v_lines boolean := false;
  v_limit int := 50;
  v_a_at timestamptz;
  v_a_key text;
  v_types text[];
  v_ids uuid[];                  -- the documents asked for; null = all
  v_exact boolean;
  v_cut boolean := false;        -- more documents match the part of a number than were read
  v_one boolean;                 -- a few named documents: one read, no windows
  v_group boolean;               -- the sales of a shift as one row
  v_cost boolean;
  v_keeps boolean;               -- works in the warehouse
  v_supplier boolean;
  v_customer boolean;
  v_shifts boolean;
  v_from_ts timestamptz := '-infinity';
  v_to_ts timestamptz := 'infinity';
  v_hi timestamptz;
  v_lo timestamptz;
  v_span interval := interval '2 days';
  v_later boolean;               -- there are moves after the first window: a slip found here may end there
  v_seen text[] := '{}';         -- the keys of the windows already read
  v_found jsonb := '[]'::jsonb;
  v_more jsonb;
  v_rows jsonb;
  v_trunc boolean;
  v_last jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k loop
    if v_k <> all (c_allowed) then
      v_errs := v_errs || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  v_f := jsonb_strip_nulls(v_f);

  -- the ids
  foreach v_k in array array['user_id', 'source_id', 'shift_id'] loop
    continue when not v_f ? v_k;
    v_id := null;
    begin
      if jsonb_typeof(v_f -> v_k) <> 'string' then raise exception 'x'; end if;
      v_id := (v_f ->> v_k)::uuid;
    exception when others then
      v_errs := v_errs || jsonb_build_object('field', v_k, 'code', 'invalid');
    end;
    if v_k = 'user_id' then v_user := v_id; elsif v_k = 'source_id' then v_doc := v_id; else v_shift := v_id; end if;
  end loop;
  -- the words
  if v_f ? 'source' then
    v_source := v_f ->> 'source';
    if v_source <> all (c_sources) then v_errs := v_errs || jsonb_build_object('field', 'source', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'direction' then
    if v_f ->> 'direction' in ('in', 'out') then v_dir := v_f ->> 'direction' = 'in';
    else v_errs := v_errs || jsonb_build_object('field', 'direction', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'source_type' then
    v_type := v_f ->> 'source_type';
    if v_type !~ '^[a-z][a-z_]{0,39}$' or not v_f ? 'source_id' then v_errs := v_errs || jsonb_build_object('field', 'source_type', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'number' then
    v_number := btrim(v_f ->> 'number');
    if jsonb_typeof(v_f -> 'number') <> 'string' or char_length(v_number) > 60 then v_errs := v_errs || jsonb_build_object('field', 'number', 'code', 'invalid'); end if;
    v_number := nullif(v_number, '');
  end if;
  if v_f ? 'lines' then
    if jsonb_typeof(v_f -> 'lines') <> 'boolean' or ((v_f ->> 'lines')::boolean and not v_f ? 'source_id') then
      v_errs := v_errs || jsonb_build_object('field', 'lines', 'code', 'invalid');
    else
      v_lines := (v_f ->> 'lines')::boolean;
    end if;
  end if;
  if v_f ? 'limit' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit') !~ '^[0-9]{1,3}$' or (v_f ->> 'limit')::int not between 1 and 500 then
      v_errs := v_errs || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  if v_f ? 'after' then
    begin
      if coalesce(jsonb_typeof(v_f #> '{after,at}'), '') <> 'string' or coalesce(jsonb_typeof(v_f #> '{after,key}'), '') <> 'string' then raise exception 'x'; end if;
      v_a_at := (v_f #>> '{after,at}')::timestamptz;
      v_a_key := v_f #>> '{after,key}';
      if v_a_at not between timestamptz '1900-01-01' and timestamptz '2999-12-31' then raise exception 'x'; end if;
    exception when others then
      v_errs := v_errs || jsonb_build_object('field', 'after', 'code', 'invalid');
    end;
  end if;
  if jsonb_array_length(v_errs) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errs)::text;
  end if;

  -- the branches, the normal warehouses, the item and the period: the one rule of the inventory reports ('cnt' takes exactly these keys)
  select * into v_a from private.inv_report_args(p_company_id, v_member,
    (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(v_f) e where e.key in ('branch_ids', 'warehouse_ids', 'item_id', 'from', 'to')), 'cnt');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  -- who gets a name (see the function's comment)
  v_keeps := exists (select 1 from unnest(array['inventory.voucher', 'inventory.voucher.post', 'inventory.transfer', 'inventory.count', 'inventory.count.post',
                                                'inventory.adjust']) p where private.has_permission(p_company_id, p));
  v_supplier := v_keeps or exists (select 1 from unnest(array['purchases.suppliers.manage', 'purchases.invoice.post', 'purchases.order.create',
                                                'purchases.payment.post', 'purchases.return.post']) p where private.has_permission(p_company_id, p));
  v_customer := v_keeps or exists (select 1 from unnest(array['sales.invoice.create', 'sales.invoice.post', 'sales.invoice.cancel', 'sales.receipt.post',
                                                'sales.return.post', 'pos.use', 'reports.profit.view']) p where private.has_permission(p_company_id, p));
  v_shifts := v_keeps or private.has_permission(p_company_id, 'pos.use') or private.has_permission(p_company_id, 'pos.sync.resolve');

  v_one := v_doc is not null or v_shift is not null or v_number is not null;
  v_group := not v_one;
  if not v_one or v_f ? 'from' then v_from_ts := v_a.o_from::timestamp at time zone v_a.o_tz; end if;
  if not v_one or v_f ? 'to' then v_to_ts := (v_a.o_to + 1)::timestamp at time zone v_a.o_tz; end if;

  -- the source types a filter names
  v_types := case v_source
    when 'sales_invoice' then array['sales_invoice'] when 'pos' then array['sales_invoice'] when 'sales_return' then array['sales_return']
    when 'purchase_invoice' then array['purchase_invoice'] when 'purchase_return' then array['purchase_return']
    when 'stock_transfer' then array['stock_transfer', 'stock_transfer_cancel'] when 'stock_count' then array['stock_count']
    when 'write_off' then array['stock_adjustment', 'stock_adjustment_reversal'] when 'opening' then array['opening_stock', 'opening_stock_undo']
    when 'manual_issue' then array['stock_voucher'] when 'manual_receipt' then array['stock_voucher']/*T12>*/ when 'delivery_note' then array['delivery_note']/*<T12*/ end;

  -- the documents a filter names
  if v_doc is not null then
    if v_type = 'pos_shift' then
      v_group := true;
      v_ids := coalesce((select array_agg(i.id) from public.sales_invoices i where i.company_id = p_company_id and i.shift_id = v_doc), '{}');
      v_types := array['sales_invoice'];
    else
      v_ids := array[v_doc];
      v_types := case when v_type is null then c_known else array[v_type] end;
/*T12>*/      if v_type is null or v_type = 'sales_invoice' then             -- the slips of an invoice delivered later are those of its notes
        v_ids := v_ids || array(select n.id from public.delivery_notes n where n.company_id = p_company_id and n.invoice_id = v_doc and n.kind = 'later');
        v_types := v_types || 'delivery_note'::text;
      end if;/*<T12*/
    end if;
  elsif v_shift is not null then
    v_ids := coalesce((select array_agg(i.id) from public.sales_invoices i where i.company_id = p_company_id and i.shift_id = v_shift), '{}');
    v_types := array['sales_invoice'];
  elsif v_number is not null then
    -- the exact number first, else a part of it. Only documents with a slip under every OTHER filter count, so the cut never drops a match for one
    -- that the caller's branches, the period or a filter would leave out: the newest are tried until 200 of a kind are found
    foreach v_exact in array array[true, false] loop
      with found as (
        select d.id, d.rn
          from (values (1, array['sales_invoice']), (2, array['sales_return']), (3, array['purchase_invoice']), (4, array['purchase_return']),
                       (5, array['stock_transfer', 'stock_transfer_cancel']), (6, array['stock_count']),
                       (7, array['stock_adjustment', 'stock_adjustment_reversal']), (8, array['stock_voucher'])/*T12>*/, (9, array['delivery_note'])/*<T12*/) k(t, types)
         cross join lateral (
           select o.id, row_number() over () as rn
             from (select n.id
                     from (select i.id, i.number, i.created_at, i.origin = 'pos' as pos from public.sales_invoices i where k.t = 1 and i.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.sales_returns r where k.t = 2 and r.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.purchase_invoices r where k.t = 3 and r.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.purchase_returns r where k.t = 4 and r.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.stock_transfers r where k.t = 5 and r.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.stock_counts r where k.t = 6 and r.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.stock_adjustments r where k.t = 7 and r.company_id = p_company_id
                           union all select r.id, r.number, r.created_at, false from public.stock_vouchers r where k.t = 8 and r.company_id = p_company_id/*T12>*/
                           union all select r.id, r.number, r.created_at, false from public.delivery_notes r where k.t = 9 and r.kind = 'later' and r.company_id = p_company_id
                           union all select r.invoice_id, r.number, r.created_at, false from public.delivery_notes r where k.t = 1 and r.kind = 'immediate' and r.company_id = p_company_id/*<T12*/) n
                    where ((v_exact and n.number in (v_number, upper(v_number))) or (not v_exact and position(upper(v_number) in upper(n.number)) > 0))
                      and (v_source is distinct from 'pos' or n.pos) and (v_source is distinct from 'sales_invoice' or not n.pos)
                    order by n.created_at desc, n.id offset 0) o
            where exists (select 1 from public.stock_moves m
                           where m.company_id = p_company_id and m.source_type = any (k.types) and m.source_id = o.id
                             and m.branch_id = any (v_a.o_branches) and m.warehouse_id = any (v_a.o_wh) and m.move_date >= v_from_ts and m.move_date < v_to_ts
                             and (v_types is null or m.source_type = any (v_types)) and (v_a.o_item is null or m.item_id = v_a.o_item)
                             and (v_user is null or m.created_by = v_user) and (v_dir is null or (m.qty > 0) = v_dir)
                             and (v_source is null or v_source not in ('manual_issue', 'manual_receipt') or (m.qty > 0) = (v_source = 'manual_receipt')))
            limit 201) d
         where (v_types is null or k.types && v_types) and v_source is distinct from 'other')
      select coalesce(array_agg(f.id) filter (where f.rn <= 200), '{}'), coalesce(bool_or(f.rn > 200), false) into v_ids, v_cut from found f;
      exit when cardinality(v_ids) > 0;
    end loop;
    v_types := coalesce(v_types, c_known);
  end if;

  -- ---------------------------------------------------------------- the page: the period backwards, a window at a time, until it is full
  v_hi := v_to_ts;
  if v_a_at is not null and v_a_at < v_hi then v_hi := v_a_at + interval '1 microsecond'; end if;
  v_later := v_a_at is not null
             or exists (select 1 from public.stock_moves m where m.company_id = p_company_id and m.branch_id = any (v_a.o_branches) and m.move_date >= v_hi);
  while v_hi > v_from_ts and jsonb_array_length(v_found) <= v_limit loop
    v_lo := case when v_one then v_from_ts else greatest(v_hi - v_span, v_from_ts) end;
    with m as (
      select m.source_type, m.source_id, m.warehouse_id, m.qty > 0 as inn, max(m.move_date) as at
        from public.stock_moves m
       where m.company_id = p_company_id and m.branch_id = any (v_a.o_branches) and m.warehouse_id = any (v_a.o_wh)
         and m.move_date >= v_lo and m.move_date < v_hi
         and (v_types is null or m.source_type = any (v_types))
         and (v_source is distinct from 'other' or m.source_type <> all (c_known))
         and (v_ids is null or m.source_id = any (v_ids))
         and (v_a.o_item is null or m.item_id = v_a.o_item)
         and (v_user is null or m.created_by = v_user)
         and (v_dir is null or (m.qty > 0) = v_dir)
         and (v_source is null or v_source not in ('manual_issue', 'manual_receipt') or (m.qty > 0) = (v_source = 'manual_receipt'))
       group by 1, 2, 3, 4),
    g as (
      select case when s.sh then 'pos_shift' else m.source_type end as st, case when s.sh then i.shift_id else m.source_id end as sid,
             m.warehouse_id as wh, m.inn, max(m.at) as at
        from m
        -- offset 0: each window looks up its own invoices by id; joined freely, every window read all the company's invoices
        left join lateral (select x.shift_id, x.origin from public.sales_invoices x
                            where m.source_type = 'sales_invoice' and x.company_id = p_company_id and x.id = m.source_id offset 0) i on true
       cross join lateral (select v_group and not m.inn and i.shift_id is not null as sh) s
       where (v_source is distinct from 'pos' or i.origin = 'pos') and (v_source is distinct from 'sales_invoice' or i.origin <> 'pos')
         and (v_type is distinct from 'pos_shift' or s.sh)
       group by 1, 2, 3, 4),
    k as (
      select g.*, g.st || '.' || g.sid || '.' || g.wh || '.' || case when g.inn then 'in' else 'out' end as key from g)
    select jsonb_agg(jsonb_build_object('at', p.at, 'st', p.st, 'sid', p.sid, 'wh', p.wh, 'inn', p.inn, 'key', p.key) order by p.at desc, p.key collate "C")
      into v_more
      from (
        select k.* from k
         where (v_a_at is null or k.at < v_a_at or (k.at = v_a_at and k.key collate "C" > v_a_key collate "C"))
           -- the slip's own last move is the one found: otherwise it belongs to an earlier window or page, or ends after the period. With nothing after
           -- the first window the keys already seen say it (the first page of a till with large shifts), else the slip's moves are asked
           and case when not v_later then k.key <> all (v_seen) else not exists (
             select 1 from (select k.st as t, k.sid as id where k.st <> 'pos_shift'
                            union all
                            select 'sales_invoice', i.id from public.sales_invoices i where k.st = 'pos_shift' and i.company_id = p_company_id and i.shift_id = k.sid) d
               join public.stock_moves x on x.company_id = p_company_id and x.source_type = d.t and x.source_id = d.id
              where x.warehouse_id = k.wh and (x.qty > 0) = k.inn and x.move_date > k.at
                and (v_a.o_item is null or x.item_id = v_a.o_item) and (v_user is null or x.created_by = v_user)) end
         order by k.at desc, k.key collate "C"
         limit v_limit + 1 - jsonb_array_length(v_found)) p;
    v_found := v_found || coalesce(v_more, '[]'::jsonb);
    v_seen := v_seen || array(select e ->> 'key' from jsonb_array_elements(v_more) e);
    v_hi := v_lo;
    v_span := v_span * 2;
  end loop;
  v_trunc := jsonb_array_length(v_found) > v_limit;
  if v_trunc then
    v_found := v_found - v_limit;                     -- the one row more only says that there is another page
    v_last := v_found -> (v_limit - 1);
  end if;

  -- ---------------------------------------------------------------- the rows of the page: every total from the whole slip
  select coalesce(jsonb_agg(
      jsonb_build_object('at', k.at, 'direction', case when k.inn then 'in' else 'out' end,
        'source', case k.st when 'pos_shift' then 'pos' when 'stock_transfer_cancel' then 'stock_transfer' when 'stock_adjustment' then 'write_off'
                    when 'stock_adjustment_reversal' then 'write_off' when 'opening_stock' then 'opening' when 'opening_stock_undo' then 'opening'
                    when 'stock_voucher' then case when k.inn then 'manual_receipt' else 'manual_issue' end
                    when 'sales_invoice' then case when si.origin = 'pos' then 'pos' else 'sales_invoice' end
                    else case when k.st = any (c_known) then k.st else 'other' end end,
        'source_type', k.st, 'source_id', k.sid,
        'reversal', k.st in ('stock_transfer_cancel', 'stock_adjustment_reversal', 'opening_stock_undo') or (k.st = 'sales_invoice' and k.inn)
                    or /*T12 was "(k.st = 'purchase_invoice' and not k.inn),
        -- its"*/(k.st = 'purchase_invoice' and not k.inn) or (k.st = 'delivery_note' and k.inn),
        -- its/*<T12*/ document was cancelled, reversed or undone since: the goods of this slip came back by another one (which is the reversal, and stands)
        'cancelled', coalesce(d.status in ('cancelled', 'reversed', 'undone'), false)
                     and not (k.st in ('stock_transfer_cancel', 'stock_adjustment_reversal', 'opening_stock_undo') or (k.st = 'sales_invoice' and k.inn)
                              or /*T12 was "(k.st = 'purchase_invoice' and not k.inn)),
        'number', d.number,"*/(k.st = 'purchase_invoice' and not k.inn) or (k.st = 'delivery_note' and k.inn)),
        'number', d.number, 'note', dn.note,/*<T12*/ 'doc_date', d.doc_date,
        'warehouse_id', k.wh, 'warehouse_name', w.name_ar, 'warehouse_name_en', w.name_en, 'branch_id', w.branch_id,
        'items', t.items, 'documents', t.documents, 'created_by', case when t.users = 1 then t.created_by end, 'users', t.users,
        'party', case when (d.party_kind = 'supplier' and not v_supplier) or (d.party_kind = 'customer' and not v_customer) then null
                      when d.party is not null then jsonb_build_object('kind', d.party_kind, 'name', d.party, 'name_en', d.party_en) end,
        'shift', case when sh.id is not null then jsonb_build_object('terminal_code', pt.code)
                      || case when v_shifts then jsonb_build_object('opened_at', sh.opened_at, 'closed_at', sh.closed_at, 'cashier_id', sh.cashier_member_id)
                              else '{}'::jsonb end end)
      || case when v_cost then jsonb_build_object('value', case when k.inn then t.cost else - t.cost end) else '{}'::jsonb end
      || case when v_lines then jsonb_build_object('lines', l.lines) else '{}'::jsonb end
      order by k.at desc, k.key collate "C"), '[]'::jsonb)
    into v_rows
    from jsonb_to_recordset(v_found) as k(at timestamptz, st text, sid uuid, wh uuid, inn boolean, key text)
    join public.warehouses w on w.company_id = p_company_id and w.id = k.wh
    left join public.sales_invoices si on k.st = 'sales_invoice' and si.company_id = p_company_id and si.id = k.sid
    left join public.pos_shifts sh on k.st = 'pos_shift' and sh.company_id = p_company_id and sh.id = k.sid
    left join public.pos_terminals pt on pt.company_id = p_company_id and pt.id = sh.terminal_id
/*T12>*/    -- the delivery note: a slip of its own for a later delivery (with its invoice), the paper's number for an invoice that delivered at once
    left join lateral (
      select jsonb_build_object('id', n.id, 'number', n.number, 'kind', n.kind, 'invoice_id', n.invoice_id, 'invoice_number', i.number)
               || case when v_customer then jsonb_build_object('receiver_name', n.receiver_name) else '{}'::jsonb end as note     -- a person's name: to whom a customer's is given
        from public.delivery_notes n join public.sales_invoices i on i.company_id = n.company_id and i.id = n.invoice_id
       where n.company_id = p_company_id
         and ((k.st = 'delivery_note' and n.id = k.sid) or (k.st = 'sales_invoice' and not k.inn and n.kind = 'immediate' and n.invoice_id = k.sid and n.warehouse_id = k.wh))) dn on true/*<T12*/
    left join lateral (
      select x.number, x.doc_date, x.status, x.party_kind, coalesce(x.party, cu.name, su.name, ow.name_ar) as party, 
             -- the English name of today only beside the Arabic name of today: the document keeps the one it was issued with
             coalesce(case when x.party is null or x.party = cu.name then cu.name_en end, ow.name_en) as party_en
        from (select si.number, si.invoice_date as doc_date, si.status, 'customer' as party_kind, si.party_snapshot ->> 'name' as party, si.customer_id as cust,
                     null::uuid as supp, null::uuid as other_wh where si.id is not null
              union all select r.number, r.return_date, r.status, 'customer', r.party_snapshot ->> 'name', r.customer_id, null, null
                          from public.sales_returns r where k.st = 'sales_return' and r.company_id = p_company_id and r.id = k.sid
              union all select r.number, r.invoice_date, r.status, 'supplier', r.party_snapshot ->> 'name', null, r.supplier_id, null
                          from public.purchase_invoices r where k.st = 'purchase_invoice' and r.company_id = p_company_id and r.id = k.sid
              union all select r.number, r.return_date, r.status, 'supplier', r.party_snapshot ->> 'name', null, r.supplier_id, null
                          from public.purchase_returns r where k.st = 'purchase_return' and r.company_id = p_company_id and r.id = k.sid
              union all select r.number, r.doc_date, r.status, 'warehouse', null, null, null, case when k.wh = r.source_warehouse_id then r.dest_warehouse_id else r.source_warehouse_id end
                          from public.stock_transfers r where k.st in ('stock_transfer', 'stock_transfer_cancel') and r.company_id = p_company_id and r.id = k.sid
              union all select r.number, null, r.status, null, null, null, null, null
                          from public.stock_counts r where k.st = 'stock_count' and r.company_id = p_company_id and r.id = k.sid
              union all select r.number, r.doc_date, r.status, null, null, null, null, null
                          from public.stock_adjustments r where k.st in ('stock_adjustment', 'stock_adjustment_reversal') and r.company_id = p_company_id and r.id = k.sid
              union all select r.number, r.doc_date, r.status, null, null, null, null, null
                          from public.stock_vouchers r where k.st = 'stock_voucher' and r.company_id = p_company_id and r.id = k.sid
              union all select null, r.entry_date, r.status, null, null, null, null, null
                          from public.stock_openings r where k.st in ('opening_stock', 'opening_stock_undo') and r.company_id = p_company_id and r.id = k.sid/*T12>*/
              union all select r.number, r.note_date, r.status, 'customer', i.party_snapshot ->> 'name', r.customer_id, null, null
                          from public.delivery_notes r join public.sales_invoices i on i.company_id = r.company_id and i.id = r.invoice_id
                         where k.st = 'delivery_note' and r.company_id = p_company_id and r.id = k.sid/*<T12*/) x
        left join public.customers cu on cu.company_id = p_company_id and cu.id = x.cust
        left join public.suppliers su on su.company_id = p_company_id and su.id = x.supp
        left join public.warehouses ow on ow.company_id = p_company_id and ow.id = x.other_wh) d on true
    cross join lateral (
      select count(distinct m.item_id) as items, count(distinct m.source_id) as documents, count(distinct m.created_by) as users,
             (array_agg(m.created_by))[1] as created_by, coalesce(sum(c.cost_amount), 0) as cost
        from (select k.st as t, k.sid as id where k.st <> 'pos_shift'
              union all
              select 'sales_invoice', i.id from public.sales_invoices i where k.st = 'pos_shift' and i.company_id = p_company_id and i.shift_id = k.sid) s
        join public.stock_moves m on m.company_id = p_company_id and m.source_type = s.t and m.source_id = s.id
        left join public.stock_move_costs c on v_cost and c.company_id = p_company_id and c.move_id = m.id
       where m.warehouse_id = k.wh and (m.qty > 0) = k.inn) t
    left join lateral (
      select coalesce(jsonb_agg(
               jsonb_build_object('item_id', y.item_id, 'code', i.code, 'name_ar', i.name_ar, 'name_en', i.name_en, 'batch_no', b.batch_no, 'expiry_date', b.expiry_date,
                 'qty', trim_scale(y.qty), 'unit_ar', u.name_ar, 'unit_en', u.name_en, 'base_qty', trim_scale(y.base_qty), 'base_unit_ar', bu.name_ar, 'base_unit_en', bu.name_en)
               || case when v_cost then jsonb_build_object('value', case when k.inn then y.cost else - y.cost end) else '{}'::jsonb end/*T12>*/
               || case when y.remaining is not null then jsonb_build_object('remaining', trim_scale(y.remaining)) else '{}'::jsonb end/*<T12*/
               order by i.code, b.batch_no nulls first, u.name_ar), '[]'::jsonb) as lines
        from (
          select m.item_id, m.batch_id, q.unit_id, sum(q.qty) as qty, sum(abs(m.qty)) as base_qty, coalesce(sum(c.cost_amount), 0) as cost/*T12>*/,
                 case when k.st = 'delivery_note' and not k.inn then sum(dl.remaining) filter (where dl.last_) end as remaining/*<T12*/
            from (select k.st as t, k.sid as id where k.st <> 'pos_shift'
                  union all
                  select 'sales_invoice', i.id from public.sales_invoices i where k.st = 'pos_shift' and i.company_id = p_company_id and i.shift_id = k.sid) s
            join public.stock_moves m on m.company_id = p_company_id and m.source_type = s.t and m.source_id = s.id
            join public.items it on it.company_id = p_company_id and it.id = m.item_id
            left join public.stock_move_costs c on v_cost and c.company_id = p_company_id and c.move_id = m.id
            left join lateral (                       -- the unit of the document's own line
              /*T12 was "select iu.unit_id, a.factor from public.sales_invoice_lines a"*/select iu.unit_id, a.factor, null::numeric as remaining, false as last_ from public.sales_invoice_lines a/*<T12*/ join public.item_units iu on iu.company_id = a.company_id and iu.id = a.item_unit_id
               where k.st = 'sales_invoice' and a.company_id = p_company_id and a.id = m.source_line_id
/*T12 was "              union all select iu.unit_id, a.factor from public.sales_return_lines a"*/              union all select iu.unit_id, a.factor, null, false from public.sales_return_lines a/*<T12*/ join public.item_units iu on iu.company_id = a.company_id and iu.id = a.item_unit_id
               where k.st = 'sales_return' and a.company_id = p_company_id and a.id = m.source_line_id
              /*T12 was "union all select a.unit_id, a.factor from public.purchase_invoice_lines a"*/union all select a.unit_id, a.factor, null, false from public.purchase_invoice_lines a/*<T12*/ where k.st = 'purchase_invoice' and a.company_id = p_company_id and a.id = m.source_line_id
              /*T12 was "union all select a.unit_id, a.factor from public.purchase_return_lines a"*/union all select a.unit_id, a.factor, null, false from public.purchase_return_lines a/*<T12*/ where k.st = 'purchase_return' and a.company_id = p_company_id and a.id = m.source_line_id
              /*T12 was "union all select a.unit_id, a.factor from public.stock_transfer_lines a"*/union all select a.unit_id, a.factor, null, false from public.stock_transfer_lines a/*<T12*/
               where k.st in ('stock_transfer', 'stock_transfer_cancel') and a.company_id = p_company_id and a.id = m.source_line_id
              /*T12 was "union all select a.unit_id, a.factor from public.stock_adjustment_lines a"*/union all select a.unit_id, a.factor, null, false from public.stock_adjustment_lines a/*<T12*/
               where k.st in ('stock_adjustment', 'stock_adjustment_reversal') and a.company_id = p_company_id and a.id = m.source_line_id
              /*T12 was "union all select a.unit_id, a.factor from public.stock_voucher_lines a"*/union all select a.unit_id, a.factor, null, false from public.stock_voucher_lines a/*<T12*/ where k.st = 'stock_voucher' and a.company_id = p_company_id and a.id = m.source_line_id/*T12>*/
              -- the rest of the invoice line after the note, in its unit; said once when a line came out of several batches
              union all select iu.unit_id, a.factor, a.remaining_base / a.factor, not exists (select 1 from public.delivery_note_lines a2
                                 where a2.company_id = a.company_id and a2.note_id = a.note_id and a2.invoice_line_id = a.invoice_line_id and a2.line_no > a.line_no)
                          from public.delivery_note_lines a join public.sales_invoice_lines sl on sl.company_id = a.company_id and sl.id = a.invoice_line_id
                          join public.item_units iu on iu.company_id = sl.company_id and iu.id = sl.item_unit_id
                         where k.st = 'delivery_note' and a.company_id = p_company_id and a.id = m.source_line_id/*<T12*/) dl on true
            left join public.units du on du.company_id = p_company_id and du.id = dl.unit_id
            cross join lateral (
              select case when o.whole then dl.unit_id else it.base_unit_id end as unit_id, case when o.whole then o.inunit else abs(m.qty) end as qty
                from (select round(abs(m.qty) / dl.factor, case when du.allows_fractions then 3 else 0 end) as inunit,
                             coalesce(round(abs(m.qty) / dl.factor, case when du.allows_fractions then 3 else 0 end) * dl.factor = abs(m.qty), false) as whole) o) q
           where m.warehouse_id = k.wh and (m.qty > 0) = k.inn
           group by m.item_id, m.batch_id, q.unit_id) y
        join public.items i on i.company_id = p_company_id and i.id = y.item_id
        left join public.batches b on b.company_id = p_company_id and b.item_id = y.item_id and b.id = y.batch_id
        left join public.units u on u.company_id = p_company_id and u.id = y.unit_id
        left join public.units bu on bu.company_id = p_company_id and bu.id = i.base_unit_id) l on v_lines;

  return jsonb_build_object('rows', v_rows, 'from', case when v_from_ts > '-infinity' then v_a.o_from end, 'to', case when v_to_ts < 'infinity' then v_a.o_to end,
    'cost_visible', v_cost, 'number_cut', v_cut, 'truncated', v_trunc, 'next', case when v_trunc then jsonb_build_object('at', v_last -> 'at', 'key', v_last -> 'key') end);
end $$;
