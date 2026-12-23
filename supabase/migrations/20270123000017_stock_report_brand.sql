-- T009 PR B, 8: the stock reports filter by brand (فلتر العلامة التجارية في تقارير المخزون).
-- Marks as 20270123000010.
--
-- One new optional key in p_filters of the eight reports that list items: brand, the whole name whatever its case. Not sent, null or blank = the rows and
-- totals of before. A value of the wrong shape: VALIDATION_FAILED {field: brand, code: invalid}. The item card (one item) and goods in transit (transfers)
-- do not take it.
-- Redefined (same signatures, volatility, security, settings and grants): private.inv_report_args and the eight reports.
set local lock_timeout = '5s';

-- ================================================================ private.inv_report_args (latest earlier body: 20261218000011_inv_imports_reports.sql)
create or replace function private.inv_report_args(p_company uuid, p_member uuid, p_filters jsonb, p_kind text)
returns table (o_branches uuid[], o_wh uuid[], o_whole boolean, o_req_wh uuid[], o_item uuid, o_cats uuid[], o_wh1 uuid,
               o_from date, o_to date, o_days int, o_zero boolean, o_limit int, o_after jsonb, o_today date, o_tz text, o_reason text)
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errs jsonb := '[]'::jsonb;
  v_req_b uuid[];
  v_req_w uuid[];
  v_item uuid;
  v_cat uuid;
  v_cats uuid[];
  v_wh1 uuid;
  v_from date;
  v_to date;
  v_days int;
  v_days_bad boolean := false;
  v_zero boolean := false;
  v_limit int := 1000;
  v_after jsonb;
  v_tz text;
  v_today date;
  v_scope uuid[];
  v_wh uuid[];
  v_ok boolean;
  v_reason text;
  v_allowed text[];
  v_k text;
