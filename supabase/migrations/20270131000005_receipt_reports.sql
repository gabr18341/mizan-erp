-- T013 file 5 of PR 2: what is bought and not received, the stock slips of the receipt notes, and the purchases on the way beside the stock's value.
--  A. report_unreceived_purchases: one row for each invoice line with something open, the oldest invoice first. Its readers are those of receipt_load. The value (the line's
--     share of 1144) and its total are there only for who may see cost.
--  B. report_stock_slips knows the source receipt_note: the goods of a note are a slip with its number, its supplier and what was left after it, in the unit it was counted in;
--     the slips of an invoice include those of its notes.
--  C. report_stock_valuation: purchases_in_transit_value beside in_transit_value (our own transfers), for the whole company only: the balance of 1144, line by line.
--  D. BACKFILL T13-1144 once more, for a company created while the files were being applied.
set local lock_timeout = '5s';

-- ================================================================ public.report_unreceived_purchases
create or replace function public.report_unreceived_purchases(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s' set plan_cache_mode = 'force_custom_plan'
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errs jsonb := '[]'::jsonb;
  v_member uuid;
  v_a record;
  v_k text;
  v_supplier uuid;
  v_days int := 0;
  v_limit int := 100;
  v_ad date;
  v_al uuid;
  v_cost boolean;
  v_rows jsonb;
  v_n int;
  v_next jsonb;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  if not private.receipt_reader(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.receipt.post')::text;
  end if;
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k loop
    if v_k not in ('branch_ids', 'warehouse_ids', 'item_id', 'supplier_id', 'days_min', 'limit', 'after') then
      v_errs := v_errs || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  v_f := jsonb_strip_nulls(v_f);
  if v_f ? 'supplier_id' then
    if jsonb_typeof(v_f -> 'supplier_id') = 'string' and (v_f ->> 'supplier_id') ~* c_uuid then v_supplier := (v_f ->> 'supplier_id')::uuid;
    else v_errs := v_errs || jsonb_build_object('field', 'supplier_id', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'days_min' then
    if jsonb_typeof(v_f -> 'days_min') = 'number' and (v_f ->> 'days_min') ~ '^[0-9]{1,4}$' then v_days := (v_f ->> 'days_min')::int;
    else v_errs := v_errs || jsonb_build_object('field', 'days_min', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'limit' then
    if jsonb_typeof(v_f -> 'limit') = 'number' and (v_f ->> 'limit') ~ '^[0-9]{1,3}$' and (v_f ->> 'limit')::int between 1 and 500 then v_limit := (v_f ->> 'limit')::int;
    else v_errs := v_errs || jsonb_build_object('field', 'limit', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'after' then
    begin
      v_ad := (v_f #>> '{after,date}')::date; v_al := (v_f #>> '{after,line_id}')::uuid;
      if v_ad is null or v_al is null then raise exception 'x'; end if;
    exception when others then
      v_errs := v_errs || jsonb_build_object('field', 'after', 'code', 'invalid');
    end;
  end if;
  if jsonb_array_length(v_errs) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errs)::text;
  end if;
  select * into v_a from private.inv_report_args(p_company_id, v_member,
    (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(v_f) e where e.key in ('branch_ids', 'warehouse_ids', 'item_id')), 'cnt');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');

  with o as (
    select r.*, i.number, i.invoice_date, i.expected_arrival_date, i.supplier_id, i.party_snapshot, v_a.o_today - i.invoice_date as days,
           case when v_cost then (select c.goods_transit + c.expense_transit from public.purchase_line_costs c where c.company_id = p_company_id and c.line_id = r.line_id) end as value
      from public.purchase_line_receipts r join public.purchase_invoices i on i.company_id = r.company_id and i.id = r.invoice_id
     where r.company_id = p_company_id and r.open_qty > 0 and r.branch_id = any (v_a.o_branches) and r.warehouse_id = any (v_a.o_wh)
       and (v_a.o_item is null or r.item_id = v_a.o_item) and (v_supplier is null or i.supplier_id = v_supplier) and v_a.o_today - i.invoice_date >= v_days),
  p as (select o.* from o where v_ad is null or (o.invoice_date, o.line_id) > (v_ad, v_al) order by o.invoice_date, o.line_id limit v_limit + 1),
  n as (select p.*, row_number() over (order by p.invoice_date, p.line_id) as rn from p)
  select coalesce(jsonb_agg(jsonb_build_object('invoice_id', n.invoice_id, 'invoice_number', n.number, 'invoice_date', n.invoice_date, 'expected_arrival_date', n.expected_arrival_date, 'days', n.days,
             'supplier_id', n.supplier_id, 'supplier', coalesce(n.party_snapshot ->> 'name', s.name), 'line_id', n.line_id, 'item_id', n.item_id, 'code', it.code, 'name_ar', it.name_ar, 'name_en', it.name_en,
             'warehouse_id', n.warehouse_id, 'warehouse_name', w.name_ar, 'warehouse_name_en', w.name_en, 'unit_ar', u.name_ar, 'unit_en', u.name_en,
             'ordered', trim_scale(round(n.ordered_qty / l.factor, 6)), 'received', trim_scale(round(n.received_qty / l.factor, 6)), 'short', trim_scale(round(n.short_qty / l.factor, 6)),
             'remaining', trim_scale(round(n.open_qty / l.factor, 6))) || case when v_cost then jsonb_build_object('value', n.value) else '{}'::jsonb end order by n.rn) filter (where n.rn <= v_limit), '[]'::jsonb),
         count(*), (array_agg(jsonb_build_object('date', n.invoice_date, 'line_id', n.line_id)) filter (where n.rn = v_limit))[1],
         (select jsonb_build_object('lines', count(*), 'invoices', count(distinct o.invoice_id)) || case when v_cost then jsonb_build_object('value', coalesce(sum(o.value), 0)) else '{}'::jsonb end from o)
    into v_rows, v_n, v_next, v_totals
    from n
    join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = n.line_id
    join public.items it on it.company_id = p_company_id and it.id = n.item_id
    join public.units u on u.company_id = p_company_id and u.id = l.unit_id
    join public.warehouses w on w.company_id = p_company_id and w.id = n.warehouse_id
    join public.suppliers s on s.company_id = p_company_id and s.id = n.supplier_id;
  return jsonb_build_object('rows', v_rows, 'totals', v_totals, 'cost_visible', v_cost, 'truncated', v_n > v_limit, 'next', case when v_n > v_limit then v_next end);
end $$;
revoke execute on function public.report_unreceived_purchases(uuid, jsonb) from public, anon;
grant execute on function public.report_unreceived_purchases(uuid, jsonb) to authenticated;

-- ================================================================ public.report_stock_slips (latest earlier body: 20270130000002_purchase_line_warehouse.sql)
create or replace function public.report_stock_slips(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
  set plan_cache_mode = force_custom_plan set jit = off      -- the plan sees the values of this call; compiling it took longer than running it
as $$
declare
  c_known constant text[] := array['sales_invoice', 'sales_return', 'purchase_invoice', 'purchase_return', 'stock_transfer', 'stock_transfer_cancel',
                                   'stock_count', 'stock_adjustment', 'stock_adjustment_reversal', /*T12 was "'opening_stock', 'opening_stock_undo', 'stock_voucher'];"*/'opening_stock', 'opening_stock_undo', 'stock_voucher', 'delivery_note'/*T13-2>*/, 'receipt_note'/*<T13-2*/];/*<T12*/
  c_sources constant text[] := array['sales_invoice', 'pos', 'sales_return', 'purchase_invoice', 'purchase_return', 'stock_transfer', 'stock_count',
                                     /*T12 was "'write_off', 'opening', 'manual_issue', 'manual_receipt', 'other'];"*/'write_off', 'opening', 'manual_issue', 'manual_receipt', 'delivery_note'/*T13-2>*/, 'receipt_note'/*<T13-2*/, 'other'];/*<T12*/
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
    when 'manual_issue' then array['stock_voucher'] when 'manual_receipt' then array['stock_voucher']/*T12>*/ when 'delivery_note' then array['delivery_note']/*T13-2>*/ when 'receipt_note' then array['receipt_note']/*<T13-2*//*<T12*/ end;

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
/*T13-2>*/      if v_type is null or v_type = 'purchase_invoice' then          -- and those of a purchase received later
        v_ids := v_ids || array(select n.id from public.receipt_notes n where n.company_id = p_company_id and n.invoice_id = v_doc and n.kind = 'later');
        v_types := v_types || 'receipt_note'::text;
      end if;/*<T13-2*/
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
                       (7, array['stock_adjustment', 'stock_adjustment_reversal']), (8, array['stock_voucher'])/*T12>*/, (9, array['delivery_note'])/*T13-2>*/, (10, array['receipt_note'])/*<T13-2*//*<T12*/) k(t, types)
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
                           union all select r.invoice_id, r.number, r.created_at, false from public.delivery_notes r where k.t = 1 and r.kind = 'immediate' and r.company_id = p_company_id/*T13-1>*/
                           union all select r.invoice_id, r.number, r.created_at, false from public.receipt_notes r where k.t = 3 and r.kind = 'immediate' and r.company_id = p_company_id/*T13-2>*/
                           union all select r.id, r.number, r.created_at, false from public.receipt_notes r where k.t = 10 and r.kind = 'later' and r.company_id = p_company_id/*<T13-2*//*<T13-1*//*<T12*/) n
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
        -- its"*//*T13-2 was "(k.st = 'purchase_invoice' and not k.inn) or (k.st = 'delivery_note' and k.inn),"*/(k.st in ('purchase_invoice', 'receipt_note') and not k.inn) or (k.st = 'delivery_note' and k.inn),/*<T13-2*/
        -- its/*<T12*/ document was cancelled, reversed or undone since: the goods of this slip came back by another one (which is the reversal, and stands)
        'cancelled', coalesce(d.status in ('cancelled', 'reversed', 'undone'), false)
                     and not (k.st in ('stock_transfer_cancel', 'stock_adjustment_reversal', 'opening_stock_undo') or (k.st = 'sales_invoice' and k.inn)
                              or /*T12 was "(k.st = 'purchase_invoice' and not k.inn)),
        'number', d.number,"*//*T13-2 was "(k.st = 'purchase_invoice' and not k.inn) or (k.st = 'delivery_note' and k.inn)),"*/(k.st in ('purchase_invoice', 'receipt_note') and not k.inn) or (k.st = 'delivery_note' and k.inn)),/*<T13-2*/
        'number', d.number, /*T13-1 was "'note', dn.note,"*/'note', coalesce(dn.note, rn.note),/*<T13-1*//*<T12*/ 'doc_date', d.doc_date,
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
/*T13-1>*/    -- the numbered paper of a purchase whose goods came in with it, one for each warehouse
    left join lateral (
      select jsonb_build_object('id', n.id, 'number', n.number, 'kind', n.kind, 'invoice_id', n.invoice_id, 'invoice_number', i.number) as note
        from public.receipt_notes n join public.purchase_invoices i on i.company_id = n.company_id and i.id = n.invoice_id
/*T13-2 was "       where k.st = 'purchase_invoice' and k.inn and n.company_id = p_company_id and n.kind = 'immediate' and n.invoice_id = k.sid and n.warehouse_id = k.wh) rn"*/       where n.company_id = p_company_id
         and ((k.st = 'receipt_note' and n.id = k.sid) or (k.st = 'purchase_invoice' and k.inn and n.kind = 'immediate' and n.invoice_id = k.sid and n.warehouse_id = k.wh))) rn/*<T13-2*/ on true/*<T13-1*/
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
                         where k.st = 'delivery_note' and r.company_id = p_company_id and r.id = k.sid/*T13-2>*/
              union all select r.number, r.note_date, r.status, 'supplier', i.party_snapshot ->> 'name', null, r.supplier_id, null
                          from public.receipt_notes r join public.purchase_invoices i on i.company_id = r.company_id and i.id = r.invoice_id
                         where k.st = 'receipt_note' and r.company_id = p_company_id and r.id = k.sid/*<T13-2*//*<T12*/) x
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
                 /*T13-2 was "case when k.st = 'delivery_note' and not k.inn then sum(dl.remaining)"*/case when (k.st = 'delivery_note' and not k.inn) or (k.st = 'receipt_note' and k.inn) then sum(dl.remaining)/*<T13-2*/ filter (where dl.last_) end as remaining/*<T12*/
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
                         where k.st = 'delivery_note' and a.company_id = p_company_id and a.id = m.source_line_id/*T13-2>*/
              -- the rest of the invoice line after the note, in the unit it was counted in
              union all select a.unit_id, a.factor, a.remaining_base / a.factor, not exists (select 1 from public.receipt_note_lines a2
                                 where a2.company_id = a.company_id and a2.note_id = a.note_id and a2.invoice_line_id = a.invoice_line_id and a2.line_no > a.line_no)
                          from public.receipt_note_lines a where k.st = 'receipt_note' and a.company_id = p_company_id and a.id = m.source_line_id/*<T13-2*//*<T12*/) dl on true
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

-- ================================================================ public.report_stock_valuation (latest earlier body: 20270126000005_delivery_reports.sql)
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
/*T13-2>*/  v_way numeric;   -- the purchases on the way (1144)/*<T13-2*/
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
/*T13-2>*/    -- what is bought and not received: on an account of its own, no part of the value above
    select coalesce(sum(c.goods_transit + c.expense_transit), 0) into v_way
      from public.purchase_line_receipts r join public.purchase_line_costs c on c.company_id = r.company_id and c.line_id = r.line_id
      join public.items i on i.company_id = r.company_id and i.id = r.item_id
     where r.company_id = p_company_id and r.open_qty > 0 and (v_a.o_item is null or r.item_id = v_a.o_item)
       and (v_a.o_cats is null or i.category_id = any (v_a.o_cats)) and (v_brand is null or lower(i.brand) = v_brand);
    v_totals := v_totals || jsonb_build_object('purchases_in_transit_value', v_way::numeric(20, 2));/*<T13-2*/
  end if;

  return jsonb_build_object('exact', v_a.o_whole, 'rows', v_rows, 'truncated', v_trunc, 'next', case when v_trunc then v_next end,
                            'totals', v_totals);
end $$;

-- ================================================================ the account of a company that was created while the files were being applied
-- ==== BEGIN BACKFILL T13-1144 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'purchases_in_transit'
            where g.code = '114' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'purchases_in_transit' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1144', '1145', '1146', '1147', '1148', '1149']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T13: company % has no free code from 1144 to 1149 for the purchases in transit', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'purchases_in_transit'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'purchases_in_transit', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T13-1144 ====
