-- T003 Task 8: item import, category and unit management, and the inventory reports (PRD 03 §13, PRD 07 §6, TRD 03 §5 and §10).
-- New: table import_jobs; private.import_items_rows (the row checks both import RPCs share) and private.inv_report_args (the filters
-- of the reports); RPCs import_items_validate, import_items_apply, item_category_upsert, unit_upsert, report_stock_balances,
-- report_stock_valuation, report_item_card, report_low_stock, report_expiry, report_negative_stock, report_goods_in_transit; the partial
-- indexes stock_transfers_sent_idx, batches_company_expiry_idx and stock_balances_negative_idx (the exception reports read by status,
-- expiry and sign, however much stock there is). No earlier function is redefined. Nothing is created for existing companies and onboarding does not
-- change: there is no BACKFILL block. Not built: report_slow_moving (PRD 07 §6 "no sale for N days") needs sales (T004), and the
-- purchase and sales reports belong to T004/T005; nothing here is a stub of them.
-- Decisions:
--  A. IMPORT creates catalog data only (items, units, barcodes, prices, and the categories and units a file names that do not exist
--     yet): never stock, never a cost, never an entry. Opening quantities go through opening_stock_apply. A row CREATES an item; a code
--     that exists (any case) is a row error {field:'code', code:'duplicate'}: changing items in bulk is not an import (item_upsert and
--     item_prices_bulk_update do that). Row {code, name_ar, category, base_unit, units, barcodes, price_currency, price_retail,
--     price_wholesale, tax, min_stock, track_batches, is_weighed, scale_code}: code, name_ar and base_unit are required; every other key
--     is optional (null or blank = absent); any other key => {field:<key>, code:'unknown'}. Numbers and booleans may come as JSON values
--     or as plain strings ("3.25", "true", "1", "نعم"). category = the name_ar of a category (found anywhere in the tree when exactly one
--     has that name: two => 'ambiguous', an inactive one => 'inactive'; none => created at the top level). base_unit and every unit of
--     `units` ("كرتونة:24;شوال:50", name:factor separated by ; or ؟) are found by name_ar, then by name_en (case-insensitive) and created when
--     missing; a unit twice in a row => 'duplicate', the base unit with another factor => 'base_factor', a bad factor (> 0, 6 decimals) =>
--     'invalid'; at most 20 units. barcodes ("a;b", at most 20) belong to the BASE unit. price_retail goes to the default price list and
--     price_wholesale to the active list named «جملة» (none => {field, code:'no_price_list'}), both for the base unit, in price_currency
--     (SDG by default). A file with prices also needs inventory.prices.manage (as item_upsert). tax = the name_ar of an active tax.
--     scale_code: digits, stored canonical (00042 = 42); required when is_weighed, refused otherwise. Error shape {row, field, code}, row
--     counted from 1, ordered by row (at most 500, then truncated). The existence of codes, scale codes and barcodes is one set-based pass
--     after the rows (not one query per row), and so is "twice in the payload" ('duplicate_row').
--  B. Size and time: 1..2000 rows (too many => {field:'rows', code:'too_many_rows', max}, before any work) AND at most 30000 entries
--     (items + units, the base unit included + barcodes + prices of the file: {field:'rows', code:'too_many_entries', max}; a row may carry 20
--     barcodes and 20 units, so rows alone do not bound the work, and every written row is audited, about 0.1 ms each). Each RPC carries
--     `set statement_timeout = '15s'` (effective through PostgREST only, see opening_stock_apply J), the checks are linear and the writes
--     are ONE statement per table kind, set-based, joining no table written by an earlier statement of the call (jsonb id maps). APPLY of
--     2000 rows takes 1.3 s (a plain row) to 1.9 s (4 units, 2 barcodes, 2 prices a row, 18000 entries) on the development database; at the
--     entry cap about 3.3 s.
--  C. apply = validate + write in one transaction under the advisory lock 'import_items:<company>'. Optional request_id in the object form
--     {request_id?, file_name?, rows} (the T002-D pattern as opening_stock_apply F): a repeat by the same user with the same rows returns
--     the stored result with replayed:true (nothing written, not counted by the rate limit); another user => DUPLICATE {field:'request_id'};
--     other rows => VALIDATION_FAILED request_id/conflict. Rate limit: 10 applications per hour per company (the existing rule
--     rpc:import_*_apply, applied here with private.hit). A concurrent creation of the same code or barcode by item_upsert surfaces as
--     DUPLICATE (the unique index), nothing written.
--  D. import_jobs (docs/trd/02 §7): one row per APPLIED import {kind, file_name, status, row_count, rows_hash, client_request_id, errors, result}.
--     RLS: inventory.items.manage. No direct write grant; audit trigger; the audit event import_items_apply names counts only.
--  E. CATEGORIES AND UNITS. item_category_upsert(p_category {id?, name_ar, name_en?, parent_id?, is_active?}) and unit_upsert(p_unit
--     {id?, name_ar, name_en?, is_active?}), permission inventory.items.manage, written like item_upsert (a key present changes the field,
--     json null clears a nullable one, an absent key keeps it). RENAMING is always allowed (a name is a label: documents store ids and
--     factors, never names; only the uniqueness of the name per parent / per company is enforced: DUPLICATE {field:'name_ar'}).
--     A category's PARENT may change but never into a cycle (itself or one of its own descendants: parent_id/cycle) nor under an
--     inactive parent (parent_id/inactive, also at creation); a category cannot be reactivated under an inactive parent
--     (is_active/parent_inactive). DEACTIVATING a category that an ACTIVE item uses, or that has an ACTIVE child, or a unit that an ACTIVE
--     item's item_units use (the base unit included) is refused IN_USE {field:'is_active', reason:'has_items' | 'has_children'}; inactive
--     items do not count. A unit has nothing but its names, so "changing a unit that item_units reference" is a rename, allowed. The
--     category writer takes the advisory lock 'item_categories:<company>' (two moves cannot race into a cycle); unit_upsert locks the
--     unit row FOR UPDATE (an item_upsert that adds the unit waits, then sees the answer). is_active is a picker flag: item_upsert
--     does not check it for an item that already uses the row, and an item_upsert that races a deactivation may still add a reference.
--  F. REPORTS (p_company_id, p_filters jsonb default '{}'), VOLATILE (rate rule rpc:report_* is user keyed, invariant 13), security
--     definer, `set statement_timeout = '15s'`, p_write = false (a read-only company reads). Authorization: membership for the quantity
--     reports (the quantities are readable by every member through RLS); the valuation needs inventory.cost.view (INSUFFICIENT_PERMISSION
--     {code:'cost_restricted'}, nothing else in the error); the stock card carries unit_cost_base and cost_amount per move only for a
--     caller with inventory.cost.view and OMITS those keys otherwise (cost_visible says which). No cost in any other report or in errors.
--     Filters (all optional): branch_ids, warehouse_ids (intersected with the caller's branches; the others are silently dropped, as the
--     accounting reports do), warehouse_id (card), item_id, category_id (the category and its descendants), from / to (card, 'YYYY-MM-DD',
--     company time; to defaults to today, from to the start of the fiscal year of `to`), days (expiry, 0..3650), include_zero (balances),
--     limit (1..5000), after (the cursor a truncated result returns in `next`). Errors VALIDATION_FAILED {errors:[{field, code}]}:
--     filters / branch_ids / warehouse_ids / warehouse_id / item_id / category_id / from / to / days / limit / include_zero / after
--     (invalid), item_id / category_id / warehouse_id (not_found), item_id (required, card), from (after_to). STOCK = the NORMAL warehouses
--     (the transit warehouse is a company-level quantity and has its own report); the scope of a report = the normal warehouses of the
--     caller's branches, narrowed by the filters. Reports that list rows are paged by a keyset (balances, valuation, card) or cut at `limit`
--     with truncated:true (the exception lists: low stock, expiry, negative stock, transit).
--  G. VALUATION: per item with stock, quantity (in scope) and value. When the scope is EVERY normal warehouse of the company (the caller
--     has every branch and no filter narrows the warehouses) the value of an item is item_costs.stock_value_base, the exact ledger value, so
--     the total equals the balance of the inventory account (the books invariant) and totals.in_transit_value is what the open transfers
--     carry (their amounts live in goods_in_transit, outside the item value; narrowed by item / category filters). In any narrower scope
--     (a branch-limited holder of inventory.cost.view, or a warehouse / branch filter) the engine's per-item value cannot be split by
--     warehouse, so value = round(quantity in scope x average cost, 2), exact = false, and no in-transit figure is given (a company
--     figure): a caller never gets a company value minus his own to subtract. The valuation is of NOW: the engine keeps the current value
--     only, so there is no "as of a past date" (a question for the owner, not guessed).
--  H. STOCK CARD: the moves of one item in the scope, ordered (move_date, created_at, id): reversals are back-dated (an opening undo takes
--     the opening's date, a write-off reversal the day it is made), so created_at, which the engine stamps with clock_timestamp(), is what
--     puts a reversal after what it reverses. Running balance over the scope; opening = the quantity before `from`; paging by keyset
--     {move_date, created_at, id} with the running balance computed over the whole window (the cost grows with the requested window, never
--     with the company's history: the moves come through stock_moves_item_date_idx, the opening quantity from the item's own earlier moves).
--  I. LOW STOCK: the minimum of an item (items.min_stock, a COMPANY figure) is compared with the item's stock in every normal warehouse
--     and only for a caller whose scope is the whole company (G: a part of the stock cannot be judged by the company minimum); the
--     minimum of a warehouse (item_warehouse_settings) is compared with that warehouse's stock, in any scope. Strictly below the minimum;
--     inactive items, services and a zero minimum are left out. (No RPC writes item_warehouse_settings yet: until one does only the item
--     minimum exists in practice.)
--  J. EXPIRY: batches with stock (> 0) in the scope and an expiry date up to today + days (the filter) or, without it, up to today + the
--     item's own expiry_alert_days; expired batches are included (status 'expired', days_left negative), the earliest first.
--  K. GOODS IN TRANSIT: the SENT, not yet received or cancelled transfers the caller can see (source or destination branch in his scope,
--     RLS-equivalent), with their lines in base quantity, and a by-item summary of those transfers. Quantities only. No company total is
--     given to a member who does not see the transfers (a branch-limited member sees the transfers of his branches only).

-- ================================================================ import_jobs
create table public.import_jobs (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  kind              text not null check (kind ~ '^[a-z][a-z_]{0,39}$'),
  file_name         text check (file_name is null or char_length(file_name) <= 200),
  status            text not null default 'applied' check (status in ('validated', 'applied', 'failed')),
  row_count         int not null check (row_count >= 0),
  rows_hash         text not null check (rows_hash ~ '^[0-9a-f]{32}$'),
  client_request_id uuid,
  errors            jsonb not null default '[]'::jsonb,
  result            jsonb not null default '{}'::jsonb,
  created_at        timestamptz not null default clock_timestamp(),
  created_by        uuid,
  unique (company_id, id)
);
create index import_jobs_company_kind_idx on public.import_jobs (company_id, kind, created_at);
create unique index import_jobs_request_uq on public.import_jobs (company_id, kind, client_request_id) where client_request_id is not null;

alter table public.import_jobs enable row level security;
alter table public.import_jobs force row level security;
revoke all on public.import_jobs from public, anon, authenticated;
grant select on public.import_jobs to authenticated;
create policy import_jobs_select on public.import_jobs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.items.manage')));
create trigger audit_import_jobs after insert or update or delete on public.import_jobs
  for each row execute function private.audit_trigger();

-- goods in transit: the sent transfers of a company, however long its history (decision K)
create index stock_transfers_sent_idx on public.stock_transfers (company_id, sent_at, id) where status = 'sent';

-- expiry: the batches that expire soonest, whichever the item (the item-first index batches_expiry_idx cannot serve this)
create index batches_company_expiry_idx on public.batches (company_id, expiry_date) where expiry_date is not null;
-- negative stock: only the (item, warehouse, batch) balances below zero
create index stock_balances_negative_idx on public.stock_balances (company_id, warehouse_id, item_id) where qty < 0;

-- ================================================================ private.import_items_rows
-- The row checks of import_items_validate and import_items_apply (linear: one pass over the rows with preloaded name maps, then one
-- set-based pass over the payload for the duplicates). p_rows is a non-empty array of at most 2000 elements (the callers checked).
-- Returns {errors:[{row, field, code}] ordered by row (at most 500), truncated, items, units, barcodes, prices (the resolved rows of a
--  payload WITHOUT errors, flat, keyed by the lower-case item code `ck`), new_categories:[name], new_units:[name]}.
create or replace function private.import_items_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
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
begin
  select coalesce(jsonb_object_agg(u.name_ar, u.id), '{}'::jsonb) into v_uar from public.units u where u.company_id = p_company;
  select coalesce(jsonb_object_agg(x.k, x.id), '{}'::jsonb) into v_uen
    from (select lower(u.name_en) as k, (array_agg(u.id order by u.created_at, u.id))[1] as id
            from public.units u where u.company_id = p_company and u.name_en is not null group by lower(u.name_en)) x;
  select coalesce(jsonb_object_agg(x.name_ar, jsonb_build_object('n', x.n, 'id', x.id, 'a', x.a)), '{}'::jsonb) into v_cats
    from (select c.name_ar, count(*) as n, (array_agg(c.id order by c.id))[1] as id, bool_and(c.is_active) as a
            from public.item_categories c where c.company_id = p_company group by c.name_ar) x;
  select coalesce(jsonb_object_agg(x.name_ar, jsonb_build_object('n', x.n, 'id', x.id)), '{}'::jsonb) into v_taxes
    from (select t.name_ar, count(*) as n, (array_agg(t.id order by t.id))[1] as id
            from public.taxes t where t.company_id = p_company and t.is_active group by t.name_ar) x;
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
    v_min := null; v_ret := null; v_who := null; v_track := false; v_weighed := false; v_wbad := false; v_scale := null; v_sbad := false;
    v_base_name := null; v_base_id := null; v_base_key := null; v_base_listed := false; v_seen := '{}'; v_uinv := false; v_udup := false;
    v_ubase := false; v_ents := '{}'; v_btok := '{}'; v_binv := false;

    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select jsonb_object_keys(v_row) loop
      if v_k not in ('code', 'name_ar', 'category', 'base_unit', 'units', 'barcodes', 'price_currency', 'price_retail', 'price_wholesale',
                     'tax', 'min_stock', 'track_batches', 'is_weighed', 'scale_code') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      end if;
    end loop;

    -- ---------------------------------------------------------------- code, name
    v_t := jsonb_typeof(v_row -> 'code');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
    else
      v_code := case when v_t in ('string', 'number') then nullif(btrim(v_row ->> 'code'), '') end;
      if v_code is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'required'));
      elsif char_length(v_code) > 60 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
      end if;
    end if;
    v_t := jsonb_typeof(v_row -> 'name_ar');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'invalid'));
    else
      v_name := case when v_t in ('string', 'number') then nullif(btrim(v_row ->> 'name_ar'), '') end;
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
      v_cat_txt := case when v_t in ('string', 'number') then nullif(btrim(v_row ->> 'category'), '') end;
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
      v_tax_txt := case when v_t in ('string', 'number') then nullif(btrim(v_row ->> 'tax'), '') end;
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
    elsif v_t = 'string' and btrim(v_row ->> 'price_currency') <> '' then
      v_cur := upper(btrim(v_row ->> 'price_currency'));
      if v_cur not in ('SDG', 'USD') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'price_currency', 'code', 'invalid'));
        v_cur := 'SDG';
      end if;
    end if;

    -- ---------------------------------------------------------------- numbers: min_stock (6 decimals), the two prices (4 decimals), all >= 0
    foreach v_k in array array['min_stock', 'price_retail', 'price_wholesale'] loop
      v_num := null; v_txt := null; v_bad := false;
      v_t := jsonb_typeof(v_row -> v_k);
      if v_t in ('string', 'number') then
        v_txt := nullif(btrim(v_row ->> v_k), '');
      elsif v_t in ('boolean', 'array', 'object') then
        v_bad := true;
      end if;
      if v_txt is not null then
        if v_txt !~ '^[0-9]+([.][0-9]+)?$' then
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
      if v_bad then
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
        v_txt := lower(btrim(v_row ->> v_k));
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
    elsif v_t in ('string', 'number') and btrim(v_row ->> 'scale_code') <> '' then
      v_txt := btrim(v_row ->> 'scale_code');
      if v_txt !~ '^[0-9]{1,12}$' then
        v_sbad := true;
      else
        v_scale := regexp_replace(v_txt, '^0+(?=[0-9])', '');
      end if;
    end if;
    if v_sbad then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', 'invalid'));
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
      v_base_name := case when v_t in ('string', 'number') then nullif(btrim(v_row ->> 'base_unit'), '') end;
      if v_base_name is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'required'));
      elsif char_length(v_base_name) > 60 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'invalid'));
        v_base_name := null;
      else
        v_base_id := (v_uar ->> v_base_name)::uuid;
        if v_base_id is null then v_base_id := (v_uen ->> lower(v_base_name))::uuid; end if;
        v_base_key := coalesce(v_base_id::text, 'n:' || v_base_name);
        if v_base_id is null and not (v_newun ? v_base_name) then
          v_newun := v_newun || jsonb_build_object(v_base_name, true);
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- units "name:factor;name:factor" (the base unit is always factor 1)
    v_t := jsonb_typeof(v_row -> 'units');
    if v_t in ('boolean', 'array', 'object') then
      v_uinv := true;
    elsif v_t in ('string', 'number') and btrim(v_row ->> 'units') <> '' then
      foreach v_part in array regexp_split_to_array(btrim(v_row ->> 'units'), '\s*[;؛]\s*') loop
        v_part := btrim(v_part);
        if v_part = '' then continue; end if;
        if v_part !~ '^[^:]+:[^:]+$' then v_uinv := true; continue; end if;
        v_uname := btrim(split_part(v_part, ':', 1));
        v_ftxt := btrim(split_part(v_part, ':', 2));
        if v_uname = '' or char_length(v_uname) > 60 or v_ftxt !~ '^[0-9]+([.][0-9]{1,6})?$' then
          v_uinv := true;
          continue;
        end if;
        v_factor := v_ftxt::numeric;
        if v_factor <= 0 or v_factor >= 100000000000000 then v_uinv := true; continue; end if;
        v_uid := (v_uar ->> v_uname)::uuid;
        if v_uid is null then v_uid := (v_uen ->> lower(v_uname))::uuid; end if;
        v_ukey := coalesce(v_uid::text, 'n:' || v_uname);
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
        if v_uid is null and not (v_newun ? v_uname) then
          v_newun := v_newun || jsonb_build_object(v_uname, true);
        end if;
        v_ents := array_append(v_ents, jsonb_build_object('unit_id', v_uid, 'name', v_uname, 'factor', v_factor));
      end loop;
      if cardinality(v_seen) + 1 > 20 then v_uinv := true; end if;
    end if;
    if v_uinv then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'invalid')); end if;
    if v_udup then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'duplicate')); end if;
    if v_ubase then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'base_factor')); end if;

    -- ---------------------------------------------------------------- barcodes "a;b" of the base unit (the duplicates come from the set-based pass below)
    v_t := jsonb_typeof(v_row -> 'barcodes');
    if v_t in ('boolean', 'array', 'object') then
      v_binv := true;
    elsif v_t in ('string', 'number') and btrim(v_row ->> 'barcodes') <> '' then
      foreach v_part in array regexp_split_to_array(btrim(v_row ->> 'barcodes'), '\s*[;؛]\s*') loop
        v_part := btrim(v_part);
        if v_part = '' then continue; end if;
        if v_part !~ '^[^[:space:][:cntrl:]]{1,64}$' then
          v_binv := true;
        else
          v_btok := array_append(v_btok, v_part);
        end if;
      end loop;
      if cardinality(v_btok) > 20 then v_binv := true; end if;
    end if;
    if v_binv then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'barcodes', 'code', 'invalid')); end if;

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
        'base_unit_id', v_base_id, 'base_unit', case when v_base_id is null then v_base_name end,
        'currency', v_cur, 'tax_id', v_tax_id, 'track', v_track, 'weighed', v_weighed, 'scale', v_scale, 'min_stock', v_min));
      v_units := array_append(v_units, jsonb_build_object('ck', lower(v_code), 'unit_id', v_base_id, 'name', v_base_name, 'factor', 1));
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
        select r.n, lower(btrim(r.v ->> 'code')) as k from r
         where jsonb_typeof(r.v -> 'code') in ('string', 'number') and btrim(r.v ->> 'code') <> '' and char_length(btrim(r.v ->> 'code')) <= 60),
      cx as (select c.n, c.k, row_number() over (partition by c.k order by c.n) as rn from c),
      b as (
        select r.n, btrim(t.tok) as tok
          from r, lateral regexp_split_to_table(case when jsonb_typeof(r.v -> 'barcodes') in ('string', 'number')
                                                     then btrim(r.v ->> 'barcodes') else '' end, '\s*[;؛]\s*') t(tok)
         where btrim(t.tok) ~ '^[^[:space:][:cntrl:]]{1,64}$'),
      bx as (select b.n, b.tok, row_number() over (partition by b.tok order by b.n) as rn from b),
      s as (
        select r.n, regexp_replace(btrim(r.v ->> 'scale_code'), '^0+(?=[0-9])', '') as k from r
         where jsonb_typeof(r.v -> 'scale_code') in ('string', 'number') and btrim(r.v ->> 'scale_code') ~ '^[0-9]{1,12}$'
           and lower(btrim(coalesce(r.v ->> 'is_weighed', ''))) in ('true', '1', 'yes', 'y', 'نعم')),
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
    'new_units', (select coalesce(jsonb_agg(k), '[]'::jsonb) from jsonb_object_keys(v_newun) k));