begin
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  -- the keys each report has (R39 m-6: a key it does not have is an error, never silently ignored: a misspelt filter would return everything)
  v_allowed := case p_kind
    when 'bal'  then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'include_zero', 'limit', 'after']
    when 'val'  then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'limit', 'after']
    when 'card' then array['branch_ids', 'warehouse_ids', 'warehouse_id', 'item_id', 'from', 'to', 'limit', 'after']
    when 'low'  then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'limit']
    when 'neg'  then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'limit']
    when 'exp'  then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'days', 'limit']
    when 'slow' then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'days', 'limit']
    when 'tr'   then array['branch_ids', 'warehouse_ids', 'limit']
    when 'cnt'  then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'from', 'to', 'limit']
    when 'wo'   then array['branch_ids', 'warehouse_ids', 'item_id', 'category_id'/*T9-B>*/, 'brand'/*<T9-B*/, 'from', 'to', 'reason', 'limit']
    end;
  for v_k in select k from jsonb_object_keys(v_f) k order by k loop
    if v_k <> all (v_allowed) then
      v_errs := v_errs || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  select c.timezone, (now() at time zone c.timezone)::date into v_tz, v_today from public.companies c where c.id = p_company;

  if v_f ? 'branch_ids' and jsonb_typeof(v_f -> 'branch_ids') <> 'null' then
    begin
      if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
         or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string') then
        raise exception 'x';
      end if;
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req_b from jsonb_array_elements(v_f -> 'branch_ids') e;
    exception when others then
      v_req_b := null;
      v_errs := v_errs || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    end;
  end if;
  if v_f ? 'warehouse_ids' and jsonb_typeof(v_f -> 'warehouse_ids') <> 'null' then
    begin
      if jsonb_typeof(v_f -> 'warehouse_ids') <> 'array' or jsonb_array_length(v_f -> 'warehouse_ids') > 500
         or exists (select 1 from jsonb_array_elements(v_f -> 'warehouse_ids') e where jsonb_typeof(e) <> 'string') then
        raise exception 'x';
      end if;
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req_w from jsonb_array_elements(v_f -> 'warehouse_ids') e;
    exception when others then
      v_req_w := null;
      v_errs := v_errs || jsonb_build_object('field', 'warehouse_ids', 'code', 'invalid');
    end;
  end if;

  if p_kind = 'card' and v_f ? 'warehouse_id' and jsonb_typeof(v_f -> 'warehouse_id') <> 'null' then
    v_ok := false;
    begin
      if jsonb_typeof(v_f -> 'warehouse_id') <> 'string' then raise exception 'x'; end if;
      v_wh1 := (v_f ->> 'warehouse_id')::uuid;
      v_ok := true;
    exception when others then
      v_errs := v_errs || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
    end;
    if v_ok and not exists (select 1 from public.warehouses w where w.company_id = p_company and w.id = v_wh1 and w.kind = 'normal') then
      v_errs := v_errs || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
    end if;
  end if;

  if p_kind in ('bal', 'val', 'card', 'low', 'exp', 'neg', 'slow', 'cnt', 'wo') then
    if v_f ? 'item_id' and jsonb_typeof(v_f -> 'item_id') <> 'null' then
      v_ok := false;
      begin
        if jsonb_typeof(v_f -> 'item_id') <> 'string' then raise exception 'x'; end if;
        v_item := (v_f ->> 'item_id')::uuid;
        v_ok := true;
      exception when others then
        v_errs := v_errs || jsonb_build_object('field', 'item_id', 'code', 'invalid');
      end;
      if v_ok and not exists (select 1 from public.items i where i.company_id = p_company and i.id = v_item) then
        v_errs := v_errs || jsonb_build_object('field', 'item_id', 'code', 'not_found');
      end if;
    elsif p_kind = 'card' then
      v_errs := v_errs || jsonb_build_object('field', 'item_id', 'code', 'required');
    end if;
  end if;

  if p_kind in ('bal', 'val', 'low', 'exp', 'neg', 'slow', 'cnt', 'wo') and v_f ? 'category_id' and jsonb_typeof(v_f -> 'category_id') <> 'null' then
    v_ok := false;
    begin
      if jsonb_typeof(v_f -> 'category_id') <> 'string' then raise exception 'x'; end if;
      v_cat := (v_f ->> 'category_id')::uuid;
      v_ok := true;
    exception when others then
      v_errs := v_errs || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end;
    if v_ok then
      -- the category and everything below it
      with recursive d as (
        select c.id from public.item_categories c where c.company_id = p_company and c.id = v_cat
        union          -- not union all: a cycle in a corrupted tree ends once every node was seen (R39 I-2)
        select c.id from public.item_categories c join d on c.parent_id = d.id where c.company_id = p_company)
      select array_agg(d.id) into v_cats from d;
      if v_cats is null then
        v_errs := v_errs || jsonb_build_object('field', 'category_id', 'code', 'not_found');
      end if;
    end if;
  end if;

