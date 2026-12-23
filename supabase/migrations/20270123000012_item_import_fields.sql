-- T009 PR B, 3: the items' import takes the optional fields (استيراد حقول الأصناف), all but the image.
-- Marks as 20270123000010.
--
-- New columns: sale_unit and purchase_unit (a unit of the row, by name; not_in_item), is_sellable and is_purchasable (yes / no; blank = yes),
-- min_sale_price (takes inventory.prices.manage, as the two prices), reorder_qty, preferred_supplier (its code, else its name: not_found, ambiguous,
-- inactive; a member who may not read the suppliers finds none), description, brand, hs_code, weight_kg, volume_m3. item_upsert's rules; 0 = none.
-- Redefined (same signatures, volatility, security, settings and grants): private.import_items_rows, public.import_items_validate,
--   public.import_items_apply.
set local lock_timeout = '5s';

-- ================================================================ private.import_items_rows (latest earlier body: 20261218000012_inv_ui_reads.sql)
create or replace function private.import_items_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_import_items_rows$
declare
  v_errs jsonb[] := '{}';
  v_post jsonb[] := '{}';
  v_items jsonb[] := '{}';
  v_units jsonb[] := '{}';
  v_bcs jsonb[] := '{}';
  v_prices jsonb[] := '{}';
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_last int;
  v_n0 int;
  v_k text;
  v_t text;
  v_txt text;
  v_bad boolean;
  v_num numeric;
  v_uar jsonb;
  v_uen jsonb;
  v_cats jsonb;
  v_taxes jsonb;
  v_newcat jsonb := '{}'::jsonb;
  v_newun jsonb := '{}'::jsonb;
  v_list_retail uuid;
  v_list_whole uuid;
  v_code text;
  v_name text;
  v_cat_txt text;
  v_cat_id uuid;
  v_tax_txt text;
  v_tax_id uuid;
  v_cur text;
  v_min numeric;
  v_ret numeric;
  v_who numeric;
  v_track boolean;
  v_weighed boolean;
  v_wbad boolean;
  v_scale text;
  v_sbad boolean;
  v_schars boolean;
  v_base_name text;
  v_base_id uuid;
  v_base_key text;
  v_base_listed boolean;
  v_part text;
  v_uname text;
  v_ftxt text;
  v_factor numeric;
  v_uid uuid;
  v_ukey text;
  v_seen text[];
  v_uinv boolean;
  v_udup boolean;
  v_ubase boolean;
  v_ents jsonb[];
  v_btok text[];
  v_rowbc text[];
  v_binv boolean;
  v_e jsonb;
  v_errors jsonb;
  v_entries int := 0;
  v_max_entries constant int := 30000;
  v_uj jsonb;
  v_uinact boolean;
  v_ufmt boolean;
  v_fmt boolean;
  v_bchars boolean;
  v_base_frac boolean;                              -- T003 9c (R52)
/*T9-B>*/  v_sups jsonb := '{}'::jsonb;                      -- the suppliers by lower-case code, else name: {id, a (active), n}
  v_opt jsonb;                                      -- the row's optional fields, as public.items keeps them
  v_ecode text;/*<T9-B*/
begin
  -- units by lower(private.trim_ws(name_ar)) (one unit per such name: units_company_name_ci_uq) and by lower(name_en): {id, a (is_active)}
  select coalesce(jsonb_object_agg(lower(private.trim_ws(u.name_ar)), jsonb_build_object('id', u.id, 'a', u.is_active, 'f', u.allows_fractions)), '{}'::jsonb) into v_uar
    from public.units u where u.company_id = p_company;
  select coalesce(jsonb_object_agg(x.k, x.j), '{}'::jsonb) into v_uen
    from (select lower(u.name_en) as k, (array_agg(jsonb_build_object('id', u.id, 'a', u.is_active, 'f', u.allows_fractions) order by u.created_at, u.id))[1] as j
            from public.units u where u.company_id = p_company and u.name_en is not null group by lower(u.name_en)) x;
  select coalesce(jsonb_object_agg(x.name_ar, jsonb_build_object('n', x.n, 'id', x.id, 'a', x.a)), '{}'::jsonb) into v_cats
    from (select c.name_ar, count(*) as n, (array_agg(c.id order by c.id))[1] as id, bool_and(c.is_active) as a
            from public.item_categories c where c.company_id = p_company group by c.name_ar) x;
  select coalesce(jsonb_object_agg(x.name_ar, jsonb_build_object('n', x.n, 'id', x.id)), '{}'::jsonb) into v_taxes
    from (select t.name_ar, count(*) as n, (array_agg(t.id order by t.id))[1] as id
            from public.taxes t where t.company_id = p_company and t.is_active group by t.name_ar) x;
