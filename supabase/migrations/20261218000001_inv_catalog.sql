-- T003 Task 1: the item catalog, units, barcodes and price lists (PRD 03 §2-4 and §6, TRD 02 §2, TRD 03 §5, database.md §3).
-- Adds item_categories, units, items, item_units, item_barcodes, price_lists, item_prices, branch_item_prices and the RPCs
-- item_upsert, price_list_upsert, branch_price_set, item_prices_bulk_update, barcode_generate and item_lookup.
-- Re-defines onboarding_create_company (same signature) so a new company gets the price lists «قطاعي» (default) and «جملة» and
-- the units حبة / كرتونة / كيلو / جرام / لتر, and BACKFILLS the same into every existing company (last block of this file,
-- idempotent; CI job db-upgrade re-runs that block and asserts the result).
-- Decisions:
--  A. Every table has company_id, unique (company_id, id) and composite foreign keys (company_id, x) so a row can never point
--     at another company's row; every foreign key has an index leading with its columns; RLS = member of the company (the catalog is
--     company-wide), except branch_item_prices = a member who can access the row's branch (can_access_branch); audit trigger; no write grants (writes only through the RPCs below).
--  B. Item codes are unique per company ignoring case (unique index on lower(code)); a barcode is unique per company and
--     case-sensitive; a scale code is unique per company. A violation => DUPLICATE {field: code | scale_code | barcode}.
--  C. item_upsert: a key present in the payload changes the field (json null clears a nullable one); an absent key keeps it
--     on update. `units` (when present) is the COMPLETE set of the item's units: the base unit with factor 1 is mandatory;
--     a unit left out is removed together with its barcodes and prices (IN_USE when a later document still references it).
--     A unit's `barcodes` (when present) is that unit's complete barcode set. `prices` (when present) is the complete set of
--     the item's list prices. Changing track_batches, base_unit_id or kind (away from 'stock') of an item that has stock moves => IN_USE
--     {field, reason:'has_moves'} (checked against public.stock_moves once Task 3 creates it); the factor of a non-base unit may
--     change (quantities are stored in base units). A scale_code is stored canonical (digits, no leading zeros): '00123' = '123'.
--     Changing price_currency of an item that has list prices needs inventory.prices.manage AND a `prices` set that replaces
--     every stored price: a (price list, unit) pair re-sent with an equal value is refused (IN_USE {field:'price_currency',
--     reason:'prices_unchanged'}), and the item must have no branch prices (reason 'has_branch_prices'); the change is also
--     recorded as an audit event 'price_currency_change'. Writing prices through item_upsert (a new item with prices, or
--     different values) and dropping a unit that has list or branch prices also need inventory.prices.manage.
--     Lock order: item_upsert, barcode_generate and branch_price_set lock the items row (for update) before touching its
--     units, barcodes or prices; price_list_upsert locks price_lists only.
--  D. USD price: round_to_step(price_usd x current_rate, companies.settings.price_rounding_step) (no step => round_money).
--     SDG price: round_money(price, 2). item_lookup computes it at one instant for the whole call.
--  E. item_lookup is a read RPC (authorize with p_write = false, membership + the caller's branch scope for p_branch_id); the
--     catalog is readable by every member through RLS, so no narrower permission applies. It never returns a cost.
--  F. item_prices_bulk_update changes the LIST prices of the scope (a category and its sub-categories, or the whole list); a
--     branch-specific price is an explicit override and is left untouched. New prices are round_money(price x (1 + pct/100), 2).
-- Permissions inventory.items.manage / inventory.prices.manage are already seeded for the owner (20261125110915).

-- ================================================================ item_categories
create table public.item_categories (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  parent_id  uuid,
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  name_en    text check (name_en is null or char_length(name_en) <= 120),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),
  unique nulls not distinct (company_id, parent_id, name_ar),
  foreign key (company_id, parent_id) references public.item_categories (company_id, id) on delete restrict
);

-- ================================================================ units
create table public.units (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 60),
  name_en    text check (name_en is null or char_length(name_en) <= 60),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),
  unique (company_id, name_ar)
);

-- ================================================================ price_lists
create table public.price_lists (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  name_en    text check (name_en is null or char_length(name_en) <= 120),
  is_default boolean not null default false,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),
  unique (company_id, name_ar),
  check (is_active or not is_default)
);
-- at most one default list per company
create unique index price_lists_one_default_idx on public.price_lists (company_id) where is_default;

-- ================================================================ items
create table public.items (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  -- final fix wave (I-4): no blank at the ends and no invisible character anywhere (the explicit list of private.trim_ws minus the space)
  code              text not null check (btrim(code) <> '' and char_length(code) <= 60 and code = btrim(code)
                                         and code !~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]'),
  name_ar           text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 200),
  name_en           text check (name_en is null or char_length(name_en) <= 200),
  category_id       uuid,
  kind              text not null default 'stock' check (kind in ('stock', 'service')),
  base_unit_id      uuid not null,
  price_currency    text not null default 'SDG' check (price_currency in ('SDG', 'USD')),
  tax_id            uuid,
  track_batches     boolean not null default false,
  is_weighed        boolean not null default false,
  scale_code        text check (scale_code is null or scale_code ~ '^(0|[1-9][0-9]{0,11})$'),   -- canonical: digits, no leading zeros
  expiry_alert_days int not null default 30 check (expiry_alert_days between 0 and 3650),
  min_stock         numeric(20, 6) check (min_stock is null or min_stock >= 0),
  is_active         boolean not null default true,
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  unique (company_id, id),
  foreign key (company_id, category_id) references public.item_categories (company_id, id) on delete restrict,
  foreign key (company_id, base_unit_id) references public.units (company_id, id) on delete restrict,
  foreign key (company_id, tax_id) references public.taxes (company_id, id) on delete restrict,
  -- a weighed item has a scale code and only a weighed item does; a service has no batches
  check (is_weighed = (scale_code is not null)),
  check (kind = 'stock' or not track_batches)
);
create unique index items_company_code_uq on public.items (company_id, lower(code));
create unique index items_company_scale_code_uq on public.items (company_id, scale_code) where scale_code is not null;
create index items_category_idx on public.items (company_id, category_id);
create index items_base_unit_idx on public.items (company_id, base_unit_id);
create index items_tax_idx on public.items (company_id, tax_id);
-- item_lookup: partial name search (name_ar % q, name_ar ilike '%q%')
create index items_name_ar_trgm_idx on public.items using gin (name_ar extensions.gin_trgm_ops);