end $$;
revoke all on function private.import_items_rows(uuid, jsonb) from public, anon, authenticated;

-- ================================================================ import_items_validate
-- p_rows: the array of rows, or the object {rows, file_name?, request_id?} (the object form is what apply takes; validate checks its
-- shape the same way and ignores the two optional keys). Needs inventory.items.manage (read-only companies may validate) and, when a
-- row carries a price, inventory.prices.manage. Result {valid, errors:[{row, field, code}], rows, items, categories, units, barcodes,
-- prices, truncated, warnings}: the counts are what apply would create and are 0 when the payload has errors.
-- Errors: VALIDATION_FAILED {errors:[{field:'rows', code: invalid | too_many_rows (+ max)}, {field: <unknown key>, code:'unknown'}, ...]}.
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
                and ((jsonb_typeof(r -> 'price_retail') in ('string', 'number', 'boolean', 'array', 'object') and btrim(r ->> 'price_retail') <> '')
                  or (jsonb_typeof(r -> 'price_wholesale') in ('string', 'number', 'boolean', 'array', 'object') and btrim(r ->> 'price_wholesale') <> ''))) then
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
revoke execute on function public.import_items_validate(uuid, jsonb) from public, anon;
grant execute on function public.import_items_validate(uuid, jsonb) to authenticated;

