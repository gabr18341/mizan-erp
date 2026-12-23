-- T009 PR A, 7: what the company prints under its invoices and quotes: a footer and its bank accounts (تذييل الفاتورة وبيانات الحساب البنكي للطباعة).
-- Marks as 20270123000002: a copied body without its /*T9-A>*/ ... /*<T9-A*/ parts is its latest earlier one.
-- One mark holds the text it replaces: /*T9-A was "<old>"*/new/*<T9-A*/.
--
-- companies.settings through company_update_settings (settings.manage), one key replaced whole, json null (a blank footer, an empty list) removes it:
--   invoice_footer       a text of at most 1000 characters (was 500, printed nowhere), several lines, no other control character and no bidi override;
--   print_bank_accounts  one or two {bank_name (100), account_name (200), account_no (40), iban?}: {field:'print_bank_accounts.<n>.<key>', code:'required' |
--                        'invalid' | 'checksum' | 'unknown'}. Text for the paper alone; the books' bank accounts (cash_accounts) are not read or changed.
-- private.document_view_build prints both (20270123000008); the till's receipt keeps its own footer (settings.receipt.footer).
-- Redefined (same signature, volatility, security, settings and grants): public.company_update_settings.
set local lock_timeout = '5s';

-- ================================================================ public.company_update_settings (latest earlier body: 20270113000020_platform_company_logo.sql)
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
  v_ctl constant text := '[\x01-\x08\x0b\x0c\x0e-\x1f\x7f‪-‮⁦-⁩]';   -- control characters but tab / LF / CR, and bidi overrides / isolates
  -- T6: the logo column, apart from settings (v_logo_set = the key was sent and valid; v_logo = its value, null = remove)
  v_logo_set boolean := false;
  v_logo text;
/*T9-A>*/  v_bank jsonb;
  v_code text;
  v_text text;/*<T9-A*/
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
/*T9-A>*/    elsif v_key in ('invoice_footer', 'print_bank_accounts')
          and (jsonb_typeof(v_val) = 'null' or (v_key = 'print_bank_accounts' and v_val = '[]'::jsonb) or (v_key = 'invoice_footer' and jsonb_typeof(v_val) = 'string' and btrim(v_val #>> '{}', E' \t\r\n') = '')) then
      v_drop := v_drop || v_key;   -- nothing to print: the key is removed
    elsif v_key = 'print_bank_accounts' then
      -- [{bank_name, account_name, account_no, iban?}], one or two: a text for the invoices and quotes, no account of the books. Each value is cleaned and
      -- judged as a supplier's bank data (private.supplier_identity_value)
      v_n := jsonb_array_length(v_errors);
      v_bank := '[]'::jsonb;
      if jsonb_typeof(v_val) <> 'array' or jsonb_array_length(v_val) > 2 or exists (select 1 from jsonb_array_elements(v_val) x where jsonb_typeof(x) <> 'object') then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      else
        for v_len in 0 .. jsonb_array_length(v_val) - 1 loop
          v_obj := '{}'::jsonb;
          for v_sub in select k from jsonb_object_keys(v_val -> v_len) k where k not in ('bank_name', 'account_name', 'account_no', 'iban') order by k collate "C" loop
            v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_len || '.' || v_sub, 'code', 'unknown');
          end loop;
          foreach v_sub in array array['bank_name', 'account_name', 'account_no', 'iban'] loop
            v_sv := v_val -> v_len -> v_sub;
            v_text := null;
            v_code := case when coalesce(jsonb_typeof(v_sv), 'null') not in ('string', 'null') then 'invalid' end;
            if jsonb_typeof(v_sv) = 'string' then
              select x.o_value, x.o_code into v_text, v_code
                from private.supplier_identity_value(case v_sub when 'account_name' then 'contact_name' when 'account_no' then 'bank_account_no' else v_sub end, v_sv #>> '{}') x;
            end if;
            if v_code is null and v_text is null and v_sub <> 'iban' then v_code := 'required'; end if;
            if v_code is not null then
              v_errors := v_errors || jsonb_build_object('field', v_key || '.' || v_len || '.' || v_sub, 'code', v_code);
            elsif v_text is not null then
              v_obj := v_obj || jsonb_build_object(v_sub, v_text);
            end if;
          end loop;
          v_bank := v_bank || v_obj;
        end loop;
      end if;
      if jsonb_array_length(v_errors) = v_n then
        v_clean := v_clean || jsonb_build_object(v_key, v_bank);
      end if;/*<T9-A*/
    elsif v_key = 'invoice_footer' then
      if jsonb_typeof(v_val) = 'string' and /*T9-A was "char_length(v_val #>> '{}') <= 500"*/char_length(v_val #>> '{}') <= 1000 and (v_val #>> '{}') !~ v_ctl/*<T9-A*/ then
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
    elsif v_key in ('whatsapp_template', 'scale_barcode', 'receipt') and jsonb_typeof(v_val) = 'null' then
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
        -- the value takes 10 - item_code_length digits; the decimals (sent, else the readers' default: 3 weight, 2 price; review I-2) cannot be
        -- more than that, or every scale label would be read as an unknown barcode
        if coalesce(v_dec, case when v_val ->> 'value_kind' = 'price' then 2 else 3 end) > 10 - v_len then
          v_errors := v_errors || jsonb_build_object('field', v_key || case when v_dec is not null then '.decimals' else '.item_code_length' end, 'code', 'invalid');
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
    -- ---------------------------------------------------------------- end N5
    -- ---------------------------------------------------------------- T6: logo_path = the object the upload made, or null (no logo)
    elsif v_key = 'logo_path' then
      if jsonb_typeof(v_val) = 'null' then
        v_logo_set := true;
        v_logo := null;
      elsif jsonb_typeof(v_val) = 'string'
            and (v_val #>> '{}') ~ ('^' || p_company_id::text || '/logo/[0-9a-f-]{36}\.(png|jpg|webp)$') then
        v_logo_set := true;
        v_logo := v_val #>> '{}';
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    -- ---------------------------------------------------------------- end T6
    else
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  update public.companies c
     set settings = (c.settings - v_drop - 'logo_path') || v_clean,   -- N5: v_drop = the keys sent as json null; T6: never a logo_path in settings
         logo_path = case when v_logo_set then v_logo else c.logo_path end,   -- T6: the column only (null = removed)
         updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id
  returning c.settings into v_result;

  return jsonb_build_object('settings', v_result);
end $$;