-- ================================================================ item_units
create table public.item_units (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  item_id    uuid not null,
  unit_id    uuid not null,
  factor     numeric(20, 6) not null check (factor > 0),   -- base units in one of this unit; the base unit is 1
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),
  unique (company_id, item_id, id),
  unique (company_id, item_id, unit_id),
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, unit_id) references public.units (company_id, id) on delete restrict
);
create index item_units_unit_idx on public.item_units (company_id, unit_id);

-- ================================================================ item_barcodes
create table public.item_barcodes (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  item_id      uuid not null,
  item_unit_id uuid not null,
  barcode      text not null check (barcode ~ '^[\u0021-\u007e]{1,64}$'),   -- final fix wave (I-4): printable ASCII only, what a scanner sends
  created_at   timestamptz not null default now(),
  created_by   uuid,
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  unique (company_id, barcode),
  -- the unit must belong to the item
  foreign key (company_id, item_id, item_unit_id) references public.item_units (company_id, item_id, id) on delete restrict
);
create index item_barcodes_item_unit_idx on public.item_barcodes (company_id, item_id, item_unit_id);

-- ================================================================ item_prices
create table public.item_prices (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  price_list_id uuid not null,
  item_id       uuid not null,
  item_unit_id  uuid not null,
  price         numeric(20, 4) not null check (price >= 0),   -- in the item's price_currency
  created_at    timestamptz not null default now(),
  created_by    uuid,
  updated_at    timestamptz not null default now(),
  updated_by    uuid,
  unique (company_id, price_list_id, item_unit_id),
  foreign key (company_id, price_list_id) references public.price_lists (company_id, id) on delete restrict,
  foreign key (company_id, item_id, item_unit_id) references public.item_units (company_id, item_id, id) on delete restrict
);
create index item_prices_item_unit_idx on public.item_prices (company_id, item_id, item_unit_id);

-- ================================================================ branch_item_prices
create table public.branch_item_prices (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  branch_id     uuid not null,
  price_list_id uuid not null,
  item_unit_id  uuid not null,
  price         numeric(20, 4) not null check (price >= 0),
  created_at    timestamptz not null default now(),
  created_by    uuid,
  updated_at    timestamptz not null default now(),
  updated_by    uuid,
  unique (company_id, branch_id, price_list_id, item_unit_id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, price_list_id) references public.price_lists (company_id, id) on delete restrict,
  foreign key (company_id, item_unit_id) references public.item_units (company_id, id) on delete restrict
);
create index branch_item_prices_list_idx on public.branch_item_prices (company_id, price_list_id);
create index branch_item_prices_item_unit_idx on public.branch_item_prices (company_id, item_unit_id);

-- ================================================================ RLS, grants, audit
do $$
declare
  t text;