-- ================================================================ import_items_apply
-- Same payload as validate. Creates every category and unit the file names that does not exist (top-level categories), then the
-- items with their units, barcodes and prices, in one transaction; one import_jobs row; the audit event import_items_apply (counts).
-- Result {id (the import job), status:'applied', rows, items, categories, units, barcodes, prices, warnings} (+ replayed:true).
-- Errors: validate's, VALIDATION_FAILED {errors:[{row, field, code}], truncated} for the rows, DUPLICATE {field: code | scale_code |
-- barcode [, barcode] | request_id}, INSUFFICIENT_PERMISSION {permission}, RATE_LIMITED.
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
        v_file := nullif(btrim(p_rows ->> 'file_name'), '');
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
                and ((jsonb_typeof(r -> 'price_retail') in ('string', 'number', 'boolean', 'array', 'object') and btrim(r ->> 'price_retail') <> '')
                  or (jsonb_typeof(r -> 'price_wholesale') in ('string', 'number', 'boolean', 'array', 'object') and btrim(r ->> 'price_wholesale') <> ''))) then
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
    select coalesce(jsonb_object_agg(u.name_ar, u.id), '{}'::jsonb) into v_umap
      from public.units u
     where u.company_id = p_company_id and u.name_ar = any (array(select jsonb_array_elements_text(v_res -> 'new_units')));

    insert into public.items (company_id, code, name_ar, category_id, kind, base_unit_id, price_currency, tax_id, track_batches,
                              is_weighed, scale_code, min_stock, created_by, updated_by)
    select p_company_id, x.code, x.name_ar, coalesce(x.cat_id, (v_cmap ->> x.cat_name)::uuid), 'stock',
           coalesce(x.base_unit_id, (v_umap ->> x.base_unit)::uuid), x.currency, x.tax_id, x.track, x.weighed, x.scale, x.min_stock,
           auth.uid(), auth.uid()
      from jsonb_to_recordset(v_res -> 'items') as x(code text, name_ar text, cat_id uuid, cat_name text, base_unit_id uuid, base_unit text,
                                                    currency text, tax_id uuid, track boolean, weighed boolean, scale text, min_stock numeric);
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
revoke execute on function public.import_items_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_items_apply(uuid, jsonb) to authenticated;