/*T9-B>*/  -- the suppliers, for a member who may read them (suppliers_select); for anyone else a named supplier is not found
  if exists (select 1 from jsonb_array_elements(p_rows) r where jsonb_typeof(r) = 'object' and coalesce(jsonb_typeof(r -> 'preferred_supplier'), 'null') <> 'null')
     and exists (select 1 from unnest(array['purchases.suppliers.manage', 'purchases.invoice.post', 'purchases.order.create', 'purchases.payment.post',
                                            'purchases.return.post']) p where private.has_permission(p_company, p)) then
    select coalesce(jsonb_object_agg(x.k, x.j), '{}'::jsonb) into v_sups
      from (select distinct on (y.k) y.k, jsonb_build_object('id', y.id, 'a', y.is_active, 'n', count(*) over (partition by y.k, y.o)) as j
              from (select lower(s.code) as k, 1 as o, s.id, s.is_active from public.suppliers s where s.company_id = p_company
                    union all
                    select lower(private.trim_ws(s.name)), 2, s.id, s.is_active from public.suppliers s where s.company_id = p_company) y
             order by y.k, y.o, y.id) x;
  end if;/*<T9-B*/
  select l.id into v_list_retail from public.price_lists l where l.company_id = p_company and l.is_default and l.is_active;
  select l.id into v_list_whole from public.price_lists l where l.company_id = p_company and l.name_ar = 'جملة' and l.is_active;

  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    -- every per-row variable starts empty: nothing of an earlier row may leak into this one
    v_code := null; v_name := null; v_cat_txt := null; v_cat_id := null; v_tax_txt := null; v_tax_id := null; v_cur := 'SDG';
    v_min := null; v_ret := null; v_who := null; v_track := false; v_weighed := false; v_wbad := false; v_scale := null; v_sbad := false; v_schars := false;
    v_base_name := null; v_base_id := null; v_base_key := null; v_base_listed := false; v_seen := '{}'; v_uinv := false; v_udup := false;
    v_ubase := false; v_ents := '{}'; v_btok := '{}'; v_binv := false; v_uinact := false; v_ufmt := false; v_bchars := false;
    v_base_frac := false;                           -- T003 9c (R52): a unit the import creates does not take fractions

    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select jsonb_object_keys(v_row) loop
      if v_k not in ('code', 'name_ar', 'category', 'base_unit', 'units', 'barcodes', 'price_currency', 'price_retail', 'price_wholesale',
                     'tax', 'min_stock', 'track_batches', 'is_weighed', 'scale_code'/*T9-B>*/, 'sale_unit', 'purchase_unit', 'is_sellable', 'is_purchasable',
                     'min_sale_price', 'reorder_qty', 'preferred_supplier', 'description', 'brand', 'hs_code', 'weight_kg', 'volume_m3'/*<T9-B*/) then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      end if;
    end loop;

    -- ---------------------------------------------------------------- code, name
    v_t := jsonb_typeof(v_row -> 'code');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
    else
      v_code := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'code'), '') end;
      if v_code is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'required'));
      elsif char_length(v_code) > 60 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
      elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid_chars'));   -- final fix wave (I-4), as item_upsert
      end if;
    end if;
    v_t := jsonb_typeof(v_row -> 'name_ar');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'invalid'));
    else
      v_name := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'name_ar'), '') end;
      if v_name is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'required'));
      elsif char_length(v_name) > 200 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'invalid'));
      end if;
    end if;

    -- ---------------------------------------------------------------- category: found by its name anywhere in the tree, else created at the top
    v_t := jsonb_typeof(v_row -> 'category');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'invalid'));
    else
      v_cat_txt := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'category'), '') end;
      if v_cat_txt is not null then
        if char_length(v_cat_txt) > 120 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'invalid'));
        elsif v_cats ? v_cat_txt then
          if (v_cats -> v_cat_txt ->> 'n')::int > 1 then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'ambiguous'));
          elsif not (v_cats -> v_cat_txt ->> 'a')::boolean then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'inactive'));
          else
            v_cat_id := (v_cats -> v_cat_txt ->> 'id')::uuid;
          end if;
        elsif not (v_newcat ? v_cat_txt) then
          v_newcat := v_newcat || jsonb_build_object(v_cat_txt, true);
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- tax: the name of an active tax
    v_t := jsonb_typeof(v_row -> 'tax');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'tax', 'code', 'invalid'));
    else
      v_tax_txt := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'tax'), '') end;
      if v_tax_txt is not null then
        if not (v_taxes ? v_tax_txt) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'tax', 'code', 'not_found'));
        elsif (v_taxes -> v_tax_txt ->> 'n')::int > 1 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'tax', 'code', 'ambiguous'));
        else
          v_tax_id := (v_taxes -> v_tax_txt ->> 'id')::uuid;
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- currency
    v_t := jsonb_typeof(v_row -> 'price_currency');
    if v_t in ('boolean', 'array', 'object', 'number') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'price_currency', 'code', 'invalid'));
    elsif v_t = 'string' and private.trim_ws(v_row ->> 'price_currency') <> '' then
      v_cur := upper(private.trim_ws(v_row ->> 'price_currency'));
      if v_cur not in ('SDG', 'USD') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'price_currency', 'code', 'invalid'));
        v_cur := 'SDG';
      end if;
    end if;

    -- ---------------------------------------------------------------- numbers: min_stock (6 decimals), the two prices (4 decimals), all >= 0
    foreach v_k in array array['min_stock', 'price_retail', 'price_wholesale'] loop
      v_num := null; v_txt := null; v_bad := false; v_fmt := false;
      v_t := jsonb_typeof(v_row -> v_k);
      if v_t in ('string', 'number') then
        v_txt := nullif(private.trim_ws(v_row ->> v_k), '');
      elsif v_t in ('boolean', 'array', 'object') then
        v_bad := true;
      end if;
      if v_txt is not null then
        if v_txt ~ '[,،٬]' then
          v_fmt := true;       -- a decimal comma or a thousands mark: 1,5 and 1,500 cannot be told apart, so none is guessed
        else
          v_txt := translate(v_txt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫', '01234567890123456789.');   -- Arabic-Indic and Persian digits, the Arabic decimal separator
        end if;
        if v_fmt then
          null;
        elsif v_txt !~ '^[0-9]+([.][0-9]+)?$' then
          v_bad := true;
        else
          v_num := v_txt::numeric;
          if v_k = 'min_stock' then
            if v_num >= 100000000000000 or v_num <> round(v_num, 6) then v_bad := true; end if;
          elsif v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
            v_bad := true;
          end if;
        end if;
      end if;
      if v_fmt then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'number_format'));
        v_num := null;
      elsif v_bad then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
        v_num := null;
      elsif v_num is not null and v_k = 'price_retail' and v_list_retail is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'no_price_list'));
        v_num := null;
      elsif v_num is not null and v_k = 'price_wholesale' and v_list_whole is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'no_price_list'));
        v_num := null;
      end if;
      if v_k = 'min_stock' then v_min := v_num;
      elsif v_k = 'price_retail' then v_ret := v_num;
      else v_who := v_num;
      end if;
    end loop;

    -- ---------------------------------------------------------------- booleans
    foreach v_k in array array['track_batches', 'is_weighed'] loop
      v_bad := false;
      v_t := jsonb_typeof(v_row -> v_k);
      if v_t in ('boolean', 'number', 'string') then
        v_txt := lower(private.trim_ws(v_row ->> v_k));
        if v_txt in ('true', '1', 'yes', 'y', 'نعم') then
          if v_k = 'track_batches' then v_track := true; else v_weighed := true; end if;
        elsif v_txt not in ('', 'false', '0', 'no', 'n', 'لا') then
          v_bad := true;
        end if;
      elsif v_t in ('array', 'object') then
        v_bad := true;
      end if;
      if v_bad then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
        if v_k = 'is_weighed' then v_wbad := true; end if;
      end if;
    end loop;

    -- ---------------------------------------------------------------- scale code (canonical: no leading zeros) and the weighed flag
    v_t := jsonb_typeof(v_row -> 'scale_code');
    if v_t in ('boolean', 'array', 'object') then
      v_sbad := true;
    elsif v_t in ('string', 'number') and private.trim_ws(v_row ->> 'scale_code') <> '' then
      v_txt := private.trim_ws(v_row ->> 'scale_code');
      if v_txt ~ '[^\x01-\x7F]' then
        v_sbad := true; v_schars := true;        -- Arabic-Indic or Persian digits, a mark inside the code: invalid_chars, as for a barcode
      elsif v_txt !~ '^[0-9]{1,12}$' then
        v_sbad := true;
      else
        v_scale := regexp_replace(v_txt, '^0+(?=[0-9])', '');
      end if;
    end if;
    if v_sbad then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', case when v_schars then 'invalid_chars' else 'invalid' end));
    elsif not v_wbad then
      if v_weighed and v_scale is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', 'required'));
      elsif not v_weighed and v_scale is not null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', 'not_allowed'));
      end if;
    end if;

    -- ---------------------------------------------------------------- base unit: by its arabic name, then its english name, else created
    v_t := jsonb_typeof(v_row -> 'base_unit');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'invalid'));
    else
      v_base_name := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'base_unit'), '') end;
      if v_base_name is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'required'));
      elsif char_length(v_base_name) > 60 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'invalid'));
        v_base_name := null;
      else
        v_uj := v_uar -> lower(v_base_name);
        if v_uj is null then v_uj := v_uen -> lower(v_base_name); end if;
        v_base_id := (v_uj ->> 'id')::uuid;
        v_base_frac := coalesce((v_uj ->> 'f')::boolean, false);   -- T003 9c (R52)
        if v_uj is not null and not (v_uj ->> 'a')::boolean then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'inactive'));
        end if;
        v_base_key := coalesce(v_base_id::text, 'n:' || lower(v_base_name));
        if v_base_id is null and not (v_newun ? lower(v_base_name)) then
          v_newun := v_newun || jsonb_build_object(lower(v_base_name), v_base_name);      -- key: the case-insensitive name, value: the first spelling
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- units "name:factor;name:factor" (the base unit is always factor 1)
    v_t := jsonb_typeof(v_row -> 'units');
    if v_t in ('boolean', 'array', 'object') then
      v_uinv := true;
    elsif v_t in ('string', 'number') and private.trim_ws(v_row ->> 'units') <> '' then
      foreach v_part in array regexp_split_to_array(private.trim_ws(v_row ->> 'units'), '\s*[;؛]\s*') loop
        v_part := private.trim_ws(v_part);
        if v_part = '' then continue; end if;
        if v_part !~ '^[^:]+:[^:]+$' then v_uinv := true; continue; end if;
        v_uname := private.trim_ws(split_part(v_part, ':', 1));
        v_ftxt := private.trim_ws(split_part(v_part, ':', 2));
        if v_ftxt ~ '[,،٬]' then v_ufmt := true; continue; end if;
        v_ftxt := translate(v_ftxt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫', '01234567890123456789.');
        if v_uname = '' or char_length(v_uname) > 60 or v_ftxt !~ '^[0-9]+([.][0-9]{1,6})?$' then
          v_uinv := true;
          continue;
        end if;
        v_factor := v_ftxt::numeric;
        if v_factor <= 0 or v_factor >= 100000000000000 then v_uinv := true; continue; end if;
        v_uj := v_uar -> lower(v_uname);
        if v_uj is null then v_uj := v_uen -> lower(v_uname); end if;
        v_uid := (v_uj ->> 'id')::uuid;
        v_ukey := coalesce(v_uid::text, 'n:' || lower(v_uname));
        if v_base_key is not null and v_ukey = v_base_key then
          -- the base unit named again: the same name with factor 1 is accepted, another factor or another name for it is not
          if lower(v_uname) = lower(v_base_name) and not v_base_listed then
            v_base_listed := true;
            if v_factor <> 1 then v_ubase := true; end if;
          else
            v_udup := true;
          end if;
          continue;
        end if;
        if v_ukey = any (v_seen) then v_udup := true; continue; end if;
        v_seen := array_append(v_seen, v_ukey);
        if v_uj is not null and not (v_uj ->> 'a')::boolean then v_uinact := true; end if;
        if v_uid is null and not (v_newun ? lower(v_uname)) then
          v_newun := v_newun || jsonb_build_object(lower(v_uname), v_uname);
        end if;
        v_ents := array_append(v_ents, jsonb_build_object('unit_id', v_uid, 'name', lower(v_uname), 'factor', v_factor));
      end loop;
      if cardinality(v_seen) + 1 > 20 then v_uinv := true; end if;
    end if;
    if v_uinv then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'invalid')); end if;
    if v_udup then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'duplicate')); end if;
    if v_ubase then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'base_factor')); end if;
    if v_ufmt then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'number_format')); end if;
    if v_uinact then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'inactive')); end if;
    -- T003 9c (R52): as item_upsert, a factor that is not a whole number needs a base unit that takes fractions (the flag is read again FOR SHARE,
    -- so a concurrent unit_upsert that turns it off and this import never pass each other)
    if exists (select 1 from unnest(v_ents) x where (x ->> 'factor')::numeric <> trunc((x ->> 'factor')::numeric)) then
      if v_base_frac and v_base_id is not null then
        select u.allows_fractions into v_base_frac from public.units u where u.company_id = p_company and u.id = v_base_id for share;
      end if;
      if not coalesce(v_base_frac, false) then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'fraction_base'));
      end if;
    end if;