begin
  foreach t in array array['item_categories', 'units', 'price_lists', 'items', 'item_units', 'item_barcodes',
                           'item_prices', 'branch_item_prices'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    -- a branch price is visible only to members who can access its branch (TRD 01 §5); the rest of the catalog is company-wide
    execute format('create policy %I on public.%I for select to authenticated using (%s)', t || '_select', t,
                   case when t = 'branch_item_prices' then '(select private.can_access_branch(company_id, branch_id))'
                        else '(select private.is_member(company_id))' end);
    execute format('create trigger %I after insert or update or delete on public.%I '
                   'for each row execute function private.audit_trigger()', 'audit_' || t, t);
  end loop;
end $$;

-- the bulk price update is a heavy write: 20 calls per hour per company (TRD 07 §1.3, same style as import_*_apply)
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values
  ('rpc:item_prices_bulk_update', 'company', 20, 3600);

-- ================================================================ item_upsert
-- p_item: {id?, code, name_ar, name_en?, category_id?, kind ('stock'|'service'), base_unit_id, price_currency ('SDG'|'USD'),
--   tax_id?, track_batches, is_weighed, scale_code?, expiry_alert_days?, min_stock?, is_active?,
--   units:[{unit_id, factor, barcodes:[text]}], prices:[{price_list_id, unit_id, price}]}.
-- Create: code, name_ar, base_unit_id and units are required. Update (id): only the keys present change (see decision C).
-- Returns {id, code, created, units:[{item_unit_id, unit_id, factor, barcodes}], warnings:[]}.
-- Errors: VALIDATION_FAILED {errors:[{field, code}]} (nested fields are 'units[i].factor', 'units[i].barcodes[j]',
-- 'prices[i].price', i and j from 0), DUPLICATE {field: code | scale_code | barcode [, barcode]}, NOT_FOUND (unknown id),
-- IN_USE {field, reason}.
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.items%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_category uuid;
  v_kind text;
  v_base uuid;
  v_currency text;
  v_tax uuid;
  v_track boolean;
  v_weighed boolean;
  v_scale text;
  v_alert int;
  v_min numeric;
  v_active boolean;
  v_has_units boolean;
  v_has_prices boolean;
  v_units jsonb;
  v_prices jsonb;
  v_pu jsonb := '[]'::jsonb;        -- parsed units: [{unit_id, factor, barcodes | null}]
  v_pp jsonb := '[]'::jsonb;        -- parsed prices: [{price_list_id, unit_id, price}]
  v_unit_ids uuid[] := '{}';
  v_all_barcodes text[] := '{}';
  v_e jsonb;
  v_i int;
  v_b jsonb;
  v_j int;
  v_tmp uuid;
  v_num numeric;
  v_txt text;
  v_moves boolean := false;
  v_prices_change boolean := false;
  v_dup text;
  v_cname text;
  v_pgdetail text;
  r record;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_item is null or jsonb_typeof(p_item) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'item', 'code', 'invalid')))::text;
  end if;

  -- ---------------------------------------------------------------- identity
  if coalesce(jsonb_typeof(p_item -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_item -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_item ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.items i where i.company_id = p_company_id and i.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;

  -- start from the stored row (update) or the defaults (create); a key present then overrides
  if v_new then
    v_kind := 'stock'; v_currency := 'SDG'; v_track := false; v_weighed := false; v_alert := 30; v_active := true;
  else
    v_code := v_cur.code; v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_category := v_cur.category_id;
    v_kind := v_cur.kind; v_base := v_cur.base_unit_id; v_currency := v_cur.price_currency; v_tax := v_cur.tax_id;
    v_track := v_cur.track_batches; v_weighed := v_cur.is_weighed; v_scale := v_cur.scale_code;
    v_alert := v_cur.expiry_alert_days; v_min := v_cur.min_stock; v_active := v_cur.is_active;
  end if;

  -- ---------------------------------------------------------------- scalar fields
  if v_new or p_item ? 'code' then
    v_code := null;
    if jsonb_typeof(p_item -> 'code') = 'string' then v_code := btrim(p_item ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_item ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_item -> 'name_ar') = 'string' then v_name_ar := btrim(p_item ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_item -> 'name_en') = 'string' then
      v_name_en := nullif(btrim(p_item ->> 'name_en'), '');
      if char_length(v_name_en) > 200 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'kind' then
    if jsonb_typeof(p_item -> 'kind') = 'string' and (p_item ->> 'kind') in ('stock', 'service') then
      v_kind := p_item ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'price_currency' then
    if jsonb_typeof(p_item -> 'price_currency') = 'string' and (p_item ->> 'price_currency') in ('SDG', 'USD') then
      v_currency := p_item ->> 'price_currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'price_currency', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'track_batches' then
    if jsonb_typeof(p_item -> 'track_batches') = 'boolean' then
      v_track := (p_item ->> 'track_batches')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_weighed' then
    if jsonb_typeof(p_item -> 'is_weighed') = 'boolean' then
      v_weighed := (p_item ->> 'is_weighed')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_weighed', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_active' then
    if jsonb_typeof(p_item -> 'is_active') = 'boolean' then
      v_active := (p_item ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'scale_code' then
    v_scale := null;
    if jsonb_typeof(p_item -> 'scale_code') = 'string' then
      v_scale := btrim(p_item ->> 'scale_code');
      if v_scale !~ '^[0-9]{1,12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
        v_scale := null;
      else
        -- canonical form: '00123' and '123' are the same scale code (the scale's item-code field is compared as a number)
        v_scale := regexp_replace(v_scale, '^0+(?=[0-9])', '');
      end if;
    elsif jsonb_typeof(p_item -> 'scale_code') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'expiry_alert_days' and jsonb_typeof(p_item -> 'expiry_alert_days') <> 'null' then
    if jsonb_typeof(p_item -> 'expiry_alert_days') = 'number'
       and (p_item ->> 'expiry_alert_days')::numeric = trunc((p_item ->> 'expiry_alert_days')::numeric)
       and (p_item ->> 'expiry_alert_days')::numeric between 0 and 3650 then
      v_alert := (p_item ->> 'expiry_alert_days')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'expiry_alert_days', 'code', 'invalid');
    end if;
  elsif p_item ? 'expiry_alert_days' then
    v_alert := 30;
  end if;
  if p_item ? 'min_stock' then
    v_min := null;
    if jsonb_typeof(p_item -> 'min_stock') = 'number' then
      v_num := (p_item ->> 'min_stock')::numeric;
      if v_num < 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
        v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
      else
        v_min := v_num;
      end if;
    elsif jsonb_typeof(p_item -> 'min_stock') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
    end if;
  end if;

  -- ---------------------------------------------------------------- references: category, base unit, tax
  if p_item ? 'category_id' then
    v_category := null;
    if jsonb_typeof(p_item -> 'category_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'category_id')::uuid;
        if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp) then
          v_category := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'category_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'tax_id' then
    v_tax := null;
    if jsonb_typeof(p_item -> 'tax_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'tax_id')::uuid;
        if exists (select 1 from public.taxes t where t.company_id = p_company_id and t.id = v_tmp) then
          v_tax := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'tax_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_item ? 'base_unit_id' then
    v_base := null;
    if jsonb_typeof(p_item -> 'base_unit_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'base_unit_id')::uuid;
        if exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
          v_base := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
    end if;
  end if;

  -- cross-field rules
  if v_weighed and v_scale is null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'required');
  elsif not v_weighed and v_scale is not null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'not_allowed');
  end if;
  if v_kind = 'service' and v_track then
    v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'not_allowed');
  end if;

  -- ---------------------------------------------------------------- units
  v_has_units := p_item ? 'units';
  if v_new and not v_has_units then
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  elsif v_has_units then
    v_units := p_item -> 'units';
    if jsonb_typeof(v_units) <> 'array' or jsonb_array_length(v_units) = 0 or jsonb_array_length(v_units) > 20 then
      v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_units) with ordinality e loop
        declare
          v_uid uuid;
          v_factor numeric;
          v_bcs jsonb := null;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          -- unit
          v_uid := null;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              if not exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'not_found');
              elsif v_tmp = any (v_unit_ids) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'duplicate');
              else
                v_uid := v_tmp;
                v_unit_ids := v_unit_ids || v_tmp;
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- factor: > 0, numeric(20,6)
          if jsonb_typeof(v_e -> 'factor') = 'number' then
            v_num := (v_e ->> 'factor')::numeric;
            if v_num <= 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
            else
              v_factor := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
          end if;
          -- the base unit: factor exactly 1
          if v_uid is not null and v_uid is not distinct from v_base then
            if v_factor is not null and v_factor <> 1 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'base_factor');
            end if;
          end if;
          -- barcodes: this unit's complete set (key present), each unique in the payload
          if v_e ? 'barcodes' then
            if jsonb_typeof(v_e -> 'barcodes') <> 'array' or jsonb_array_length(v_e -> 'barcodes') > 20 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes', v_i), 'code', 'invalid');
            else
              v_bcs := '[]'::jsonb;
              for v_b, v_j in select b.value, (b.ordinality - 1)::int from jsonb_array_elements(v_e -> 'barcodes') with ordinality b loop
                v_txt := null;
                if jsonb_typeof(v_b) = 'string' then v_txt := btrim(v_b #>> '{}'); end if;
                if v_txt is null or v_txt !~ '^[^[:space:][:cntrl:]]{1,64}$' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid');
                elsif v_txt = any (v_all_barcodes) then
                  -- the same barcode twice in one payload (two units or two items' worth of data)
                  raise exception using errcode = 'P0001', message = 'DUPLICATE',
                    detail = jsonb_build_object('field', 'barcode', 'barcode', v_txt)::text;
                else
                  v_all_barcodes := v_all_barcodes || v_txt;
                  v_bcs := v_bcs || to_jsonb(v_txt);
                end if;
              end loop;
            end if;
          end if;
          if v_uid is not null and v_factor is not null then
            v_pu := v_pu || jsonb_build_object('unit_id', v_uid, 'factor', v_factor, 'barcodes', v_bcs);
          end if;
        end;
      end loop;
      -- the unit list must carry the base unit (with factor 1)
      if v_base is not null and not (v_base = any (v_unit_ids)) then
        v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'base_unit_required');
      end if;
    end if;
  elsif p_item ? 'base_unit_id' and v_base is distinct from v_cur.base_unit_id then
    -- a new base unit needs the unit list that carries its factor 1
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  end if;

  -- ---------------------------------------------------------------- prices
  v_has_prices := p_item ? 'prices';
  if v_has_prices then
    v_prices := p_item -> 'prices';
    if jsonb_typeof(v_prices) <> 'array' or jsonb_array_length(v_prices) > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'prices', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_prices) with ordinality e loop
        declare
          v_pl uuid;
          v_unit_ref uuid;
          v_price numeric;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          if jsonb_typeof(v_e -> 'price_list_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'price_list_id')::uuid;
              if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_tmp) then
                v_pl := v_tmp;
              else
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'not_found');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
          end if;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              -- the price is of one of the item's units: the payload's unit list, else the stored one
              if v_has_units then
                if v_tmp = any (v_unit_ids) then v_unit_ref := v_tmp; end if;
              elsif not v_new and exists (select 1 from public.item_units iu
                                           where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                v_unit_ref := v_tmp;
              end if;
              if v_unit_ref is null then
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'not_in_item');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- numeric(20,4), not negative
          if jsonb_typeof(v_e -> 'price') = 'number' then
            v_num := (v_e ->> 'price')::numeric;
            if v_num < 0 or v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
            else
              v_price := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
          end if;
          if v_pl is not null and v_unit_ref is not null and v_price is not null then
            if exists (select 1 from jsonb_array_elements(v_pp) x
                        where (x ->> 'price_list_id')::uuid = v_pl and (x ->> 'unit_id')::uuid = v_unit_ref) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'duplicate');
            else
              v_pp := v_pp || jsonb_build_object('price_list_id', v_pl, 'unit_id', v_unit_ref, 'price', v_price);
            end if;
          end if;
        end;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- uniqueness with a clear message
  if exists (select 1 from public.items i where i.company_id = p_company_id and lower(i.code) = lower(v_code)
                and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;
  if v_scale is not null and exists (select 1 from public.items i where i.company_id = p_company_id
                                       and i.scale_code = v_scale and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'scale_code')::text;
  end if;
  if cardinality(v_all_barcodes) > 0 then
    select b.barcode into v_dup
      from public.item_barcodes b
     where b.company_id = p_company_id and b.barcode = any (v_all_barcodes) and b.item_id is distinct from v_id
     limit 1;
    if v_dup is not null then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'barcode', 'barcode', v_dup)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- prices through item_upsert need inventory.prices.manage
  if v_has_prices then
    if v_new then
      v_prices_change := jsonb_array_length(v_pp) > 0;
    else
      v_prices_change :=
        exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                 where not exists (select 1 from public.item_prices ip
                                     join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                                    where ip.company_id = p_company_id and ip.item_id = v_id
                                      and ip.price_list_id = x.price_list_id and iu.unit_id = x.unit_id and ip.price = x.price))
        or exists (select 1 from public.item_prices ip
                    join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                   where ip.company_id = p_company_id and ip.item_id = v_id
                     and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                                      where x.price_list_id = ip.price_list_id and x.unit_id = iu.unit_id));
    end if;
    if v_prices_change then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
    end if;
  end if;

  -- ---------------------------------------------------------------- dropping a unit that has prices needs inventory.prices.manage
  if not v_new and v_has_units then
    if exists (select 1 from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                  and (exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_unit_id = iu.id)
                       or exists (select 1 from public.branch_item_prices b where b.company_id = p_company_id and b.item_unit_id = iu.id))) then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      -- branch prices of the dropped units: every branch they sit in must be in the caller's scope (BRANCH_OUT_OF_SCOPE)
      for r in select distinct b.branch_id
                 from public.branch_item_prices b
                 join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by b.branch_id loop
        perform private.authorize(p_company_id, 'inventory.prices.manage', r.branch_id);
      end loop;
    end if;
  end if;

  -- ---------------------------------------------------------------- a currency change must not reinterpret stored prices
  if not v_new and v_currency is distinct from v_cur.price_currency then
    if exists (select 1 from public.branch_item_prices b join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_branch_prices')::text;
    end if;
    if exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_id = v_id) then
      -- the stored prices are in the old currency: only a holder of prices.manage may replace them, and every one must change
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      if not v_has_prices then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_prices')::text;
      end if;
      if exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                  join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                  join public.item_prices ip on ip.company_id = p_company_id and ip.item_unit_id = iu.id
                                            and ip.price_list_id = x.price_list_id
                 where ip.price = x.price and ip.price <> 0) then   -- 0 means the same in both currencies
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'prices_unchanged')::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- items with stock moves keep their stock identity
  if not v_new then
    -- quantities are stored in base units, so the factor of a non-base unit may change; track_batches and the base unit may not
    -- (T003 Task 3 review I3: the kind may not leave 'stock' either, it would strand the item's stock and its ledger value)
    if v_track is distinct from v_cur.track_batches or v_base is distinct from v_cur.base_unit_id
       or (v_cur.kind = 'stock' and v_kind <> 'stock') then
      -- public.stock_moves comes with Task 3; until then no item has moves
      if to_regclass('public.stock_moves') is not null then
        execute 'select exists (select 1 from public.stock_moves m where m.company_id = $1 and m.item_id = $2)'
          into v_moves using p_company_id, v_id;
      end if;
      if v_moves then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field',
            case when v_track is distinct from v_cur.track_batches then 'track_batches'
                 when v_base is distinct from v_cur.base_unit_id then 'base_unit_id' else 'kind' end,
            'reason', 'has_moves')::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- write
  begin
    if v_new then
      insert into public.items (company_id, code, name_ar, name_en, category_id, kind, base_unit_id, price_currency, tax_id,
                                track_batches, is_weighed, scale_code, expiry_alert_days, min_stock, is_active,
                                created_by, updated_by)
      values (p_company_id, v_code, v_name_ar, v_name_en, v_category, v_kind, v_base, v_currency, v_tax,
              v_track, v_weighed, v_scale, v_alert, v_min, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.items i
         set code = v_code, name_ar = v_name_ar, name_en = v_name_en, category_id = v_category, kind = v_kind,
             base_unit_id = v_base, price_currency = v_currency, tax_id = v_tax, track_batches = v_track,
             is_weighed = v_weighed, scale_code = v_scale, expiry_alert_days = v_alert, min_stock = v_min,
             is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where i.company_id = p_company_id and i.id = v_id;
      if v_currency is distinct from v_cur.price_currency then
        perform private.audit_event(p_company_id, 'price_currency_change', 'items', v_id, v_code,
          jsonb_build_object('from', v_cur.price_currency, 'to', v_currency));
      end if;
    end if;

    if v_has_units then
      -- units that are no longer listed go, with their barcodes and prices; a unit a document still uses => IN_USE
      for r in select iu.id from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by iu.id loop
        begin
          delete from public.item_barcodes where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.branch_item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_units where company_id = p_company_id and id = r.id;
        exception when foreign_key_violation then
          raise exception using errcode = 'P0001', message = 'IN_USE',
            detail = jsonb_build_object('field', 'units', 'reason', 'referenced')::text;
        end;
      end loop;

      insert into public.item_units (company_id, item_id, unit_id, factor, created_by, updated_by)
      select p_company_id, v_id, x.unit_id, x.factor, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric)
      on conflict (company_id, item_id, unit_id) do update
        set factor = excluded.factor, updated_at = now(), updated_by = auth.uid()
        where public.item_units.factor is distinct from excluded.factor;

      -- barcodes of the units that carry the key: drop what is no longer listed, add what is new
      delete from public.item_barcodes b
       using jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb),
             public.item_units iu
       where x.barcodes is not null and jsonb_typeof(x.barcodes) = 'array'
         and iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
         and b.company_id = p_company_id and b.item_unit_id = iu.id
         and not (b.barcode in (select jsonb_array_elements_text(x.barcodes)));
      insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
      select p_company_id, v_id, iu.id, bc.barcode, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
        cross join lateral jsonb_array_elements_text(case when jsonb_typeof(x.barcodes) = 'array' then x.barcodes else '[]'::jsonb end) as bc(barcode)
       where not exists (select 1 from public.item_barcodes b
                          where b.company_id = p_company_id and b.item_unit_id = iu.id and b.barcode = bc.barcode);
    end if;

    if v_has_prices then
      delete from public.item_prices ip
       where ip.company_id = p_company_id and ip.item_id = v_id
         and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                           join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                          where x.price_list_id = ip.price_list_id and iu.id = ip.item_unit_id);
      insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price, created_by, updated_by)
      select p_company_id, x.price_list_id, v_id, iu.id, x.price, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
      on conflict (company_id, price_list_id, item_unit_id) do update
        set price = excluded.price, updated_at = now(), updated_by = auth.uid()
        where public.item_prices.price is distinct from excluded.price;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name, v_pgdetail = pg_exception_detail;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = (jsonb_build_object('field', case v_cname
                                              when 'items_company_code_uq' then 'code'
                                              when 'items_company_scale_code_uq' then 'scale_code'
                                              when 'item_barcodes_company_id_barcode_key' then 'barcode'
                                              else 'item' end)
                || case when v_cname = 'item_barcodes_company_id_barcode_key'
                        then jsonb_build_object('barcode', substring(v_pgdetail from '^Key \(company_id, barcode\)=\([^,]+, (.*)\) already exists\.$'))
                        else '{}'::jsonb end)::text;
  end;

  select jsonb_build_object(
           'id', v_id, 'code', v_code, 'created', v_new,
           'units', coalesce((select jsonb_agg(jsonb_build_object(
                        'item_unit_id', iu.id, 'unit_id', iu.unit_id, 'factor', iu.factor,
                        'barcodes', coalesce((select jsonb_agg(b.barcode order by b.barcode) from public.item_barcodes b
                                               where b.company_id = p_company_id and b.item_unit_id = iu.id), '[]'::jsonb))
                        order by iu.factor, iu.id)
                       from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id), '[]'::jsonb),
           'warnings', '[]'::jsonb)
    into v_result;
  return v_result;