/*T9-B>*/  -- brand: the whole name, whatever the case (each report reads it from the filters)
  if v_f ? 'brand' and jsonb_typeof(v_f -> 'brand') <> 'null' and (jsonb_typeof(v_f -> 'brand') <> 'string' or char_length(v_f ->> 'brand') > 100) then
    v_errs := v_errs || jsonb_build_object('field', 'brand', 'code', 'invalid');
  end if;/*<T9-B*/
  if p_kind in ('card', 'cnt', 'wo') then
    if v_f ? 'from' and jsonb_typeof(v_f -> 'from') <> 'null' then
      begin
        if jsonb_typeof(v_f -> 'from') <> 'string' or (v_f ->> 'from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_from := (v_f ->> 'from')::date;
      exception when others then
        v_errs := v_errs || jsonb_build_object('field', 'from', 'code', 'invalid');
      end;
    end if;
    if v_f ? 'to' and jsonb_typeof(v_f -> 'to') <> 'null' then
      begin
        if jsonb_typeof(v_f -> 'to') <> 'string' or (v_f ->> 'to') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_to := (v_f ->> 'to')::date;
      exception when others then
        v_errs := v_errs || jsonb_build_object('field', 'to', 'code', 'invalid');
      end;
    end if;
  end if;

  -- An integer filter is a JSON integer literal (-?[0-9]+). A string, a boolean, an array, 90.0 or 1.5 is {field:'filters', code:'invalid', key}
  -- (round 2: 90.0 used to pass the numeric test and then raise 22P02 at the integer cast); an integer out of range is {field:<key>, code:'invalid'}.
  if p_kind in ('exp', 'slow') and v_f ? 'days' and jsonb_typeof(v_f -> 'days') <> 'null' then
    if jsonb_typeof(v_f -> 'days') <> 'number' or (v_f ->> 'days') !~ '^-?[0-9]+$' then
      v_errs := v_errs || jsonb_build_object('field', 'filters', 'code', 'invalid', 'key', 'days');
      v_days_bad := true;
    elsif (v_f ->> 'days')::numeric >= (case when p_kind = 'slow' then 1 else 0 end) and (v_f ->> 'days')::numeric <= 3650 then
      v_days := (v_f ->> 'days')::int;
    else
      v_errs := v_errs || jsonb_build_object('field', 'days', 'code', 'invalid');
      v_days_bad := true;
    end if;
  end if;
  if p_kind = 'slow' and v_days is null and not v_days_bad then
    v_days := 90;
  end if;

  if p_kind = 'wo' and v_f ? 'reason' and jsonb_typeof(v_f -> 'reason') <> 'null' then
    if jsonb_typeof(v_f -> 'reason') = 'string' and (v_f ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
      v_reason := v_f ->> 'reason';
    else
      v_errs := v_errs || jsonb_build_object('field', 'reason', 'code', 'invalid');
    end if;
  end if;

  if v_f ? 'limit' and jsonb_typeof(v_f -> 'limit') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit') !~ '^-?[0-9]+$' then
      v_errs := v_errs || jsonb_build_object('field', 'filters', 'code', 'invalid', 'key', 'limit');
    elsif (v_f ->> 'limit')::numeric between 1 and 5000 then
      v_limit := (v_f ->> 'limit')::int;
    else
      v_errs := v_errs || jsonb_build_object('field', 'limit', 'code', 'invalid');
    end if;
  end if;

  if p_kind = 'bal' and v_f ? 'include_zero' and jsonb_typeof(v_f -> 'include_zero') <> 'null' then
    if jsonb_typeof(v_f -> 'include_zero') = 'boolean' then
      v_zero := (v_f ->> 'include_zero')::boolean;
    else
      v_errs := v_errs || jsonb_build_object('field', 'include_zero', 'code', 'invalid');
    end if;
  end if;

  -- the keyset of the paged reports: the `next` of the previous page
  if p_kind in ('bal', 'val', 'card') and v_f ? 'after' and jsonb_typeof(v_f -> 'after') <> 'null' then
    begin
      v_after := v_f -> 'after';
      if jsonb_typeof(v_after) <> 'object' then raise exception 'x'; end if;
      if p_kind = 'bal' and (coalesce(jsonb_typeof(v_after -> 'code'), '') <> 'string'
                             or coalesce(jsonb_typeof(v_after -> 'warehouse_code'), '') <> 'string'
                             or coalesce(jsonb_typeof(v_after -> 'batch_no'), '') <> 'string') then
        raise exception 'x';
      elsif p_kind = 'val' and coalesce(jsonb_typeof(v_after -> 'code'), '') <> 'string' then
        raise exception 'x';
      elsif p_kind = 'card' then
        if coalesce(jsonb_typeof(v_after -> 'move_date'), '') <> 'string' or coalesce(jsonb_typeof(v_after -> 'created_at'), '') <> 'string'
           or coalesce(jsonb_typeof(v_after -> 'id'), '') <> 'string' then
          raise exception 'x';
        end if;
        perform (v_after ->> 'move_date')::timestamptz, (v_after ->> 'created_at')::timestamptz, (v_after ->> 'id')::uuid;
      end if;
    exception when others then
      v_after := null;
      v_errs := v_errs || jsonb_build_object('field', 'after', 'code', 'invalid');
    end;
  end if;

  if jsonb_array_length(v_errs) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errs)::text;
  end if;

  if p_kind in ('card', 'cnt', 'wo') then
    v_to := coalesce(v_to, v_today);
    if v_from is null then
      select f.start_date into v_from from public.fiscal_years f where f.company_id = p_company and v_to between f.start_date and f.end_date;
      v_from := coalesce(v_from, make_date(extract(year from v_to)::int, 1, 1));
    end if;
    if v_from > v_to then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'from', 'code', 'after_to')))::text;
    end if;
  end if;

  -- the caller's branches, then the requested ones inside them; the normal warehouses of those branches, then the requested ones inside them
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = p_member and m.company_id = p_company
   where b.company_id = p_company
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req_b is not null and cardinality(v_req_b) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req_b));
  end if;
  select coalesce(array_agg(w.id), '{}'::uuid[]) into v_wh
    from public.warehouses w
   where w.company_id = p_company and w.kind = 'normal' and w.branch_id = any (v_scope)
     and (v_req_w is null or cardinality(v_req_w) = 0 or w.id = any (v_req_w))
     and (v_wh1 is null or w.id = v_wh1);

  return query select v_scope, v_wh,
    cardinality(v_wh) = (select count(*) from public.warehouses w where w.company_id = p_company and w.kind = 'normal'),
    v_req_w, v_item, v_cats, v_wh1, v_from, v_to, v_days, v_zero, v_limit, v_after, v_today, v_tz, v_reason;
