-- N5 item 4: the company settings the till and the pages read but nothing wrote (nav audit A-2: A10, A15) get a writer.
-- company_update_settings (latest body 20261218000004; same signature, grants, permission settings.manage = the owner, who alone holds it and for
-- whom role_override_set cannot grant it; allow_negative_stock keeps its explicit owner check) accepts four more keys. Each is validated whole and
-- REPLACES the stored value of that key (send the full object); JSON null removes the key (back to the readers' defaults). An unknown sub-key is
-- VALIDATION_FAILED {field:'<key>.<sub>', code:'unknown'}; a bad value {field:'<key>[.<sub>]', code:'invalid'}; whatsapp_template also 'placeholder'.
--  * whatsapp_template {invoice?, sales_return?, customer_receipt?, statement?, reminder?} (PRD 04 §6): each a text of 1..1000 characters after trimming
--    (stored trimmed), no control character but tab / line feed / carriage return; every {x} in it must be one of the kind's placeholders:
--    {customer_name} {number} {total} {link} (statement: {customer_name} {total} {date}). Not empty.
--  * scale_barcode {prefixes?: 1..10 distinct strings of two digits, item_code_length?: integer 1..9, value_kind?: 'weight'|'price', decimals?: integer
--    0..(10 - item_code_length, default 5)}: exactly the configurations scale_barcode_parse / parseScaleBarcode can read (TRD 04 §8). {} = defaults.
--  * receipt {width?: 58 | 80, footer?: 1..300 characters (trimmed)}: the till reads receipt.width (receipt-width.ts). Not empty.
--  * display {name_en?: <= 120, address?: <= 300, phone?: ^[+0-9][0-9 ()+-]{3,39}$, tax_number?: ^[A-Za-z0-9][A-Za-z0-9 /-]{0,39}$}: the company's data
--    for printed documents besides companies.name (each trimmed, non-empty). Not empty.
-- pos_bootstrap / pos_delta already deliver scale_barcode, receipt and whatsapp_template to the till (20270112000006 pos_common_json, unchanged).
-- The write is audited by the companies row trigger like every other setting. Changes marked "N5".
set local lock_timeout = '5s';

-- ================================================================ company_update_settings (latest earlier body: 20261218000004)
create or replace function public.company_update_settings(p_company_id uuid, p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_clean jsonb := '{}'::jsonb;
  v_key text;
  v_val jsonb;
  v_ok boolean;
  v_modules constant text[] := array['accounting', 'inventory', 'sales', 'pos', 'purchases', 'hr', 'reports'];
  v_result jsonb;
  v_member uuid;
  -- N5
  v_drop text[] := '{}';
  v_sub text;
  v_sv jsonb;
  v_obj jsonb;
  v_n int;
  v_len int;
  v_dec numeric;
  v_ctl constant text := '[\x01-\x08\x0b\x0c\x0e-\x1f\x7f]';   -- control characters other than tab, line feed and carriage return
begin
  v_member := private.authorize(p_company_id, 'settings.manage');

  if p_settings is null or jsonb_typeof(p_settings) <> 'object' or p_settings = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'settings', 'code', 'invalid')))::text;
  end if;

  -- allow_negative_stock changes what every stock document may do: the owner only (settings.manage alone is not enough)
  if p_settings ? 'allow_negative_stock'
     and not exists (select 1 from public.company_members m where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  for v_key, v_val in select e.key, e.value from jsonb_each(p_settings) e loop
    if v_key = 'hidden_modules' then
      if jsonb_typeof(v_val) = 'array'
         and not exists (select 1 from jsonb_array_elements(v_val) x
                          where jsonb_typeof(x) <> 'string' or (x #>> '{}') <> all (v_modules)) then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'price_rounding_step' then
      v_ok := case when jsonb_typeof(v_val) = 'number'
                   then (v_val #>> '{}')::numeric between 0 and 1000000 else false end;
      if v_ok then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'invoice_footer' then
      if jsonb_typeof(v_val) = 'string' and char_length(v_val #>> '{}') <= 500 then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'print_lang' then
      if jsonb_typeof(v_val) = 'string' and (v_val #>> '{}') in ('ar', 'en') then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'allow_negative_stock' then
      if jsonb_typeof(v_val) = 'boolean' then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    -- ---------------------------------------------------------------- N5: the settings the till and the pages read (audit A-2)
    elsif v_key in ('whatsapp_template', 'scale_barcode', 'receipt', 'display') and jsonb_typeof(v_val) = 'null' then
      v_drop := v_drop || v_key;   -- back to the defaults: the key is removed
    elsif v_key = 'whatsapp_template' then
      -- {invoice?, sales_return?, customer_receipt?, statement?, reminder?}: each a text of 1..1000 characters (trimmed), placeholders only from the
      -- kind's list (src/lib/whatsapp.ts renderTemplate; the statement also has {date}, src/features/sales/components/StatementSend.tsx)
      v_n := jsonb_array_length(v_errors);
      v_obj := '{}'::jsonb;
      if jsonb_typeof(v_val) <> 'object' or v_val = '{}'::jsonb then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      else
        for v_sub, v_sv in select e.key, e.value from jsonb_each(v_val) e loop
          if v_sub not in ('invoice', 'sales_return', 'customer_receipt', 'statement', 'reminder') then
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'unknown');
          elsif jsonb_typeof(v_sv) <> 'string' or btrim(v_sv #>> '{}') = '' or char_length(btrim(v_sv #>> '{}')) > 1000
                or (v_sv #>> '{}') ~ v_ctl then
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'invalid');
          elsif exists (select 1 from regexp_matches(v_sv #>> '{}', '\{([^{}]*)\}', 'g') m(p)
                         where m.p[1] <> all (case when v_sub = 'statement' then array['customer_name', 'total', 'date']
                                                   else array['customer_name', 'number', 'total', 'link'] end)) then
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'placeholder');
          else
            v_obj := v_obj || jsonb_build_object(v_sub, btrim(v_sv #>> '{}'));
          end if;
        end loop;
      end if;
      if jsonb_array_length(v_errors) = v_n then
        v_clean := v_clean || jsonb_build_object(v_key, v_obj);
      end if;
    elsif v_key = 'scale_barcode' then
      -- {prefixes?, item_code_length?, value_kind?, decimals?}: exactly what scale_barcode_parse and parseScaleBarcode accept (absent = their default)
      v_n := jsonb_array_length(v_errors);
      v_len := 5;
      v_dec := null;
      if jsonb_typeof(v_val) <> 'object' then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      else
        for v_sub, v_sv in select e.key, e.value from jsonb_each(v_val) e loop
          if v_sub = 'prefixes' then
            if jsonb_typeof(v_sv) <> 'array' or jsonb_array_length(v_sv) not between 1 and 10
               or exists (select 1 from jsonb_array_elements(v_sv) x where jsonb_typeof(x) <> 'string' or (x #>> '{}') !~ '^[0-9]{2}$')
               or (select count(distinct x) from jsonb_array_elements(v_sv) x) <> jsonb_array_length(v_sv) then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.prefixes', 'code', 'invalid');
            end if;
          elsif v_sub = 'item_code_length' then
            if jsonb_typeof(v_sv) <> 'number' or (v_sv #>> '{}')::numeric <> trunc((v_sv #>> '{}')::numeric)
               or (v_sv #>> '{}')::numeric not between 1 and 9 then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.item_code_length', 'code', 'invalid');
            else
              v_len := (v_sv #>> '{}')::numeric::int;
            end if;
          elsif v_sub = 'value_kind' then
            if jsonb_typeof(v_sv) <> 'string' or (v_sv #>> '{}') not in ('weight', 'price') then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.value_kind', 'code', 'invalid');
            end if;
          elsif v_sub = 'decimals' then
            if jsonb_typeof(v_sv) <> 'number' or (v_sv #>> '{}')::numeric <> trunc((v_sv #>> '{}')::numeric) or (v_sv #>> '{}')::numeric < 0 then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.decimals', 'code', 'invalid');
            else
              v_dec := (v_sv #>> '{}')::numeric;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'unknown');
          end if;
        end loop;
        -- the value takes 10 - item_code_length digits; the decimals cannot be more than that
        if v_dec is not null and v_dec > 10 - v_len then
          v_errors := v_errors || jsonb_build_object('field', v_key || '.decimals', 'code', 'invalid');
        end if;
      end if;
      if jsonb_array_length(v_errors) = v_n then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      end if;
    elsif v_key = 'receipt' then
      -- {width?: 58 | 80 (mm, src/features/pos/components/receipt-width.ts), footer?: text of 1..300 characters (trimmed) printed under the receipt}
      v_n := jsonb_array_length(v_errors);
      v_obj := '{}'::jsonb;
      if jsonb_typeof(v_val) <> 'object' or v_val = '{}'::jsonb then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      else
        for v_sub, v_sv in select e.key, e.value from jsonb_each(v_val) e loop
          if v_sub = 'width' then
            if jsonb_typeof(v_sv) <> 'number' or (v_sv #>> '{}')::numeric not in (58, 80) then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.width', 'code', 'invalid');
            else
              v_obj := v_obj || jsonb_build_object('width', (v_sv #>> '{}')::numeric::int);
            end if;
          elsif v_sub = 'footer' then
            if jsonb_typeof(v_sv) <> 'string' or btrim(v_sv #>> '{}') = '' or char_length(btrim(v_sv #>> '{}')) > 300 or (v_sv #>> '{}') ~ v_ctl then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.footer', 'code', 'invalid');
            else
              v_obj := v_obj || jsonb_build_object('footer', btrim(v_sv #>> '{}'));
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'unknown');
          end if;
        end loop;
      end if;
      if jsonb_array_length(v_errors) = v_n then
        v_clean := v_clean || jsonb_build_object(v_key, v_obj);
      end if;
    elsif v_key = 'display' then
      -- the company's data printed on documents besides companies.name: {name_en?, address?, phone?, tax_number?}, each a trimmed non-empty text
      v_n := jsonb_array_length(v_errors);
      v_obj := '{}'::jsonb;
      if jsonb_typeof(v_val) <> 'object' or v_val = '{}'::jsonb then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      else
        for v_sub, v_sv in select e.key, e.value from jsonb_each(v_val) e loop
          if v_sub not in ('name_en', 'address', 'phone', 'tax_number') then
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'unknown');
          elsif jsonb_typeof(v_sv) <> 'string' or btrim(v_sv #>> '{}') = '' or (v_sv #>> '{}') ~ v_ctl
                or char_length(btrim(v_sv #>> '{}')) > (case v_sub when 'name_en' then 120 when 'address' then 300 else 40 end)
                or (v_sub = 'phone' and btrim(v_sv #>> '{}') !~ '^[+0-9][0-9 ()+-]{3,39}$')
                or (v_sub = 'tax_number' and btrim(v_sv #>> '{}') !~ '^[A-Za-z0-9][A-Za-z0-9 /-]{0,39}$') then
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_sub, 'code', 'invalid');
          else
            v_obj := v_obj || jsonb_build_object(v_sub, btrim(v_sv #>> '{}'));
          end if;
        end loop;
      end if;
      if jsonb_array_length(v_errors) = v_n then
        v_clean := v_clean || jsonb_build_object(v_key, v_obj);
      end if;
    -- ---------------------------------------------------------------- end N5
    elsif v_key = 'logo_path' then
      if jsonb_typeof(v_val) = 'string'
         and left(v_val #>> '{}', char_length(p_company_id::text) + 1) = p_company_id::text || '/'
         and char_length(v_val #>> '{}') <= 300
         and position('..' in (v_val #>> '{}')) = 0 then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  update public.companies c
     set settings = (c.settings - v_drop) || v_clean,   -- N5: v_drop = the keys sent as json null
         logo_path = case when v_clean ? 'logo_path' then v_clean ->> 'logo_path' else c.logo_path end,
         updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id
  returning c.settings into v_result;

  return jsonb_build_object('settings', v_result);
end $$;
revoke execute on function public.company_update_settings(uuid, jsonb) from public, anon;
grant execute on function public.company_update_settings(uuid, jsonb) to authenticated;
