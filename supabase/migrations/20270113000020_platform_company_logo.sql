-- T004 follow-ups Task 6: the company logo on the POS receipt (58 / 80 mm and the POS A4), uploaded from the company settings page.
--
-- Decisions
--   * A PRIVATE storage bucket company-logos: 200 KB (204800 bytes), image/png, image/jpeg, image/webp only. No SVG: the receipt is printed in an
--     iframe that must never run a script, and an SVG can carry one.
--   * An object is named <company_id>/logo/<uuid>.(png|jpg|webp). Insert (policy company_logos_insert): settings.manage in that company. Select
--     (company_logos_select): any ACTIVE member of that company (the till of every branch prints it). A first folder that is not a uuid is denied
--     (the case keeps the cast from being evaluated for it), as in 20270113000019.
--   * Append-only: no update and no delete policy. Each upload takes a new name (the client uploads with upsert:false); a replaced logo's object
--     stays in the bucket (an orphan, Open decision 5).
--   * The public share page (/share/[token]) shows NO logo this round (Open decision 4): it has no session and, with no service role, cannot read a
--     private bucket. public_document_view is not changed.
--   * company_update_settings, key logo_path (BODY CHANGE, same arguments, grants and permission):
--       - a string matching ^<p_company_id>/logo/[0-9a-f-]{36}\.(png|jpg|webp)$ sets companies.logo_path;
--       - json null sets companies.logo_path to null (removes the logo). BEFORE: null was logo_path/invalid;
--       - anything else is VALIDATION_FAILED {field:'logo_path', code:'invalid'}. BEFORE: any '<company_id>/...' path of at most 300 characters
--         without '..' was accepted; the stricter pattern now refuses the paths no upload makes;
--       - the key is no longer copied into companies.settings (BEFORE: a stray settings.logo_path was written next to the column). The stray copies
--         already stored are removed below (update ... settings - 'logo_path'; audited by the companies row trigger).
--     "Signature unchanged" here means the arguments only: this is a body change, not a breaking change of the call.
--   * private.pos_common_json: the company object gains 'logo_path' (the till downloads the object and keeps it for offline printing). Nothing
--     else changes. pos_bootstrap and pos_delta return it through the common part (they are not redefined).
--
-- Redefines:
--   * public.company_update_settings(uuid, jsonb)          (latest earlier body: 20270113000004_platform_company_settings_keys.sql)
--   * private.pos_common_json(uuid, public.pos_terminals) (latest earlier body: 20270112000006_pos_server.sql)
-- Creates: bucket company-logos; policies company_logos_insert, company_logos_select on storage.objects. No new function.
-- Changes in the bodies are marked "T6".
set local lock_timeout = '5s';

-- ================================================================ the bucket and its policies
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('company-logos', 'company-logos', false, 204800, array['image/png', 'image/jpeg', 'image/webp'])
on conflict (id) do nothing;

drop policy if exists company_logos_insert on storage.objects;
create policy company_logos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'company-logos' and (
        case when name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/logo/[0-9a-f-]{36}\.(png|jpg|webp)$'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'settings.manage')
             else false end));

drop policy if exists company_logos_select on storage.objects;
create policy company_logos_select on storage.objects for select to authenticated
  using (bucket_id = 'company-logos' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then private.is_member(((storage.foldername(name))[1])::uuid)
             else false end));
-- no update / delete policy on purpose (append-only)

-- ================================================================ the stray settings.logo_path copies (T6)
update public.companies c set settings = c.settings - 'logo_path' where c.settings ? 'logo_path';

-- ================================================================ company_update_settings (latest earlier body: 20270113000004)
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
revoke execute on function public.company_update_settings(uuid, jsonb) from public, anon;
grant execute on function public.company_update_settings(uuid, jsonb) to authenticated;

