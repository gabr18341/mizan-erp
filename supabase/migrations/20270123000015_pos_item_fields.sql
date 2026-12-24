-- T009 PR B, 6: the till learns the items' new fields (حقول الأصناف في نقطة البيع).
-- Marks as 20270123000010.
--
-- Four new keys on each item of pos_bootstrap and pos_delta: is_sellable, sale_unit_id (units.id, null = the base unit), min_sale_price (one base unit,
-- the item's price_currency), thumb_path (an object of item-images the till may keep; never its bytes). An older till ignores them and keeps selling.
-- An item that is not for sale still comes: the till says why a scanned code is not sold, and a held cart that has it keeps its line's name.
-- A change of any of them stamps the item (pos_touch_items), so the next delta carries it.
-- Redefined (same signature, volatility, security, settings and grants): private.pos_items_json.
set local lock_timeout = '5s';

-- ================================================================ private.pos_items_json (latest earlier body: 20270112000006_pos_server.sql)
create or replace function private.pos_items_json(p_company uuid, p_branch uuid, p_items uuid[])
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'name_en', i.name_en, 'category_id', i.category_id,
           'kind', i.kind, 'base_unit_id', i.base_unit_id, 'price_currency', i.price_currency, 'tax_id', i.tax_id, 'track_batches', i.track_batches,
           'is_weighed', i.is_weighed, 'scale_code', i.scale_code, 'is_active', i.is_active,/*T9-B>*/
           'is_sellable', i.is_sellable, 'sale_unit_id', i.sale_unit_id, 'min_sale_price', i.min_sale_price, 'thumb_path', i.thumb_path,/*<T9-B*/
           'units', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'unit_id', u.unit_id, 'factor', u.factor,
                        'barcodes', (select coalesce(jsonb_agg(b.barcode order by b.barcode), '[]'::jsonb) from public.item_barcodes b
                                      where b.company_id = p_company and b.item_id = i.id and b.item_unit_id = u.id),
                        'prices', (select coalesce(jsonb_agg(jsonb_build_object('price_list_id', pl.id, 'price', coalesce(bp.price, ip.price)) order by pl.id), '[]'::jsonb)
                                     from public.price_lists pl
                                     left join public.item_prices ip on ip.company_id = pl.company_id and ip.price_list_id = pl.id and ip.item_unit_id = u.id
                                     left join public.branch_item_prices bp on bp.company_id = pl.company_id and bp.branch_id = p_branch
                                                                            and bp.price_list_id = pl.id and bp.item_unit_id = u.id
                                    where pl.company_id = p_company and pl.is_active and coalesce(bp.price, ip.price) is not null))
                      order by u.factor, u.id), '[]'::jsonb)
                       from public.item_units u where u.company_id = p_company and u.item_id = i.id))
         order by i.code), '[]'::jsonb)
    from public.items i
   where i.company_id = p_company and (case when p_items is null then i.is_active else i.id = any (p_items) end);
$$;