-- ================================================================ item_category_upsert
-- p_category: {id?, name_ar, name_en?, parent_id?, is_active?}. Create: name_ar required. Update (id): only the keys present change
-- (json null clears name_en, and moves the category to the top level for parent_id). Permission inventory.items.manage.
-- Returns {id, name_ar, name_en, parent_id, is_active, created}.
-- Errors: VALIDATION_FAILED {errors:[{field, code}]}: category (invalid), id (invalid), name_ar | name_en | is_active (invalid),
-- parent_id (invalid | not_found | cycle | inactive), is_active (parent_inactive); NOT_FOUND (unknown id); DUPLICATE {field:'name_ar'};
-- IN_USE {field:'is_active', reason: has_items | has_children}.
create or replace function public.item_category_upsert(p_company_id uuid, p_category jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.item_categories%rowtype;
  v_name_ar text;
  v_name_en text;
  v_parent uuid;
  v_parent_active boolean;
  v_active boolean;
  v_tmp uuid;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_category is null or jsonb_typeof(p_category) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'category', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_category -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_category -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_category ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;
  v_new := v_id is null;

  -- one writer at a time per company: two moves cannot race into a cycle, nor two creations into the same name
  perform pg_advisory_xact_lock(hashtextextended('item_categories:' || p_company_id::text, 0));
  if not v_new then
    select * into v_cur from public.item_categories c where c.company_id = p_company_id and c.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_parent := v_cur.parent_id; v_active := v_cur.is_active;
  else
    v_active := true;
  end if;

  if v_new or p_category ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_category -> 'name_ar') = 'string' then v_name_ar := btrim(p_category ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_category -> 'name_en') = 'string' then
      v_name_en := nullif(btrim(p_category ->> 'name_en'), '');
      if char_length(v_name_en) > 120 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_category -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'is_active' then
    if jsonb_typeof(p_category -> 'is_active') = 'boolean' then
      v_active := (p_category ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'parent_id' then
    v_tmp := null;
    if jsonb_typeof(p_category -> 'parent_id') = 'string' then
      begin
        v_tmp := (p_category ->> 'parent_id')::uuid;
        select c.is_active into v_parent_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_found');
        elsif not v_new and exists (
                with recursive d as (
                  select c.id from public.item_categories c where c.company_id = p_company_id and c.id = v_id
                  union all
                  select c.id from public.item_categories c join d on c.parent_id = d.id where c.company_id = p_company_id)
                select 1 from d where d.id = v_tmp) then
          v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'cycle');
        elsif v_tmp is distinct from v_parent and not v_parent_active then
          v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'inactive');
        else
          v_parent := v_tmp;
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_category -> 'parent_id') = 'null' then
      v_parent := null;
    else
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
    end if;
  end if;
  -- reactivating a category under an inactive parent
  if not v_new and v_active and not v_cur.is_active and v_parent is not null and jsonb_array_length(v_errors) = 0 then
    if not exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_parent and c.is_active) then
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'parent_inactive');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.parent_id is not distinct from v_parent
               and c.name_ar = v_name_ar and c.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;

  -- a category that active items or active sub-categories use stays active
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.items i where i.company_id = p_company_id and i.category_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
    if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.parent_id = v_id and c.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_children')::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.item_categories (company_id, parent_id, name_ar, name_en, is_active, created_by, updated_by)
      values (p_company_id, v_parent, v_name_ar, v_name_en, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.item_categories c
         set parent_id = v_parent, name_ar = v_name_ar, name_en = v_name_en, is_active = v_active,
             updated_at = now(), updated_by = auth.uid()
       where c.company_id = p_company_id and c.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'parent_id', v_parent, 'is_active', v_active,
                            'created', v_new);