-- ================================================================ pos_common_json (latest earlier body: 20270112000006)
-- what every bootstrap and delta carries in full (small): the settings, the rate, taxes, units, price lists, users, quick buttons, the open shift
create or replace function private.pos_common_json(p_company uuid, p_term public.pos_terminals)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    -- last_number (E2-I4): the highest numeric suffix of this terminal's invoices on the server (posted, or waiting in an open rejected issue); a device
    -- whose local counter was lost continues after it (it takes max(local, last_number)). 0 = none yet.
    'terminal', jsonb_build_object('id', p_term.id, 'code', p_term.code, 'name', p_term.name, 'branch_id', p_term.branch_id,
                  'last_number', greatest(
                    (select coalesce(max(substr(i.number, char_length(p_term.code) + 2)::bigint), 0) from public.sales_invoices i
                      where i.company_id = p_company and i.terminal_id = p_term.id and i.number is not null),
                    (select coalesce(max(substr(x.payload ->> 'number', char_length(p_term.code) + 2)::bigint), 0) from public.sync_issues x
                      where x.company_id = p_company and x.terminal_id = p_term.id and x.doc_type = 'invoice' and x.kind = 'rejected' and x.status = 'open'
                        and left(x.payload ->> 'number', char_length(p_term.code) + 1) = p_term.code || '-'
                        and substr(x.payload ->> 'number', char_length(p_term.code) + 2) ~ '^[0-9]{6,9}$'))),
    'company', (select jsonb_build_object('id', c.id, 'name', c.name, 'base_currency', c.base_currency, 'timezone', c.timezone,
                        'logo_path', c.logo_path,   -- T6: the object in company-logos the till keeps for offline printing (null = no logo)
                        'settings', (select coalesce(jsonb_object_agg(s.key, s.value), '{}'::jsonb) from jsonb_each(coalesce(c.settings, '{}'::jsonb)) s
                                      where s.key in ('allow_negative_stock', 'price_rounding_step', 'scale_barcode', 'receipt', 'whatsapp_template')))
                  from public.companies c where c.id = p_company),
    'subscription_ends_at', (select coalesce(c.subscription_ends_at, c.trial_ends_at) from public.companies c where c.id = p_company),
    'branch', (select jsonb_build_object('id', b.id, 'code', b.code, 'name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone,
                       'settings', coalesce(b.settings, '{}'::jsonb))
                 from public.branches b where b.company_id = p_company and b.id = p_term.branch_id),
    'warehouse', (select jsonb_build_object('id', w.id, 'code', w.code, 'name_ar', w.name_ar) from public.warehouses w
                   where w.company_id = p_company and w.branch_id = p_term.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active limit 1),
    'cash_account_id', private.pos_drawer_box(p_company, p_term.branch_id),
    -- the accounts a drawer movement may name as counter_account_id (E2-I3)
    'cash_counters', (select coalesce(jsonb_agg(jsonb_build_object('account_id', x.account_id, 'kind', x.kind, 'code', x.code, 'name_ar', x.name_ar, 'name_en', x.name_en)
                                                order by x.kind, x.code collate "C"), '[]'::jsonb)
                        from private.pos_counter_accounts(p_company, p_term.branch_id, private.pos_drawer_box(p_company, p_term.branch_id)) x),
    'rates', private.pos_rates(p_company),
    'taxes', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name_ar', t.name_ar, 'rate', t.rate, 'is_inclusive', t.is_inclusive, 'is_active', t.is_active)
                                        order by t.name_ar), '[]'::jsonb) from public.taxes t where t.company_id = p_company),
    -- allows_fractions (O22 / R54): the device refuses a fraction of a whole-only unit before the sale (a quantity flag, not a cost)
    'units', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'name_ar', u.name_ar, 'name_en', u.name_en, 'is_active', u.is_active,
                                                           'allows_fractions', u.allows_fractions) order by u.name_ar), '[]'::jsonb)
                from public.units u where u.company_id = p_company),
    'price_lists', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'name_ar', l.name_ar, 'name_en', l.name_en, 'is_default', l.is_default) order by l.name_ar), '[]'::jsonb)
                      from public.price_lists l where l.company_id = p_company and l.is_active),
    'users', private.pos_users_json(p_company, p_term.branch_id),
    'quick_buttons', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'item_id', q.item_id, 'item_unit_id', q.item_unit_id, 'position', q.position, 'label', q.label)
                                                order by q.position, q.id), '[]'::jsonb)
                        from public.pos_quick_buttons q where q.company_id = p_company and (q.branch_id is null or q.branch_id = p_term.branch_id)),
    'open_shift', (select jsonb_build_object('id', s.id, 'opened_at', s.opened_at, 'opening_cash', s.opening_cash, 'cashier_member_id', s.cashier_member_id)
                     from public.pos_shifts s where s.company_id = p_company and s.terminal_id = p_term.id and s.status = 'open'));
$$;
revoke execute on function private.pos_common_json(uuid, public.pos_terminals) from public, anon, authenticated;