end $$;

-- ================================================================ price_list_upsert
-- p_price_list: {id?, name_ar, name_en?, is_default?, is_active?}. Create: name_ar required. Update: only the keys present change.
-- Making a list the default un-defaults the previous one; the default list cannot be un-defaulted directly (name another list
-- the default instead: is_default/last_default) nor deactivated (is_active/default_list). Returns {id, name_ar, is_default, is_active}.
create or replace function public.price_list_upsert(p_company_id uuid, p_price_list jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.price_lists%rowtype;
  v_name_ar text;
  v_name_en text;
  v_default boolean;
  v_active boolean;
begin
  perform private.authorize(p_company_id, 'inventory.prices.manage');

  if p_price_list is null or jsonb_typeof(p_price_list) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'price_list', 'code', 'invalid')))::text;
  end if;

  -- the company's lists are locked in one order so two calls that move the default cannot deadlock or both win
  perform 1 from public.price_lists l where l.company_id = p_company_id order by l.id for update;

  if coalesce(jsonb_typeof(p_price_list -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_price_list -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_price_list ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.price_lists l where l.company_id = p_company_id and l.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_default := v_cur.is_default; v_active := v_cur.is_active;
  else
    v_default := false; v_active := true;
  end if;

  if v_id is null or p_price_list ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_price_list -> 'name_ar') = 'string' then v_name_ar := btrim(p_price_list ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_price_list ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_price_list -> 'name_en') = 'string' then
      v_name_en := nullif(btrim(p_price_list ->> 'name_en'), '');
      if char_length(v_name_en) > 120 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_price_list -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_price_list ? 'is_default' then
    if jsonb_typeof(p_price_list -> 'is_default') = 'boolean' then
      v_default := (p_price_list ->> 'is_default')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default', 'code', 'invalid');
    end if;
  end if;
  if p_price_list ? 'is_active' then
    if jsonb_typeof(p_price_list -> 'is_active') = 'boolean' then
      v_active := (p_price_list ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if v_id is not null and v_cur.is_default and not v_default then
    v_errors := v_errors || jsonb_build_object('field', 'is_default', 'code', 'last_default');
  end if;
  if v_default and not v_active then
    v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'default_list');
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.name_ar = v_name_ar
               and l.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;

  if v_default then
    update public.price_lists l set is_default = false, updated_at = now(), updated_by = auth.uid()
     where l.company_id = p_company_id and l.is_default and l.id is distinct from v_id;
  end if;

  if v_id is null then
    insert into public.price_lists (company_id, name_ar, name_en, is_default, is_active, created_by, updated_by)
    values (p_company_id, v_name_ar, v_name_en, v_default, v_active, auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.price_lists l
       set name_ar = v_name_ar, name_en = v_name_en, is_default = v_default, is_active = v_active,
           updated_at = now(), updated_by = auth.uid()
     where l.company_id = p_company_id and l.id = v_id;
  end if;

  return jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'is_default', v_default, 'is_active', v_active);
end $$;

-- ================================================================ branch_price_set
-- A price of one unit in one list for one branch; it wins over the list price in item_lookup. p_price null deletes the
-- branch price. The caller needs inventory.prices.manage and the branch in his scope. Returns
-- {branch_id, price_list_id, item_unit_id, price, deleted}.
create or replace function public.branch_price_set(p_company_id uuid, p_branch_id uuid, p_price_list_id uuid,
                                                   p_item_unit_id uuid, p_price numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_deleted boolean := false;
begin
  if p_branch_id is null then
    -- authorize first for the permission, then report the missing branch
    perform private.authorize(p_company_id, 'inventory.prices.manage');
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch_id', 'code', 'invalid')))::text;
  end if;
  perform private.authorize(p_company_id, 'inventory.prices.manage', p_branch_id);

  if p_price_list_id is null
     or not exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = p_price_list_id) then
    v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', case when p_price_list_id is null then 'invalid' else 'not_found' end);
  end if;
  if p_item_unit_id is null
     or not exists (select 1 from public.item_units u where u.company_id = p_company_id and u.id = p_item_unit_id) then
    v_errors := v_errors || jsonb_build_object('field', 'item_unit_id', 'code', case when p_item_unit_id is null then 'invalid' else 'not_found' end);
  end if;
  if p_price is not null and (p_price < 0 or p_price >= 10000000000000000 or p_price <> round(p_price, 4)) then
    v_errors := v_errors || jsonb_build_object('field', 'price', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- lock the item (as item_upsert does) so a branch price cannot slip in after its currency guard has passed
  perform 1 from public.items i
    join public.item_units u on u.company_id = i.company_id and u.item_id = i.id
   where u.company_id = p_company_id and u.id = p_item_unit_id for update of i;
  -- the unit may have been dropped while we waited for the lock
  if not exists (select 1 from public.item_units u where u.company_id = p_company_id and u.id = p_item_unit_id) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if p_price is null then
    delete from public.branch_item_prices b
     where b.company_id = p_company_id and b.branch_id = p_branch_id and b.price_list_id = p_price_list_id
       and b.item_unit_id = p_item_unit_id;
    v_deleted := found;
  else
    insert into public.branch_item_prices (company_id, branch_id, price_list_id, item_unit_id, price, created_by, updated_by)
    values (p_company_id, p_branch_id, p_price_list_id, p_item_unit_id, p_price, auth.uid(), auth.uid())
    on conflict (company_id, branch_id, price_list_id, item_unit_id) do update
      set price = excluded.price, updated_at = now(), updated_by = auth.uid();
  end if;

  return jsonb_build_object('branch_id', p_branch_id, 'price_list_id', p_price_list_id, 'item_unit_id', p_item_unit_id,
                            'price', p_price, 'deleted', v_deleted);
end $$;

-- ================================================================ item_prices_bulk_update
-- p_scope: {price_list_id (required), category_id?}; p_percent: -90 .. 500 (at most 4 decimals). Every list price of the scope
-- (the category and its sub-categories, or the whole list) becomes round_money(price x (1 + percent/100), 2). Branch prices are
-- not touched (decision F). Returns {updated, price_list_id, category_id, percent}. Rate limit 20/hour per company.
-- Final fix wave (DB I-5 / R40): p_request_id (optional) makes a retry after a lost answer safe. The same caller with the same id and the
-- same scope and percent gets the first result again (+ replayed: true) and nothing is applied twice; the same id with another scope or
-- percent => VALIDATION_FAILED {field:'request_id', code:'conflict'}; another user's id => DUPLICATE {field:'request_id'}. The id and the
-- result are kept as an import_jobs row (kind 'price_bulk', rows_hash = md5 of the canonical scope and percent, row_count = prices changed),
-- as the item import keeps its own, under an advisory lock per (company, id); like them they are kept, never cleaned up. A null id is the
-- previous behaviour (no row kept). The rate limit counts calls that pass the checks and are not replays.
create or replace function public.item_prices_bulk_update(p_company_id uuid, p_scope jsonb, p_percent numeric, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_list uuid;
  v_cat uuid;
  v_key text;
  v_n int;
  v_md5 text;                                  -- I-5
  v_prev record;                               -- I-5 (an import_jobs row: migration 20261218000011; resolved when the function runs)
  v_result jsonb;                              -- I-5
begin
  perform private.authorize(p_company_id, 'inventory.prices.manage');

  if p_scope is null or jsonb_typeof(p_scope) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'scope', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(p_scope) k loop
    if v_key not in ('price_list_id', 'category_id') then
      v_errors := v_errors || jsonb_build_object('field', 'scope.' || v_key, 'code', 'unknown');
    end if;
  end loop;

  if jsonb_typeof(p_scope -> 'price_list_id') = 'string' then
    begin
      v_list := (p_scope ->> 'price_list_id')::uuid;
      if not exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_list) then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
      end if;
    exception when invalid_text_representation then
      v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
    end;
  else
    v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_scope -> 'category_id'), 'null') <> 'null' then
    if jsonb_typeof(p_scope -> 'category_id') = 'string' then
      begin
        v_cat := (p_scope ->> 'category_id')::uuid;
        if not exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_cat) then
          v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  if p_percent is null or p_percent < -90 or p_percent > 500 or p_percent <> round(p_percent, 4) then
    v_errors := v_errors || jsonb_build_object('field', 'percent', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- I-5: the replay, under a lock per (company, request id)
  if p_request_id is not null then
    v_md5 := md5(jsonb_build_object('price_list_id', v_list, 'category_id', v_cat, 'percent', trim_scale(p_percent))::text);
    perform pg_advisory_xact_lock(hashtextextended('item_prices_bulk_update:' || p_company_id::text || ':' || p_request_id::text, 0));
    select j.created_by, j.rows_hash, j.result into v_prev from public.import_jobs j
     where j.company_id = p_company_id and j.kind = 'price_bulk' and j.client_request_id = p_request_id;
    if found then
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':item_prices_bulk_update', 20, 3600);

  begin
  with recursive cat as (
    select c.id from public.item_categories c where c.company_id = p_company_id and c.id = v_cat
    union
    select c.id from public.item_categories c join cat on c.parent_id = cat.id where c.company_id = p_company_id)
  update public.item_prices ip
     set price = private.round_money(ip.price * (1 + p_percent / 100), 2), updated_at = now(), updated_by = auth.uid()
    from public.items i
   where ip.company_id = p_company_id and ip.price_list_id = v_list
     and i.company_id = p_company_id and i.id = ip.item_id
     and (v_cat is null or i.category_id in (select cat.id from cat));
  get diagnostics v_n = row_count;
  exception when numeric_value_out_of_range then
    -- a price that would not fit numeric(20,4): nothing was changed
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'percent', 'code', 'overflow')))::text;
  end;

  perform private.audit_event(p_company_id, 'bulk_price_update', 'price_lists', v_list, null,
    jsonb_build_object('price_list_id', v_list, 'category_id', v_cat, 'percent', p_percent, 'updated', v_n));

  v_result := jsonb_build_object('updated', v_n, 'price_list_id', v_list, 'category_id', v_cat, 'percent', p_percent);
  if p_request_id is not null then   -- I-5
    insert into public.import_jobs (company_id, kind, status, row_count, rows_hash, client_request_id, result, created_by)
    values (p_company_id, 'price_bulk', 'applied', v_n, v_md5, p_request_id, v_result, auth.uid());
  end if;
  return v_result;