end $$;

-- ================================================================ public.report_stock_balances (latest earlier body: 20261218000011_inv_imports_reports.sql)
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
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'bal');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit,
         (array_agg(x.nxt order by x.ord) filter (where x.ord = v_a.o_limit))[1]
    into v_rows, v_trunc, v_next
    from (
      select row_number() over (order by i.code, w.code, coalesce(b.batch_no, '')) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'warehouse_id', w.id, 'warehouse_code', w.code,
               'warehouse_name', w.name_ar, 'batch_id', sb.batch_id, 'batch_no', b.batch_no, 'expiry_date', b.expiry_date,
               'qty', sb.qty::numeric(20, 6), 'base_unit', bu.name_ar, 'display_unit', coalesce(d.uname, bu.name_ar),
               'display_qty', trim_scale(round(sb.qty / coalesce(d.factor, 1), 6))) as j,
             jsonb_build_object('code', i.code, 'warehouse_code', w.code, 'batch_no', coalesce(b.batch_no, '')) as nxt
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
         and (v_a.o_zero or sb.qty <> 0)
         and (v_a.o_item is null or sb.item_id = v_a.o_item)
         and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
         and (v_a.o_after is null
              or (i.code, w.code, coalesce(b.batch_no, '')) > (v_a.o_after ->> 'code', v_a.o_after ->> 'warehouse_code', v_a.o_after ->> 'batch_no'))
       order by i.code, w.code, coalesce(b.batch_no, '')
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('rows', v_rows, 'truncated', v_trunc, 'next', case when v_trunc then v_next end);
end $$;