end $$;
revoke execute on function public.item_category_upsert(uuid, jsonb) from public, anon;
grant execute on function public.item_category_upsert(uuid, jsonb) to authenticated;

-- ================================================================ unit_upsert
-- p_unit: {id?, name_ar, name_en?, is_active?}. Create: name_ar required. Update (id): only the keys present change. Permission
-- inventory.items.manage. Returns {id, name_ar, name_en, is_active, created}.
-- Errors: VALIDATION_FAILED {errors:[{field, code}]}: unit | id | name_ar | name_en | is_active (invalid); NOT_FOUND; DUPLICATE
-- {field:'name_ar'}; IN_USE {field:'is_active', reason:'has_items'} (an active item uses the unit, as its base unit or in its units).
create or replace function public.unit_upsert(p_company_id uuid, p_unit jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.units%rowtype;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_unit is null or jsonb_typeof(p_unit) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'unit', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_unit -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_unit -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_unit ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- the row lock: an item_upsert that adds the unit waits for this answer
    select * into v_cur from public.units u where u.company_id = p_company_id and u.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;
  if v_new then
    v_active := true;
  else
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := v_cur.is_active;
  end if;

  if v_new or p_unit ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_unit -> 'name_ar') = 'string' then v_name_ar := btrim(p_unit ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_unit -> 'name_en') = 'string' then
      v_name_en := nullif(btrim(p_unit ->> 'name_en'), '');
      if char_length(v_name_en) > 60 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_unit -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'is_active' then
    if jsonb_typeof(p_unit -> 'is_active') = 'boolean' then
      v_active := (p_unit ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.units u where u.company_id = p_company_id and u.name_ar = v_name_ar and u.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id
                where iu.company_id = p_company_id and iu.unit_id = v_id and i.is_active)
       or exists (select 1 from public.items i where i.company_id = p_company_id and i.base_unit_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.units (company_id, name_ar, name_en, is_active, created_by, updated_by)
      values (p_company_id, v_name_ar, v_name_en, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.units u
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where u.company_id = p_company_id and u.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active, 'created', v_new);
end $$;
revoke execute on function public.unit_upsert(uuid, jsonb) from public, anon;
grant execute on function public.unit_upsert(uuid, jsonb) to authenticated;

-- ================================================================ private.inv_report_args
-- The filters of the inventory reports, validated and resolved (p_kind: bal | val | card | low | exp | neg | tr). Bad input =>
-- VALIDATION_FAILED {errors:[{field, code}]} in the order filters, branch_ids, warehouse_ids, warehouse_id, item_id, category_id, from,
-- to, days, limit, include_zero, after; unknown keys are ignored, so are keys a report does not use. Returns
--  o_branches  the caller's branches, narrowed by branch_ids (the others silently dropped, as the accounting reports do),
--  o_wh        the NORMAL warehouses of those branches, narrowed by warehouse_ids (and warehouse_id for the card),
--  o_whole     true when o_wh is every normal warehouse of the company,
--  o_req_wh    the requested warehouse ids (null when none), o_item, o_cats (the category and its descendants, null when no filter),
--  o_wh1, o_from, o_to (card), o_days, o_zero, o_limit (default 1000), o_after, o_today and o_tz (the company's).
create or replace function private.inv_report_args(p_company uuid, p_member uuid, p_filters jsonb, p_kind text)
returns table (o_branches uuid[], o_wh uuid[], o_whole boolean, o_req_wh uuid[], o_item uuid, o_cats uuid[], o_wh1 uuid,
               o_from date, o_to date, o_days int, o_zero boolean, o_limit int, o_after jsonb, o_today date, o_tz text)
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
  v_zero boolean := false;
  v_limit int := 1000;
  v_after jsonb;
  v_tz text;
  v_today date;
  v_scope uuid[];
  v_wh uuid[];
  v_ok boolean;
begin
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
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

  if p_kind in ('bal', 'val', 'card', 'low', 'exp', 'neg') then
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

  if p_kind in ('bal', 'val', 'low', 'exp', 'neg') and v_f ? 'category_id' and jsonb_typeof(v_f -> 'category_id') <> 'null' then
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
        union all
        select c.id from public.item_categories c join d on c.parent_id = d.id where c.company_id = p_company)
      select array_agg(d.id) into v_cats from d;
      if v_cats is null then
        v_errs := v_errs || jsonb_build_object('field', 'category_id', 'code', 'not_found');
      end if;
    end if;
  end if;

  if p_kind = 'card' then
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

  if p_kind = 'exp' and v_f ? 'days' and jsonb_typeof(v_f -> 'days') <> 'null' then
    if jsonb_typeof(v_f -> 'days') = 'number' and (v_f ->> 'days')::numeric = trunc((v_f ->> 'days')::numeric)
       and (v_f ->> 'days')::numeric between 0 and 3650 then
      v_days := (v_f ->> 'days')::int;
    else
      v_errs := v_errs || jsonb_build_object('field', 'days', 'code', 'invalid');
    end if;
  end if;

  if v_f ? 'limit' and jsonb_typeof(v_f -> 'limit') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') = 'number' and (v_f ->> 'limit')::numeric = trunc((v_f ->> 'limit')::numeric)
       and (v_f ->> 'limit')::numeric between 1 and 5000 then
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

  if p_kind = 'card' then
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
    v_req_w, v_item, v_cats, v_wh1, v_from, v_to, v_days, v_zero, v_limit, v_after, v_today, v_tz;
end $$;
revoke all on function private.inv_report_args(uuid, uuid, jsonb, text) from public, anon, authenticated;

-- ================================================================ report_stock_balances
-- p_filters: branch_ids, warehouse_ids, item_id, category_id (the category and its sub-categories), include_zero (default false),
-- limit (1..5000, default 1000), after (the `next` of the previous page). Every member may read it (the quantities are visible to
-- every member through RLS); a caller sees the warehouses of his own branches. No cost key anywhere.
-- Result {rows:[{item_id, code, name_ar, warehouse_id, warehouse_code, warehouse_name, batch_id, batch_no, expiry_date, qty,
--   base_unit, display_unit, display_qty}], truncated, next}: ordered by item code, warehouse code, batch number; the display unit is the
-- largest unit of the item that is not above the quantity (the base unit when none is). `next` is {code, warehouse_code, batch_no}
-- ('' for no batch) when truncated, else null. The transit warehouse is not listed (report_goods_in_transit).
create or replace function public.report_stock_balances(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
  v_next jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'bal');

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
         and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))
         and (v_a.o_after is null
              or (i.code, w.code, coalesce(b.batch_no, '')) > (v_a.o_after ->> 'code', v_a.o_after ->> 'warehouse_code', v_a.o_after ->> 'batch_no'))
       order by i.code, w.code, coalesce(b.batch_no, '')
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('rows', v_rows, 'truncated', v_trunc, 'next', case when v_trunc then v_next end);
end $$;
revoke execute on function public.report_stock_balances(uuid, jsonb) from public, anon;
grant execute on function public.report_stock_balances(uuid, jsonb) to authenticated;