end $$;

-- ================================================================ barcode_generate
-- An internal EAN-13 for one item unit: prefix 04 (GS1 internal range, so it never clashes with the scale prefixes 20-29),
-- ten digits, then the check digit; unique in the company. The barcode is stored on the item unit and returned as text.
create or replace function public.barcode_generate(p_company_id uuid, p_item_unit_id uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_iu public.item_units%rowtype;
  v_body text;
  v_sum int;
  v_k int;
  v_code text;
  v_try int := 0;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  select * into v_iu from public.item_units u where u.company_id = p_company_id and u.id = p_item_unit_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- serialise with item_upsert and other generators of the same item, then count under the lock
  perform 1 from public.items i where i.company_id = p_company_id and i.id = v_iu.item_id for update;
  -- the unit may have been dropped while we waited for the lock
  if not exists (select 1 from public.item_units u where u.company_id = p_company_id and u.id = p_item_unit_id) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  -- the same per-unit limit as item_upsert (20 barcodes)
  if (select count(*) from public.item_barcodes b where b.company_id = p_company_id and b.item_unit_id = v_iu.id) >= 20 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'item_unit_id', 'code', 'too_many_barcodes')))::text;
  end if;

  loop
    v_try := v_try + 1;
    v_body := '04' || lpad(floor(random() * 10000000000)::bigint::text, 10, '0');
    -- EAN-13 check digit: odd positions x1, even positions x3, from the left over the 12 data digits
    v_sum := 0;
    for v_k in 1..12 loop
      v_sum := v_sum + substr(v_body, v_k, 1)::int * case when v_k % 2 = 1 then 1 else 3 end;
    end loop;
    v_code := v_body || ((10 - v_sum % 10) % 10)::text;
    begin
      insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
      values (p_company_id, v_iu.item_id, v_iu.id, v_code, auth.uid(), auth.uid());
      return v_code;
    exception when unique_violation then
      if v_try >= 20 then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'barcode')::text;
      end if;
    end;
  end loop;