/*T9-B>*/    -- ---------------------------------------------------------------- the optional fields, item_upsert's rules (a unit, a supplier by name)
    v_opt := '{}'::jsonb;
    foreach v_k in array array['sale_unit', 'purchase_unit', 'is_sellable', 'is_purchasable', 'min_sale_price', 'reorder_qty', 'preferred_supplier',
                               'description', 'brand', 'hs_code', 'weight_kg', 'volume_m3'] loop
      v_t := jsonb_typeof(v_row -> v_k);
      v_ecode := null;
      if v_t in ('array', 'object') or (v_t = 'boolean' and v_k not in ('is_sellable', 'is_purchasable')) then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
        continue;
      end if;
      v_txt := nullif(private.trim_ws(replace(v_row ->> v_k, E'\r\n', E'\n')), '');
      continue when v_txt is null;
      if v_k in ('sale_unit', 'purchase_unit') then
        v_uj := v_uar -> lower(v_txt);
        if v_uj is null then v_uj := v_uen -> lower(v_txt); end if;
        v_ukey := coalesce(v_uj ->> 'id', 'n:' || lower(v_txt));
        if v_ukey is not distinct from v_base_key then
          null;                                     -- the base unit = no default
        elsif v_ukey = any (coalesce(v_seen, '{}')) then
          v_opt := v_opt || jsonb_build_object(v_k || '_id', v_uj -> 'id', v_k, lower(v_txt));
        else
          v_ecode := 'not_in_item';
        end if;
      elsif v_k in ('is_sellable', 'is_purchasable') then
        if lower(v_txt) in ('false', '0', 'no', 'n', 'لا') then
          v_opt := v_opt || jsonb_build_object(v_k, false);
        elsif lower(v_txt) not in ('true', '1', 'yes', 'y', 'نعم') then
          v_ecode := 'invalid';
        end if;
      elsif v_k = 'preferred_supplier' then
        if not v_sups ? lower(v_txt) then v_ecode := 'not_found';
        elsif (v_sups -> lower(v_txt) ->> 'n')::int > 1 then v_ecode := 'ambiguous';
        elsif not (v_sups -> lower(v_txt) ->> 'a')::boolean then v_ecode := 'inactive';
        else v_opt := v_opt || jsonb_build_object('preferred_supplier_id', v_sups -> lower(v_txt) -> 'id');
        end if;
      elsif v_k in ('description', 'brand', 'hs_code') then
        if v_k = 'hs_code' then
          v_txt := regexp_replace(translate(v_txt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'), '[ .-]', '', 'g');
        end if;
        if (case v_k when 'description' then char_length(v_txt) <= 2000 and v_txt !~ '[\u0001-\u0008\u000b-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'
                    when 'brand' then char_length(v_txt) <= 100 and v_txt !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
                    else v_txt ~ '^[0-9]{6,12}$' end) then
          v_opt := v_opt || jsonb_build_object(v_k, v_txt);
        else
          v_ecode := 'invalid';
        end if;
      elsif v_txt ~ '[,،٬]' then
        v_ecode := 'number_format';
      else
        v_txt := translate(v_txt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫', '01234567890123456789.');
        if v_txt !~ '^[0-9]{1,16}([.][0-9]+)?$' or v_txt::numeric >= (case when v_k = 'min_sale_price' then 10000000000000000 else 100000000000000 end)
           or v_txt::numeric <> round(v_txt::numeric, case when v_k = 'min_sale_price' then 4 else 6 end) then
          v_ecode := 'invalid';
        elsif v_txt::numeric > 0 then
          v_opt := v_opt || jsonb_build_object(v_k, v_txt::numeric);
        end if;
      end if;
      if v_ecode is not null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', v_ecode));
      end if;
    end loop;/*<T9-B*/
    -- ---------------------------------------------------------------- barcodes "a;b" of the base unit (the duplicates come from the set-based pass below)
    v_t := jsonb_typeof(v_row -> 'barcodes');
    if v_t in ('boolean', 'array', 'object') then
      v_binv := true;
    elsif v_t in ('string', 'number') and private.trim_ws(v_row ->> 'barcodes') <> '' then
      foreach v_part in array regexp_split_to_array(private.trim_ws(v_row ->> 'barcodes'), '\s*[;؛]\s*') loop
        v_part := private.trim_ws(v_part);
        if v_part = '' then continue; end if;
        if char_length(v_part) > 64 or v_part ~ '[\u0001-\u0020\u007f]' then   -- final fix wave (I-4): explicit code points, as item_upsert
          v_binv := true;
        elsif v_part !~ '^[\u0021-\u007e]+$' then
          v_bchars := true;      -- Arabic-Indic digits and any other non-ASCII character: a scanner never emits them
        else
          v_btok := array_append(v_btok, v_part);
        end if;
      end loop;
      if cardinality(v_btok) > 20 then v_binv := true; end if;
    end if;
    if v_binv then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'barcodes', 'code', 'invalid')); end if;
    if v_bchars then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'barcodes', 'code', 'invalid_chars')); end if;

    -- the size of the work: the item, its units (the base unit included), barcodes and prices (see decision B)
    v_entries := v_entries + 2 + cardinality(v_seen) + cardinality(v_btok)
                 + case when v_ret is not null then 1 else 0 end + case when v_who is not null then 1 else 0 end;
    if v_entries > v_max_entries then
      return jsonb_build_object('too_many_entries', true, 'max_entries', v_max_entries);
    end if;

    -- ---------------------------------------------------------------- the resolved row (only of a row without errors)
    if cardinality(v_errs) = v_n0 then
      v_items := array_append(v_items, jsonb_build_object('row', v_i, 'ck', lower(v_code), 'code', v_code, 'name_ar', v_name,
        'cat_id', v_cat_id, 'cat_name', case when v_cat_id is null then v_cat_txt end,
        'base_unit_id', v_base_id, 'base_unit', case when v_base_id is null then lower(v_base_name) end,
        'currency', v_cur, 'tax_id', v_tax_id, 'track', v_track, 'weighed', v_weighed, 'scale', v_scale, 'min_stock', v_min)/*T9-B>*/ || v_opt/*<T9-B*/);
      v_units := array_append(v_units, jsonb_build_object('ck', lower(v_code), 'unit_id', v_base_id, 'name', lower(v_base_name), 'factor', 1));
      foreach v_e in array v_ents loop
        v_units := array_append(v_units, jsonb_build_object('ck', lower(v_code)) || v_e);
      end loop;
      foreach v_part in array v_btok loop
        v_bcs := array_append(v_bcs, jsonb_build_object('ck', lower(v_code), 'barcode', v_part));
      end loop;
      if v_ret is not null then
        v_prices := array_append(v_prices, jsonb_build_object('ck', lower(v_code), 'list_id', v_list_retail, 'price', v_ret));
      end if;
      if v_who is not null then
        v_prices := array_append(v_prices, jsonb_build_object('ck', lower(v_code), 'list_id', v_list_whole, 'price', v_who));
      end if;
    end if;
  end loop;

  -- ---------------------------------------------------------------- the payload-wide pass: codes, barcodes and scale codes already taken or repeated
  v_last := case when v_trunc then v_i - 1 else v_i end;
  select coalesce(array_agg(q.e order by q.n, q.o), '{}'::jsonb[]) into v_post
    from (
      with r as (
        select x.n::int as n, x.v from jsonb_array_elements(p_rows) with ordinality x(v, n)
         where x.n <= v_last and jsonb_typeof(x.v) = 'object'),
      c as (
        select r.n, lower(private.trim_ws(r.v ->> 'code')) as k from r
         where jsonb_typeof(r.v -> 'code') in ('string', 'number') and private.trim_ws(r.v ->> 'code') <> '' and char_length(private.trim_ws(r.v ->> 'code')) <= 60),
      cx as (select c.n, c.k, row_number() over (partition by c.k order by c.n) as rn from c),
      b as (
        select r.n, private.trim_ws(t.tok) as tok
          from r, lateral regexp_split_to_table(case when jsonb_typeof(r.v -> 'barcodes') in ('string', 'number')
                                                     then private.trim_ws(r.v ->> 'barcodes') else '' end, '\s*[;؛]\s*') t(tok)
         where private.trim_ws(t.tok) ~ '^[\x21-\x7E]{1,64}$'),
      bx as (select b.n, b.tok, row_number() over (partition by b.tok order by b.n) as rn from b),
      s as (
        select r.n, regexp_replace(private.trim_ws(r.v ->> 'scale_code'), '^0+(?=[0-9])', '') as k from r
         where jsonb_typeof(r.v -> 'scale_code') in ('string', 'number') and private.trim_ws(r.v ->> 'scale_code') ~ '^[0-9]{1,12}$'
           and lower(private.trim_ws(coalesce(r.v ->> 'is_weighed', ''))) in ('true', '1', 'yes', 'y', 'نعم')),
      sx as (select s.n, s.k, row_number() over (partition by s.k order by s.n) as rn from s)
      select distinct n, o, e from (
        select c.n, 1 as o, jsonb_build_object('row', c.n, 'field', 'code', 'code', 'duplicate') as e from c
         where exists (select 1 from public.items i where i.company_id = p_company and lower(i.code) = c.k)
        union all
        select cx.n, 2, jsonb_build_object('row', cx.n, 'field', 'code', 'code', 'duplicate_row') from cx where cx.rn > 1
        union all
        select b.n, 3, jsonb_build_object('row', b.n, 'field', 'barcodes', 'code', 'duplicate') from b
         where exists (select 1 from public.item_barcodes ib where ib.company_id = p_company and ib.barcode = b.tok)
        union all
        select bx.n, 4, jsonb_build_object('row', bx.n, 'field', 'barcodes', 'code', 'duplicate_row') from bx where bx.rn > 1
        union all
        select s.n, 5, jsonb_build_object('row', s.n, 'field', 'scale_code', 'code', 'duplicate') from s
         where exists (select 1 from public.items i where i.company_id = p_company and i.scale_code = s.k)
        union all
        select sx.n, 6, jsonb_build_object('row', sx.n, 'field', 'scale_code', 'code', 'duplicate_row') from sx where sx.rn > 1
      ) u
    ) q;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors
    from unnest(v_errs || v_post) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;

  return jsonb_build_object('too_many_entries', false, 'errors', v_errors, 'truncated', v_trunc,
    'items', to_jsonb(v_items), 'units', to_jsonb(v_units), 'barcodes', to_jsonb(v_bcs), 'prices', to_jsonb(v_prices),
    'new_categories', (select coalesce(jsonb_agg(k), '[]'::jsonb) from jsonb_object_keys(v_newcat) k),
    'new_units', (select coalesce(jsonb_agg(e.value), '[]'::jsonb) from jsonb_each_text(v_newun) e));
