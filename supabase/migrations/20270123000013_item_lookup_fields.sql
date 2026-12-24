-- T009 PR B, 4: the items' search answers with the new fields (بحث الأصناف).
-- Marks as 20270123000010.
--
-- Decisions
--   A. New keys only: is_sellable, is_purchasable, description, brand, thumb_path, sale_unit_id, purchase_unit_id (units.id) and, for each unit, min_price
--      {native, currency, amount}, made as the unit's price is made. A price is readable by every member (item_prices), so its floor is too.
--   B. The call has no word for what the search is for and its arguments do not change, so it still answers items that are not for sale or not bought; the
--      app leaves them out. So that they never push the others out of the 20, the first 20 sellable and the first 20 purchasable matches come too.
-- Redefined (same signature, volatility, security, settings and grants): public.item_lookup.
set local lock_timeout = '5s';

-- ================================================================ public.item_lookup (latest earlier body: 20261218000001_inv_catalog.sql)
create or replace function public.item_lookup(p_company_id uuid, p_query text, p_branch_id uuid,
                                              p_price_list_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_q text := btrim(p_query);
  v_like text;
  v_list uuid;
  v_step numeric;
  v_at timestamptz := clock_timestamp();
  v_rate numeric;
  v_age int;
  v_items jsonb;
  v_warnings jsonb := '[]'::jsonb;
begin
  -- the catalog is readable by every member (RLS); the branch must be in the caller's scope
  perform private.authorize(p_company_id, null, p_branch_id, false);

  if v_q is null or v_q = '' or char_length(v_q) > 100 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'query', 'code', 'invalid')))::text;
  end if;
  v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  if p_price_list_id is not null then
    if not exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = p_price_list_id) then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_list := p_price_list_id;
  else
    select l.id into v_list from public.price_lists l where l.company_id = p_company_id and l.is_default;
  end if;

  select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number'
              then (c.settings ->> 'price_rounding_step')::numeric end
    into v_step from public.companies c where c.id = p_company_id;

  -- the USD rate at this instant (null when the company has none: USD amounts are then null and RATE_MISSING is raised)
  begin
    v_rate := private.current_rate(p_company_id, 'USD', v_at);
    v_age := private.rate_age_minutes(p_company_id, 'USD', v_at);
  exception when sqlstate 'P0001' then
    v_rate := null;
  end;

  with m as (
    select b.item_id, 0 as rnk, b.item_unit_id as matched, 1.0::real as sim
      from public.item_barcodes b where b.company_id = p_company_id and b.barcode = v_q
    union all
    select i.id, 1, null::uuid, 1.0::real
      from public.items i where i.company_id = p_company_id and lower(i.code) = lower(v_q)
    union all
    select i.id, 2, null::uuid, extensions.similarity(i.name_ar, v_q)
      from public.items i
     where i.company_id = p_company_id
       and (i.name_ar operator(extensions.%) v_q or i.name_ar ilike v_like escape '\')
  ), best as (
    select distinct on (m.item_id) m.item_id, m.rnk, m.matched, m.sim
      from m order by m.item_id, m.rnk, m.sim desc
  ), top as (
/*T9-B was "    select i.*, best.rnk, best.sim, best.matched as matched_unit
      from best join public.items i on i.company_id = p_company_id and i.id = best.item_id
     where i.is_active
     order by best.rnk, best.sim desc, i.name_ar, i.id
     limit 20
"*/    -- the first 20 of all, and the first 20 that may be sold and that may be bought: a screen that offers one kind never loses it to the other
    select x.* from (
      select i.*, best.rnk, best.sim, best.matched as matched_unit,
             row_number() over (order by best.rnk, best.sim desc, i.name_ar, i.id) as n_all,
             row_number() over (partition by i.is_sellable order by best.rnk, best.sim desc, i.name_ar, i.id) as n_sale,
             row_number() over (partition by i.is_purchasable order by best.rnk, best.sim desc, i.name_ar, i.id) as n_buy
        from best join public.items i on i.company_id = p_company_id and i.id = best.item_id
       where i.is_active) x
     where x.n_all <= 20 or (x.is_sellable and x.n_sale <= 20) or (x.is_purchasable and x.n_buy <= 20)
/*<T9-B*/  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', t.id, 'code', t.code, 'name_ar', t.name_ar, 'name_en', t.name_en, 'kind', t.kind,
           'base_unit_id', t.base_unit_id, 'price_currency', t.price_currency, 'tax_id', t.tax_id,
           'track_batches', t.track_batches, 'is_weighed', t.is_weighed, 'scale_code', t.scale_code,
           'expiry_alert_days', t.expiry_alert_days,
/*T9-B>*/           'is_sellable', t.is_sellable, 'is_purchasable', t.is_purchasable, 'description', t.description, 'brand', t.brand, 'thumb_path', t.thumb_path,
           'sale_unit_id', t.sale_unit_id, 'purchase_unit_id', t.purchase_unit_id,/*<T9-B*/
           'match', case t.rnk when 0 then 'barcode' when 1 then 'code' else 'name' end,
           'matched_item_unit_id', coalesce(t.matched_unit,
              (select iu.id from public.item_units iu where iu.company_id = p_company_id and iu.item_id = t.id
                  and iu.unit_id = t.base_unit_id)),
           'units', (select coalesce(jsonb_agg(jsonb_build_object(
                        'item_unit_id', iu.id, 'unit_id', iu.unit_id, 'name_ar', un.name_ar, 'factor', iu.factor,
                        'barcodes', coalesce((select jsonb_agg(b.barcode order by b.barcode) from public.item_barcodes b
                                               where b.company_id = p_company_id and b.item_unit_id = iu.id), '[]'::jsonb),
                        'price', case when p.native is null then null else jsonb_build_object(
                                   'native', p.native, 'currency', t.price_currency, 'source', p.src,
                                   'amount', case when t.price_currency = 'USD'
                                                  then private.round_to_step(p.native * v_rate, v_step)
                                                  else private.round_money(p.native, 2) end) end/*T9-B>*/,
                        -- the lowest price of this unit, converted and rounded as its price is (null = the item has none)
                        'min_price', case when t.min_sale_price is null then null else jsonb_build_object(
                                   'native', t.min_sale_price * iu.factor, 'currency', t.price_currency,
                                   'amount', case when t.price_currency = 'USD'
                                                  then private.round_to_step(t.min_sale_price * iu.factor * v_rate, v_step)
                                                  else private.round_money(t.min_sale_price * iu.factor, 2) end) end/*<T9-B*/)
                        order by iu.factor, iu.id), '[]'::jsonb)
                       from public.item_units iu
                       join public.units un on un.company_id = p_company_id and un.id = iu.unit_id
                       left join lateral (
                         select coalesce(bp.price, lp.price) as native,
                                case when bp.price is not null then 'branch' else 'list' end as src
                           from (select 1) one
                           left join public.branch_item_prices bp
                             on bp.company_id = p_company_id and bp.branch_id = p_branch_id
                            and bp.price_list_id = v_list and bp.item_unit_id = iu.id
                           left join public.item_prices lp
                             on lp.company_id = p_company_id and lp.price_list_id = v_list and lp.item_unit_id = iu.id) p on true
                      where iu.company_id = p_company_id and iu.item_id = t.id)
         ) order by t.rnk, t.sim desc, t.name_ar, t.id), '[]'::jsonb)
    into v_items
    from top t;

  if jsonb_path_exists(v_items, '$[*].units[*].price ? (@.currency == "USD")') then
    if v_rate is null then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_MISSING');
    elsif v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
    end if;
  end if;

  return jsonb_build_object('price_list_id', v_list, 'items', v_items, 'warnings', v_warnings);
end $$;