end $$;

-- ================================================================ item_lookup
-- Finds items by exact barcode, exact code (case-insensitive) or name (name_ar % q, or q inside the name); active items only,
-- best match first (barcode, code, name by similarity), at most 20. p_branch_id (nullable) must be in the caller's scope and
-- selects the branch's own prices; p_price_list_id defaults to the company's default list. Each unit carries its price in
-- pounds: the branch price if there is one, else the list price; a USD item becomes
-- round_to_step(price_usd x current_rate, settings.price_rounding_step), an SDG item round_money(price, 2); a unit with no price
-- has price null. Never returns a cost. warnings: RATE_MISSING (a USD item and no rate: its amounts are null) and RATE_STALE
-- (the rate is older than 24 hours). Returns {price_list_id, items:[{id, code, name_ar, name_en, kind, base_unit_id,
-- price_currency, tax_id, track_batches, is_weighed, scale_code, expiry_alert_days, match, matched_item_unit_id,
-- units:[{item_unit_id, unit_id, name_ar, factor, barcodes, price:{amount, native, currency, source}|null}]}], warnings}.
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
    select i.*, best.rnk, best.sim, best.matched as matched_unit
      from best join public.items i on i.company_id = p_company_id and i.id = best.item_id
     where i.is_active
     order by best.rnk, best.sim desc, i.name_ar, i.id
     limit 20
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', t.id, 'code', t.code, 'name_ar', t.name_ar, 'name_en', t.name_en, 'kind', t.kind,
           'base_unit_id', t.base_unit_id, 'price_currency', t.price_currency, 'tax_id', t.tax_id,
           'track_batches', t.track_batches, 'is_weighed', t.is_weighed, 'scale_code', t.scale_code,
           'expiry_alert_days', t.expiry_alert_days,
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
                                                  else private.round_money(p.native, 2) end) end)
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