end $mz12_import_items_rows$;

-- ================================================================ public.import_items_validate (latest earlier body: 20261218000011_inv_imports_reports.sql)
create or replace function public.import_items_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_max constant int := 2000;
  v_rows jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_res jsonb;
  v_valid boolean;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage', null, false);

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id' or p_rows ? 'file_name') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id', 'file_name') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_rows -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_rows -> 'request_id') <> 'string' then raise exception 'x'; end if;
        perform (p_rows ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(p_rows -> 'file_name'), 'null') <> 'null'
       and (jsonb_typeof(p_rows -> 'file_name') <> 'string' or char_length(p_rows ->> 'file_name') > 200) then
      v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
  end if;

  -- prices need their own permission (as item_upsert)
  if exists (select 1 from jsonb_array_elements(v_rows) r
              where jsonb_typeof(r) = 'object'
                and ((jsonb_typeof(r -> 'price_retail') in ('string', 'number', 'boolean', 'array', 'object') and private.trim_ws(r ->> 'price_retail') <> '')
                  or (jsonb_typeof(r -> 'price_wholesale') in ('string', 'number', 'boolean', 'array', 'object') and private.trim_ws(r ->> 'price_wholesale') <> '')/*T9-B>*/
                  or (jsonb_typeof(r -> 'min_sale_price') in ('string', 'number', 'boolean', 'array', 'object') and private.trim_ws(r ->> 'min_sale_price') <> '')/*<T9-B*/)) then
    perform private.authorize(p_company_id, 'inventory.prices.manage', null, false);
  end if;

  v_res := private.import_items_rows(p_company_id, v_rows);
  if (v_res ->> 'too_many_entries')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_entries', 'max', (v_res ->> 'max_entries')::int)))::text;
  end if;
  v_valid := jsonb_array_length(v_res -> 'errors') = 0;
  return jsonb_build_object('valid', v_valid, 'errors', v_res -> 'errors', 'rows', jsonb_array_length(v_rows),
    'items', case when v_valid then jsonb_array_length(v_res -> 'items') else 0 end,
    'categories', case when v_valid then jsonb_array_length(v_res -> 'new_categories') else 0 end,
    'units', case when v_valid then jsonb_array_length(v_res -> 'new_units') else 0 end,
    'barcodes', case when v_valid then jsonb_array_length(v_res -> 'barcodes') else 0 end,
    'prices', case when v_valid then jsonb_array_length(v_res -> 'prices') else 0 end,
    'truncated', (v_res ->> 'truncated')::boolean, 'warnings', '[]'::jsonb);