-- ================================================================ report_stock_valuation
-- Needs inventory.cost.view (INSUFFICIENT_PERMISSION {code:'cost_restricted'} otherwise). p_filters: branch_ids, warehouse_ids, item_id,
-- category_id, limit (1..5000, default 1000), after (the `next` of the previous page, {code}).
-- Result {exact, rows:[{item_id, code, name_ar, qty, avg_cost_base, value}] ordered by item code, truncated, next,
--   totals:{value, items, in_transit_value (only when exact)}}. The totals cover every item of the filters, not the page.
-- exact = the scope is every normal warehouse of the company: value is item_costs.stock_value_base, the ledger value of the item, so
-- totals.value is the balance of the inventory account (goods in transit are outside it, totals.in_transit_value is what the open
-- transfers carry). In a narrower scope value = round(quantity x average cost, 2), exact false, no in-transit figure.
-- The valuation is of now; there is no "as of a past date" (the engine keeps the current value only).
create or replace function public.report_stock_valuation(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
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

  with s as (
    select sb.item_id, sum(sb.qty) as qty
      from public.stock_balances sb
      join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
     where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh)
       and (v_a.o_item is null or sb.item_id = v_a.o_item)
       and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))
     group by sb.item_id),
  ids as (
    select s.item_id from s
    union
    select ic.item_id from public.item_costs ic
      join public.items i on i.company_id = ic.company_id and i.id = ic.item_id
     where v_a.o_whole and ic.company_id = p_company_id and ic.stock_value_base <> 0
       and (v_a.o_item is null or ic.item_id = v_a.o_item)
       and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))),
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
                                            and i.category_id = any (v_a.o_cats)));
    v_totals := v_totals || jsonb_build_object('in_transit_value', v_transit);
  end if;

  return jsonb_build_object('exact', v_a.o_whole, 'rows', v_rows, 'truncated', v_trunc, 'next', case when v_trunc then v_next end,
                            'totals', v_totals);