-- ================================================================ public.report_stock_valuation (latest earlier body: 20261218000011_inv_imports_reports.sql)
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
    select sb.item_id, sum(sb.qty) as qty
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
    select i.id as item_id, i.code, i.name_ar, coalesce(s.qty, 0) as qty, coalesce(ic.avg_cost_base, 0) as avg,
           case when v_a.o_whole then coalesce(ic.stock_value_base, 0)
                else round(coalesce(s.qty, 0) * coalesce(ic.avg_cost_base, 0), 2) end as val
      from ids
      join public.items i on i.company_id = p_company_id and i.id = ids.item_id
      left join s on s.item_id = ids.item_id
      left join public.item_costs ic on ic.company_id = p_company_id and ic.item_id = ids.item_id),
  t as (
    select q.*, sum(q.val) over () as tv, count(*) over () as tc,
           (v_a.o_after is null or q.code > (v_a.o_after ->> 'code')) as keep
      from q where q.qty <> 0 or q.val <> 0),
  r as (select t.*, count(*) filter (where t.keep) over (order by t.code) as rn from t)
  select coalesce(jsonb_agg(jsonb_build_object('item_id', r.item_id, 'code', r.code, 'name_ar', r.name_ar, 'qty', r.qty::numeric(20, 6),
                                               'avg_cost_base', r.avg, 'value', r.val::numeric(20, 2)) order by r.code)
                    filter (where r.keep and r.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) filter (where r.keep) > v_a.o_limit,
         (array_agg(jsonb_build_object('code', r.code) order by r.code) filter (where r.keep and r.rn = v_a.o_limit))[1],
         coalesce(max(r.tv), 0), coalesce(max(r.tc), 0)
    into v_rows, v_trunc, v_next, v_value, v_items
    from r;

  v_totals := jsonb_build_object('value', v_value::numeric(20, 2), 'items', v_items);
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

-- ================================================================ public.report_low_stock (latest earlier body: 20261218000011_inv_imports_reports.sql)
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
          select i.id as item_id, i.code, i.name_ar, 'item' as level, null::text as wcode, i.min_stock as mn, coalesce(sum(sb.qty), 0) as q
            from public.items i
            left join public.stock_balances sb on sb.company_id = i.company_id and sb.item_id = i.id and sb.warehouse_id = any (v_a.o_wh)
           where v_a.o_whole and i.company_id = p_company_id and i.is_active and i.kind = 'stock' and i.min_stock > 0
             and (v_a.o_item is null or i.id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
           group by i.id
          having coalesce(sum(sb.qty), 0) < i.min_stock
          union all
          select i.id, i.code, i.name_ar, 'warehouse', w.code, s.min_stock, coalesce(sum(sb.qty), 0)
            from public.item_warehouse_settings s
            join public.items i on i.company_id = s.company_id and i.id = s.item_id
            join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
            left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
           where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
             and (v_a.o_item is null or i.id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
           group by i.id, w.id, s.min_stock
          having coalesce(sum(sb.qty), 0) < s.min_stock) u
       order by u.code, u.level, u.wcode
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('item_level', v_a.o_whole, 'rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.report_expiry (latest earlier body: 20261218000011_inv_imports_reports.sql)
create or replace function public.report_expiry(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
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
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'exp');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_rows, v_trunc
    from (
      select row_number() over (order by b.expiry_date, b.batch_no, w.code, i.code) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'batch_id', b.id, 'batch_no', b.batch_no,
               'warehouse_code', w.code, 'qty', sb.qty::numeric(20, 6), 'expiry_date', b.expiry_date,
               'status', case when b.expiry_date < v_a.o_today then 'expired' else 'near' end,
               'days_left', b.expiry_date - v_a.o_today) as j
        from public.batches b
        join public.items i on i.company_id = b.company_id and i.id = b.item_id
        join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
       where b.company_id = p_company_id and b.expiry_date is not null
         and b.expiry_date <= v_a.o_today + coalesce(v_a.o_days, i.expiry_alert_days)
         and sb.warehouse_id = any (v_a.o_wh) and sb.qty > 0
         and (v_a.o_item is null or b.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
       order by b.expiry_date, b.batch_no, w.code, i.code
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('days', v_a.o_days, 'rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.report_negative_stock (latest earlier body: 20261218000011_inv_imports_reports.sql)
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
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'neg');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_rows, v_trunc
    from (
      select row_number() over (order by i.code, w.code, coalesce(b.batch_no, '')) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'warehouse_code', w.code, 'batch_no', b.batch_no,
                                'qty', sb.qty::numeric(20, 6), 'warehouse_qty', wq.q::numeric(20, 6)) as j
        from public.stock_balances sb
        cross join lateral (select coalesce(sum(t.qty), 0) as q from public.stock_balances t
                             where t.company_id = sb.company_id and t.warehouse_id = sb.warehouse_id and t.item_id = sb.item_id) wq
        join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
        left join public.batches b on b.company_id = sb.company_id and b.item_id = sb.item_id and b.id = sb.batch_id
       where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh) and sb.qty < 0
         and (v_a.o_item is null or sb.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
       order by i.code, w.code, coalesce(b.batch_no, '')
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.report_slow_moving (latest earlier body: 20261218000011_inv_imports_reports.sql)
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
        left join lateral (select max(m.move_date) as d from public.stock_moves m
                            where m.company_id = p_company_id and m.item_id = s.item_id and m.move_type = 'sale'
                              and m.warehouse_id = any (v_a.o_wh)) ls on true
       where (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/
         and (ls.d is null or ls.d < v_since)
       order by ls.d nulls first, i.code
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('days', v_a.o_days, 'rows', v_rows, 'truncated', v_trunc);
end $$;

-- ================================================================ public.report_count_differences (latest earlier body: 20261218000011_inv_imports_reports.sql)
create or replace function public.report_count_differences(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_cost boolean;
  v_from_ts timestamptz;
  v_to_ts timestamptz;
  v_rows jsonb;
  v_trunc boolean;
  v_lines bigint;
  v_gains bigint;
  v_losses bigint;
  v_gv numeric;
  v_lv numeric;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'cnt');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_from_ts := v_a.o_from::timestamp at time zone v_a.o_tz;
  v_to_ts := (v_a.o_to + 1)::timestamp at time zone v_a.o_tz;

  with q as (
    select k.id as count_id, k.number, k.posted_at, w.code as wcode, i.id as item_id, i.code, i.name_ar, b.batch_no,
           l.book_qty_at_start, l.moves_after_qty, l.counted_qty, l.diff_qty, coalesce(c.cost_amount, 0) as val,
           coalesce(c.cost_diff_amount, 0) as cdiff, coalesce(c.rounding_amount, 0) as rnd
      from public.stock_counts k
      join public.stock_count_lines l on l.company_id = k.company_id and l.count_id = k.id and l.diff_qty <> 0
      join public.items i on i.company_id = l.company_id and i.id = l.item_id
      join public.warehouses w on w.company_id = k.company_id and w.id = k.warehouse_id
      left join public.batches b on b.company_id = l.company_id and b.item_id = l.item_id and b.id = l.batch_id
      left join (select m.source_line_id, kc.cost_amount, kc.cost_diff_amount, kc.rounding_amount
                   from public.stock_moves m
                   join public.stock_move_costs kc on kc.company_id = m.company_id and kc.move_id = m.id
                  where v_cost and m.company_id = p_company_id and m.move_type = 'count_adjust' and m.source_type = 'stock_count') c
        on c.source_line_id = l.id
     where k.company_id = p_company_id and k.status = 'posted' and k.warehouse_id = any (v_a.o_wh)
       and k.posted_at >= v_from_ts and k.posted_at < v_to_ts
       and (v_a.o_item is null or l.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/),
  r as (select q.*, row_number() over (order by q.posted_at, q.number, q.code, coalesce(q.batch_no, '')) as ord from q)
  select coalesce(jsonb_agg(jsonb_build_object('count_id', r.count_id, 'number', r.number, 'posted_at', r.posted_at, 'warehouse_code', r.wcode,
                     'item_id', r.item_id, 'code', r.code, 'name_ar', r.name_ar, 'batch_no', r.batch_no,
                     'book_qty', r.book_qty_at_start, 'moves_after_qty', r.moves_after_qty, 'counted_qty', r.counted_qty,
                     'diff_qty', r.diff_qty, 'status', case when r.diff_qty > 0 then 'gain' else 'loss' end)
                   || case when v_cost then jsonb_build_object('value', r.val, 'cost_diff_amount', r.cdiff, 'rounding_amount', r.rnd) else '{}'::jsonb end
                   order by r.ord) filter (where r.ord <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit, count(*), count(*) filter (where r.diff_qty > 0), count(*) filter (where r.diff_qty < 0),
         coalesce(sum(r.val) filter (where r.val > 0), 0), coalesce(sum(r.val) filter (where r.val < 0), 0)
    into v_rows, v_trunc, v_lines, v_gains, v_losses, v_gv, v_lv
    from r;

  v_totals := jsonb_build_object('lines', v_lines, 'gains', v_gains, 'losses', v_losses);
  if v_cost then
    v_totals := v_totals || jsonb_build_object('gain_value', v_gv, 'loss_value', v_lv, 'net_value', v_gv + v_lv);
  end if;
  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $$;

-- ================================================================ public.report_write_offs (latest earlier body: 20261218000011_inv_imports_reports.sql)
create or replace function public.report_write_offs(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
/*T9-B>*/  v_brand text;/*<T9-B*/
  v_cost boolean;
  v_from_ts timestamptz;
  v_to_ts timestamptz;
  v_rows jsonb;
  v_trunc boolean;
  v_wo bigint;
  v_rev bigint;
  v_val numeric;
  v_by jsonb;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'wo');
/*T9-B>*/  v_brand := lower(nullif(private.trim_ws(p_filters ->> 'brand'), ''));/*<T9-B*/
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_from_ts := v_a.o_from::timestamp at time zone v_a.o_tz;
  v_to_ts := (v_a.o_to + 1)::timestamp at time zone v_a.o_tz;

  with q as materialized (
    select m.id as move_id, m.move_date, m.created_at, m.move_type, abs(m.qty) as qty, a.number, l.reason, i.id as item_id, i.code, i.name_ar,
           w.code as wcode, b.batch_no, - coalesce(kc.cost_amount, 0) as val, pr.id as pair_id, pr.number as pair_number
      from public.stock_moves m
      join public.stock_adjustment_lines l on l.company_id = m.company_id and l.id = m.source_line_id
      join public.stock_adjustments a on a.company_id = m.company_id and a.id = m.source_id
      join public.items i on i.company_id = m.company_id and i.id = m.item_id
      join public.warehouses w on w.company_id = m.company_id and w.id = m.warehouse_id
      left join public.batches b on b.company_id = m.company_id and b.item_id = m.item_id and b.id = m.batch_id
      left join public.stock_move_costs kc on v_cost and kc.company_id = m.company_id and kc.move_id = m.id
      -- the counterpart (R39 round 2): a reversal posts a COPY of the document's lines, and the original document names its reversal
      -- (reversed_by_id) and the reversal its original (reverses_id), so the line of the same line_no in the other document and its move are
      -- primary key / index probes (stock_moves_line_idx). Looked up outside the window and the filters: a reversal made next month still
      -- names the write-off it reverses.
      left join lateral (select p.id, d.number
                           from public.stock_adjustments d
                           join public.stock_adjustment_lines dl on dl.company_id = d.company_id and dl.adjustment_id = d.id and dl.line_no = l.line_no
                           join public.stock_moves p on p.company_id = d.company_id and p.source_line_id = dl.id
                                                    and p.move_type in ('write_off', 'write_off_reversal') and p.move_type <> m.move_type
                          where d.company_id = m.company_id
                            and d.id = (case when m.move_type = 'write_off' then a.reversed_by_id else a.reverses_id end)
                          limit 1) pr on true
     where m.company_id = p_company_id and m.move_type in ('write_off', 'write_off_reversal') and m.warehouse_id = any (v_a.o_wh)
       and m.move_date >= v_from_ts and m.move_date < v_to_ts
       and (v_a.o_reason is null or l.reason = v_a.o_reason)
       and (v_a.o_item is null or m.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))/*T9-B>*/ and (v_brand is null or lower(i.brand) = v_brand)/*<T9-B*/),
  r as (select q.*, row_number() over (order by q.move_date, q.created_at, q.move_id) as ord from q)
  select coalesce(jsonb_agg(jsonb_build_object('move_id', r.move_id, 'date', (r.move_date at time zone v_a.o_tz)::date, 'number', r.number,
                     'kind', case when r.move_type = 'write_off' then 'write_off' else 'reversal' end, 'reason', r.reason, 'item_id', r.item_id,
                     'code', r.code, 'name_ar', r.name_ar, 'warehouse_code', r.wcode, 'batch_no', r.batch_no, 'qty', r.qty::numeric(20, 6),
                     'pair_move_id', r.pair_id, 'pair_number', r.pair_number)
                   || case when v_cost then jsonb_build_object('value', r.val) else '{}'::jsonb end
                   order by r.ord) filter (where r.ord <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit, count(*) filter (where r.move_type = 'write_off'), count(*) filter (where r.move_type = 'write_off_reversal'),
         coalesce(sum(r.val), 0),
         (select coalesce(jsonb_agg(jsonb_build_object('reason', g.reason, 'written_off', g.wo, 'reversed', g.rev)
                                    || case when v_cost then jsonb_build_object('value', g.val) else '{}'::jsonb end order by g.reason), '[]'::jsonb)
            from (select r2.reason, count(*) filter (where r2.move_type = 'write_off') as wo,
                         count(*) filter (where r2.move_type = 'write_off_reversal') as rev, coalesce(sum(r2.val), 0) as val
                    from r r2 group by r2.reason) g)
    into v_rows, v_trunc, v_wo, v_rev, v_val, v_by
    from r;

  v_totals := jsonb_build_object('written_off', v_wo, 'reversed', v_rev, 'by_reason', v_by);
  if v_cost then
    v_totals := v_totals || jsonb_build_object('value', v_val);
  end if;
  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $$;