end $$;

-- ================================================================ public.import_items_apply (latest earlier body: 20261218000011_inv_imports_reports.sql)
create or replace function public.import_items_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_max constant int := 2000;
  v_rows jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_file text;
  v_k text;
  v_md5 text;
  v_prev public.import_jobs%rowtype;
  v_res jsonb;
  v_job uuid := gen_random_uuid();
  v_result jsonb;
  v_cname text;
  v_pgdetail text;
  v_cmap jsonb;
  v_umap jsonb;
  v_imap jsonb;
  v_iumap jsonb;
  v_n int;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id' or p_rows ? 'file_name') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id', 'file_name') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_rows -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_rows -> 'request_id') <> 'string' then raise exception 'x'; end if;
        v_req := (p_rows ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(p_rows -> 'file_name'), 'null') <> 'null' then
      if jsonb_typeof(p_rows -> 'file_name') <> 'string' or char_length(p_rows ->> 'file_name') > 200 then
        v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid');
      else
        v_file := nullif(private.trim_ws(p_rows ->> 'file_name'), '');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
  end if;
  v_md5 := md5(v_rows::text);   -- jsonb text is canonical

  -- prices need their own permission (as item_upsert); asked before the replay so a replay never shows a result the caller may not create
  if exists (select 1 from jsonb_array_elements(v_rows) r
              where jsonb_typeof(r) = 'object'
                and ((jsonb_typeof(r -> 'price_retail') in ('string', 'number', 'boolean', 'array', 'object') and private.trim_ws(r ->> 'price_retail') <> '')
                  or (jsonb_typeof(r -> 'price_wholesale') in ('string', 'number', 'boolean', 'array', 'object') and private.trim_ws(r ->> 'price_wholesale') <> '')/*T9-B>*/
                  or (jsonb_typeof(r -> 'min_sale_price') in ('string', 'number', 'boolean', 'array', 'object') and private.trim_ws(r ->> 'min_sale_price') <> '')/*<T9-B*/)) then
    perform private.authorize(p_company_id, 'inventory.prices.manage');
  end if;

  -- ---------------------------------------------------------------- the import lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('import_items:' || p_company_id::text, 0));
  if v_req is not null then
    select * into v_prev from public.import_jobs j
     where j.company_id = p_company_id and j.kind = 'items' and j.client_request_id = v_req;
    if found then
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 or v_prev.row_count <> jsonb_array_length(v_rows) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':import_items_apply', 10, 3600);

  -- ---------------------------------------------------------------- the rows
  v_res := private.import_items_rows(p_company_id, v_rows);
  if (v_res ->> 'too_many_entries')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_entries', 'max', (v_res ->> 'max_entries')::int)))::text;
  end if;
  if jsonb_array_length(v_res -> 'errors') > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_res -> 'errors', 'truncated', (v_res ->> 'truncated')::boolean)::text;
  end if;

  -- ---------------------------------------------------------------- the categories and units the file references exist: lock them FOR SHARE
  -- (R39 I-2 / m-2) A deactivation (item_category_upsert, unit_upsert) takes the row FOR UPDATE and so waits for this transaction, and then
  -- finds the new active items (IN_USE); one that committed first is seen here: this statement reads the locked rows' current version.
  -- Ordered by id so two imports cannot lock in opposite orders.
  -- (Round 2, I-A) The inactive rows are counted by an aggregate FILTER ABOVE the locked subquery. A `where not s.is_active` outside it is
  -- pushed down by the planner INTO the scan, below the lock (LockRows -> Sort -> Seq Scan Filter: NOT is_active): the active rows are then
  -- never locked, and the race with a deactivation stays open in both orders. An aggregate filter cannot be pushed down.
  select count(*) filter (where not s.is_active) into v_n from (
    select c.is_active from public.item_categories c
     where c.company_id = p_company_id
       and c.id = any (array(select (e ->> 'cat_id')::uuid from jsonb_array_elements(v_res -> 'items') e where e ->> 'cat_id' is not null))
     order by c.id for share) s;
  if v_n = 0 then
    select count(*) filter (where not s.is_active) into v_n from (
      select u.is_active from public.units u
       where u.company_id = p_company_id
         and u.id = any (array(select (e ->> 'base_unit_id')::uuid from jsonb_array_elements(v_res -> 'items') e where e ->> 'base_unit_id' is not null)
                         || array(select (e ->> 'unit_id')::uuid from jsonb_array_elements(v_res -> 'units') e where e ->> 'unit_id' is not null))
       order by u.id for share) s;
  end if;
  if v_n > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'inactive')))::text;
  end if;

  -- ---------------------------------------------------------------- write: categories, units, items, item units, barcodes (of the base unit), prices
  -- No statement joins a table written by an earlier statement of this call: the ids come back through small jsonb maps (name or code to
  -- id), so the plans do not depend on the statistics of tables that have just grown (a first import into an empty table would
  -- otherwise be planned for an empty table). Every statement is one pass over its resolved rows.
  begin
    insert into public.item_categories (company_id, parent_id, name_ar, created_by, updated_by)
    select p_company_id, null, n.name, auth.uid(), auth.uid() from jsonb_array_elements_text(v_res -> 'new_categories') n(name);
    insert into public.units (company_id, name_ar, created_by, updated_by)
    select p_company_id, n.name, auth.uid(), auth.uid() from jsonb_array_elements_text(v_res -> 'new_units') n(name);
    select coalesce(jsonb_object_agg(c.name_ar, c.id), '{}'::jsonb) into v_cmap
      from public.item_categories c
     where c.company_id = p_company_id and c.parent_id is null
       and c.name_ar = any (array(select jsonb_array_elements_text(v_res -> 'new_categories')));
    select coalesce(jsonb_object_agg(lower(private.trim_ws(u.name_ar)), u.id), '{}'::jsonb) into v_umap
      from public.units u
     where u.company_id = p_company_id
       and lower(private.trim_ws(u.name_ar)) = any (array(select lower(private.trim_ws(n)) from jsonb_array_elements_text(v_res -> 'new_units') n));

    insert into public.items (company_id, code, name_ar, category_id, kind, base_unit_id, price_currency, tax_id, track_batches,
                              is_weighed, scale_code, min_stock/*T9-B>*/, sale_unit_id, purchase_unit_id, is_sellable, is_purchasable, min_sale_price,
                              reorder_qty, preferred_supplier_id, description, brand, hs_code, weight_kg, volume_m3/*<T9-B*/, created_by, updated_by)
    select p_company_id, x.code, x.name_ar, coalesce(x.cat_id, (v_cmap ->> x.cat_name)::uuid), 'stock',
           coalesce(x.base_unit_id, (v_umap ->> x.base_unit)::uuid), x.currency, x.tax_id, x.track, x.weighed, x.scale, x.min_stock/*T9-B>*/,
           coalesce(x.sale_unit_id, (v_umap ->> x.sale_unit)::uuid), coalesce(x.purchase_unit_id, (v_umap ->> x.purchase_unit)::uuid),
           coalesce(x.is_sellable, true), coalesce(x.is_purchasable, true), x.min_sale_price, x.reorder_qty, x.preferred_supplier_id,
           x.description, x.brand, x.hs_code, x.weight_kg, x.volume_m3/*<T9-B*/,
           auth.uid(), auth.uid()
      from jsonb_to_recordset(v_res -> 'items') as x(code text, name_ar text, cat_id uuid, cat_name text, base_unit_id uuid, base_unit text,
                                                    currency text, tax_id uuid, track boolean, weighed boolean, scale text, min_stock numeric/*T9-B>*/,
                                                    sale_unit_id uuid, sale_unit text, purchase_unit_id uuid, purchase_unit text, is_sellable boolean,
                                                    is_purchasable boolean, min_sale_price numeric, reorder_qty numeric, preferred_supplier_id uuid,
                                                    description text, brand text, hs_code text, weight_kg numeric, volume_m3 numeric/*<T9-B*/);
    select coalesce(jsonb_object_agg(lower(i.code), jsonb_build_object('id', i.id, 'b', i.base_unit_id)), '{}'::jsonb) into v_imap
      from public.items i
     where i.company_id = p_company_id
       and lower(i.code) = any (array(select e ->> 'ck' from jsonb_array_elements(v_res -> 'items') e));

    with ins as (
      insert into public.item_units (company_id, item_id, unit_id, factor, created_by, updated_by)
      select p_company_id, (v_imap -> x.ck ->> 'id')::uuid, coalesce(x.unit_id, (v_umap ->> x.name)::uuid), x.factor, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_res -> 'units') as x(ck text, unit_id uuid, name text, factor numeric)
      returning id, item_id, unit_id)
    select coalesce(jsonb_object_agg(ins.item_id::text || ':' || ins.unit_id::text, ins.id), '{}'::jsonb) into v_iumap from ins;

    insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
    select p_company_id, (v_imap -> x.ck ->> 'id')::uuid, (v_iumap ->> ((v_imap -> x.ck ->> 'id') || ':' || (v_imap -> x.ck ->> 'b')))::uuid,
           x.barcode, auth.uid(), auth.uid()
      from jsonb_to_recordset(v_res -> 'barcodes') as x(ck text, barcode text);

    insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price, created_by, updated_by)
    select p_company_id, x.list_id, (v_imap -> x.ck ->> 'id')::uuid, (v_iumap ->> ((v_imap -> x.ck ->> 'id') || ':' || (v_imap -> x.ck ->> 'b')))::uuid,
           x.price, auth.uid(), auth.uid()
      from jsonb_to_recordset(v_res -> 'prices') as x(ck text, list_id uuid, price numeric);
  exception when unique_violation then
    -- somebody created one of the codes / barcodes / names between the check and the write
    get stacked diagnostics v_cname = constraint_name, v_pgdetail = pg_exception_detail;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = (jsonb_build_object('field', case v_cname
                                              when 'items_company_code_uq' then 'code'
                                              when 'items_company_scale_code_uq' then 'scale_code'
                                              when 'item_barcodes_company_id_barcode_key' then 'barcode'
                                              when 'item_categories_company_id_parent_id_name_ar_key' then 'category'
                                              when 'units_company_id_name_ar_key' then 'unit'
                                              when 'units_company_name_ci_uq' then 'unit'
                                              else 'item' end)
                || case when v_cname = 'item_barcodes_company_id_barcode_key'
                        then jsonb_build_object('barcode', substring(v_pgdetail from '^Key \(company_id, barcode\)=\([^,]+, (.*)\) already exists\.$'))
                        else '{}'::jsonb end)::text;
  end;

  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows),
    'items', jsonb_array_length(v_res -> 'items'), 'categories', jsonb_array_length(v_res -> 'new_categories'),
    'units', jsonb_array_length(v_res -> 'new_units'), 'barcodes', jsonb_array_length(v_res -> 'barcodes'),
    'prices', jsonb_array_length(v_res -> 'prices'), 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'items', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_items_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'items', jsonb_array_length(v_res -> 'items'),
                       'categories', jsonb_array_length(v_res -> 'new_categories'), 'units', jsonb_array_length(v_res -> 'new_units'),
                       'barcodes', jsonb_array_length(v_res -> 'barcodes'), 'prices', jsonb_array_length(v_res -> 'prices')));
  return v_result;
end $$;