end $$;
revoke execute on function public.report_stock_valuation(uuid, jsonb) from public, anon;
grant execute on function public.report_stock_valuation(uuid, jsonb) to authenticated;

-- ================================================================ report_item_card
-- p_filters: item_id (required), from, to ('YYYY-MM-DD', company time, to inclusive; default the start of the fiscal year of `to` up to
-- today), warehouse_id (a normal warehouse), branch_ids, warehouse_ids, limit (1..5000, default 1000), after (the `next` of the previous
-- page). The moves of the item in the caller's warehouses, ordered move_date, created_at, id (a reversal is dated like what it reverses
-- or the day it is made, so created_at, which the engine stamps with the clock, puts it after).
-- Result {item:{id, code, name_ar, base_unit}, from, to, opening:{qty}, rows:[{move_id, move_date, created_at, move_type, warehouse_code,
--   batch_no, qty, balance, source_type, source_id [, unit_cost_base, cost_amount]}], totals:{in, out, closing}, cost_visible, truncated,
--   next}. The balance runs from `opening` (the quantity before `from`) over the whole window, so a later page carries it on; the totals
--   cover the whole window. The two cost keys are present only for a caller with inventory.cost.view (cost_visible says which).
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
                   || case when v_cost then jsonb_build_object('unit_cost_base', c.unit_cost_base, 'cost_amount', c.cost_amount)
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
    'from', v_a.o_from, 'to', v_a.o_to, 'opening', jsonb_build_object('qty', v_open::numeric(20, 6)), 'rows', v_rows,
    'totals', jsonb_build_object('in', v_in::numeric(20, 6), 'out', v_out::numeric(20, 6), 'closing', (v_open + v_in - v_out)::numeric(20, 6)),
    'cost_visible', v_cost, 'truncated', v_trunc, 'next', case when v_trunc then v_next end);
end $$;
revoke execute on function public.report_item_card(uuid, jsonb) from public, anon;
grant execute on function public.report_item_card(uuid, jsonb) to authenticated;

-- ================================================================ report_low_stock
-- p_filters: branch_ids, warehouse_ids, item_id, category_id, limit (1..5000, default 1000). Active stock items strictly below a
-- minimum; a zero or missing minimum is no minimum. Two levels: 'item' compares the company minimum of an item (items.min_stock) with its
-- stock in every normal warehouse, and is evaluated ONLY for a caller whose scope is the whole company (a part of the stock cannot be
-- judged by a company figure); 'warehouse' compares the minimum of an item in a warehouse (item_warehouse_settings) with that
-- warehouse's stock, in any scope. Result {item_level, rows:[{item_id, code, name_ar, level, warehouse_code, min_stock, qty, shortage}]
-- ordered by item code, level, warehouse code, truncated}. No cost key.
create or replace function public.report_low_stock(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'low');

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
             and (v_a.o_item is null or i.id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))
           group by i.id
          having coalesce(sum(sb.qty), 0) < i.min_stock
          union all
          select i.id, i.code, i.name_ar, 'warehouse', w.code, s.min_stock, coalesce(sum(sb.qty), 0)
            from public.item_warehouse_settings s
            join public.items i on i.company_id = s.company_id and i.id = s.item_id
            join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
            left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
           where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
             and (v_a.o_item is null or i.id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))
           group by i.id, w.id, s.min_stock
          having coalesce(sum(sb.qty), 0) < s.min_stock) u
       order by u.code, u.level, u.wcode
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('item_level', v_a.o_whole, 'rows', v_rows, 'truncated', v_trunc);
end $$;
revoke execute on function public.report_low_stock(uuid, jsonb) from public, anon;
grant execute on function public.report_low_stock(uuid, jsonb) to authenticated;