revoke execute on function public.item_upsert(uuid, jsonb), public.price_list_upsert(uuid, jsonb),
  public.branch_price_set(uuid, uuid, uuid, uuid, numeric), public.item_prices_bulk_update(uuid, jsonb, numeric, uuid),
  public.barcode_generate(uuid, uuid), public.item_lookup(uuid, text, uuid, uuid) from public, anon;
grant execute on function public.item_upsert(uuid, jsonb), public.price_list_upsert(uuid, jsonb),
  public.branch_price_set(uuid, uuid, uuid, uuid, numeric), public.item_prices_bulk_update(uuid, jsonb, numeric, uuid),
  public.barcode_generate(uuid, uuid), public.item_lookup(uuid, text, uuid, uuid) to authenticated;

-- ================================================================ role_override_set (R8, same signature)
-- Exact copy of its latest definition (20261126100921_platform_rpc_members_branches.sql) with the whitelist extended by
-- inventory.items.manage and inventory.prices.manage, which can be granted to the role branch_manager only (the owner's
-- decision): any other role => VALIDATION_FAILED {field: role, code: invalid}. Default stays not granted (seed: owner only);
-- private.role_grants lets the override win, so private.authorize honours it. The write is audited by the table's trigger.
create or replace function public.role_override_set(
  p_company_id uuid, p_role text, p_permission text, p_granted boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_errors jsonb := '[]'::jsonb;
begin
  v_caller := private.authorize(p_company_id, 'settings.manage');
  if not exists (select 1 from public.company_members m
                  where m.id = v_caller and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  if p_permission is null
     or p_permission not in ('pos.price.override', 'sales.discount.approve', 'inventory.cost.view',
                             'inventory.items.manage', 'inventory.prices.manage') then
    v_errors := v_errors || jsonb_build_object('field', 'permission', 'code', 'invalid');
  end if;
  if p_role is null or p_role = 'owner' or not exists (select 1 from public.roles r where r.code = p_role) then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  elsif p_permission in ('inventory.items.manage', 'inventory.prices.manage') and p_role <> 'branch_manager' then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  end if;
  if p_granted is null then
    v_errors := v_errors || jsonb_build_object('field', 'granted', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.company_role_overrides (company_id, role_code, permission, granted, updated_by)
  values (p_company_id, p_role, p_permission, p_granted, auth.uid())
  on conflict (company_id, role_code, permission)
  do update set granted = excluded.granted, updated_at = now(), updated_by = auth.uid();

  return jsonb_build_object('role', p_role, 'permission', p_permission, 'granted', p_granted);
end $$;

-- ================================================================ onboarding_create_company (same signature)
-- Exact copy of its latest definition (20261215000005_acc_cash_vouchers.sql) plus the block marked "T003 Task 1".
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  -- ---------------------------------------------------------------- T002 Task 1: chart of accounts
  -- Template by activity ('other' uses the supermarket one), then one company-level mapping per system key.
  -- Later T002 tasks append their onboarding steps below this block (fiscal year, cash box, ...).
  with t as (
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  -- ---------------------------------------------------------------- T002 Task 2: fiscal year
  -- The current calendar year in the company's timezone (default Africa/Khartoum), January-December,
  -- with twelve open monthly periods.
  with c as (
    select extract(year from (now() at time zone co.timezone))::int as yr
      from public.companies co where co.id = v_company),
  y as (
    insert into public.fiscal_years (company_id, start_date, end_date, created_by)
    select v_company, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31), v_uid from c
    returning id, start_date)
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select v_company, y.id,
         (y.start_date + make_interval(months => m.n))::date,
         ((y.start_date + make_interval(months => m.n + 1))::date - 1),
         v_uid
    from y cross join generate_series(0, 11) as m(n);
  -- ---------------------------------------------------------------- end T002 Task 2

  -- ---------------------------------------------------------------- T002 Task 5: main cash box and USD rate
  -- The main branch's SDG box is account 1111 (cash key); a usd_rate in the payload becomes the first exchange rate.
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency, created_by)
  select v_company, v_branch, a.id, 'cash', a.name_ar, 'SDG', v_uid
    from public.accounts a where a.company_id = v_company and a.system_key = 'cash';
  if v_usd is not null then
    insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
    values (v_company, 'USD', v_usd, clock_timestamp(), v_uid);
  end if;
  -- ---------------------------------------------------------------- end T002 Task 5

  -- ---------------------------------------------------------------- T003 Task 1: price lists and units
  -- «قطاعي» (the default list) and «جملة»; the units a Sudanese shop starts with.
  insert into public.price_lists (company_id, name_ar, name_en, is_default, created_by)
  values (v_company, 'قطاعي', 'Retail', true, v_uid),
         (v_company, 'جملة', 'Wholesale', false, v_uid);
  insert into public.units (company_id, name_ar, name_en, created_by)
  values (v_company, 'حبة', 'Piece', v_uid),
         (v_company, 'كرتونة', 'Carton', v_uid),
         (v_company, 'كيلو', 'Kilogram', v_uid),
         (v_company, 'جرام', 'Gram', v_uid),
         (v_company, 'لتر', 'Liter', v_uid);
  -- ---------------------------------------------------------------- end T003 Task 1

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;

-- ================================================================ backfill of existing companies
-- Every company that has no price list gets what onboarding now gives a new one: «قطاعي» (default) and «جملة»; every company that
-- has no unit gets the five starting units. Idempotent: a company that already has a list (or a unit) is skipped for that part, so a
-- second run changes nothing (CI job db-upgrade runs exactly this block again between the BEGIN / END markers). Runs without a
-- request: auth.uid() is null here, which private.audit_trigger records as null.
-- ==== BEGIN BACKFILL T003-1 ====
do $$
declare
  r record;
begin
  for r in select c.id from public.companies c order by c.created_at, c.id loop
    if not exists (select 1 from public.price_lists l where l.company_id = r.id) then
      insert into public.price_lists (company_id, name_ar, name_en, is_default)
      values (r.id, 'قطاعي', 'Retail', true), (r.id, 'جملة', 'Wholesale', false);
    end if;
    if not exists (select 1 from public.units u where u.company_id = r.id) then
      insert into public.units (company_id, name_ar, name_en)
      values (r.id, 'حبة', 'Piece'), (r.id, 'كرتونة', 'Carton'), (r.id, 'كيلو', 'Kilogram'),
             (r.id, 'جرام', 'Gram'), (r.id, 'لتر', 'Liter');
    end if;
  end loop;
end $$;
-- ==== END BACKFILL T003-1 ====