-- ================================================================ report_expiry
-- p_filters: days (0..3650; absent = each item's own expiry_alert_days), branch_ids, warehouse_ids, item_id, category_id, limit.
-- Batches with stock (> 0) in the caller's warehouses whose expiry date is up to today + days (company time); expired ones are listed
-- (status 'expired', days_left negative), the earliest first. Result {days (the filter, null when absent), rows:[{item_id, code,
-- name_ar, batch_id, batch_no, warehouse_code, qty, expiry_date, status: expired | near, days_left}], truncated}. No cost key.
create or replace function public.report_expiry(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'exp');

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
         and (v_a.o_item is null or b.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))
       order by b.expiry_date, b.batch_no, w.code, i.code
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('days', v_a.o_days, 'rows', v_rows, 'truncated', v_trunc);
end $$;
revoke execute on function public.report_expiry(uuid, jsonb) from public, anon;
grant execute on function public.report_expiry(uuid, jsonb) to authenticated;

-- ================================================================ report_negative_stock
-- p_filters: branch_ids, warehouse_ids, item_id, category_id, limit. The (item, warehouse, batch) balances below zero in the caller's
-- warehouses (negative stock is allowed by default, PRD 03 D2; this is where it is watched). Result {rows:[{item_id, code, name_ar,
-- warehouse_code, batch_no, qty}] ordered by item code, warehouse code, batch number, truncated}. No cost key.
create or replace function public.report_negative_stock(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'neg');

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_rows, v_trunc
    from (
      select row_number() over (order by i.code, w.code, coalesce(b.batch_no, '')) as ord,
             jsonb_build_object('item_id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'warehouse_code', w.code, 'batch_no', b.batch_no,
                                'qty', sb.qty::numeric(20, 6)) as j
        from public.stock_balances sb
        join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
        left join public.batches b on b.company_id = sb.company_id and b.item_id = sb.item_id and b.id = sb.batch_id
       where sb.company_id = p_company_id and sb.warehouse_id = any (v_a.o_wh) and sb.qty < 0
         and (v_a.o_item is null or sb.item_id = v_a.o_item) and (v_a.o_cats is null or i.category_id = any (v_a.o_cats))
       order by i.code, w.code, coalesce(b.batch_no, '')
       limit v_a.o_limit + 1) x;

  return jsonb_build_object('rows', v_rows, 'truncated', v_trunc);
end $$;
revoke execute on function public.report_negative_stock(uuid, jsonb) from public, anon;
grant execute on function public.report_negative_stock(uuid, jsonb) to authenticated;

-- ================================================================ report_goods_in_transit
-- p_filters: branch_ids, warehouse_ids (a transfer whose source or destination warehouse is listed), limit. The SENT transfers (not yet
-- received or cancelled) whose source or destination branch is in the caller's scope, oldest first, with their lines in base quantity
-- and a by-item summary of the listed transfers. Quantities only (the value of what is on the road is report_stock_valuation's
-- in_transit_value); no company total is given. Result {transfers:[{id, number, source_warehouse_code, dest_warehouse_code, sent_at,
-- days_in_transit, lines:[{code, name_ar, batch_no, base_qty}]}], items:[{code, name_ar, qty}], truncated}.
create or replace function public.report_goods_in_transit(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_tr jsonb;
  v_trunc boolean;
  v_ids uuid[];
  v_items jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'tr');

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit,
         coalesce(array_agg(x.id order by x.ord) filter (where x.ord <= v_a.o_limit), '{}'::uuid[])
    into v_tr, v_trunc, v_ids
    from (
      select t.id, row_number() over (order by t.sent_at, t.id) as ord,
             jsonb_build_object('id', t.id, 'number', t.number, 'source_warehouse_code', sw.code, 'dest_warehouse_code', dw.code,
               'sent_at', t.sent_at, 'days_in_transit', v_a.o_today - (t.sent_at at time zone v_a.o_tz)::date,
               'lines', (select coalesce(jsonb_agg(jsonb_build_object('code', i.code, 'name_ar', i.name_ar, 'batch_no', b.batch_no,
                                                                      'base_qty', l.base_qty::numeric(20, 6)) order by l.line_no), '[]'::jsonb)
                           from public.stock_transfer_lines l
                           join public.items i on i.company_id = l.company_id and i.id = l.item_id
                           left join public.batches b on b.company_id = l.company_id and b.item_id = l.item_id and b.id = l.batch_id
                          where l.company_id = t.company_id and l.transfer_id = t.id)) as j
        from public.stock_transfers t
        join public.warehouses sw on sw.company_id = t.company_id and sw.id = t.source_warehouse_id
        join public.warehouses dw on dw.company_id = t.company_id and dw.id = t.dest_warehouse_id
       where t.company_id = p_company_id and t.status = 'sent'
         and (t.source_branch_id = any (v_a.o_branches) or t.dest_branch_id = any (v_a.o_branches))
         and (v_a.o_req_wh is null or cardinality(v_a.o_req_wh) = 0
              or t.source_warehouse_id = any (v_a.o_req_wh) or t.dest_warehouse_id = any (v_a.o_req_wh))
       order by t.sent_at, t.id
       limit v_a.o_limit + 1) x;

  select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'name_ar', s.name_ar, 'qty', s.q::numeric(20, 6)) order by s.code), '[]'::jsonb)
    into v_items
    from (select i.code, i.name_ar, sum(l.base_qty) as q
            from public.stock_transfer_lines l
            join public.items i on i.company_id = l.company_id and i.id = l.item_id
           where l.company_id = p_company_id and l.transfer_id = any (v_ids)
           group by i.id) s;

  return jsonb_build_object('transfers', v_tr, 'items', v_items, 'truncated', v_trunc);
end $$;
revoke execute on function public.report_goods_in_transit(uuid, jsonb) from public, anon;
grant execute on function public.report_goods_in_transit(uuid, jsonb) to authenticated;
