-- T003 Task 4: opening stock, the first public stock document built on the stock engine (PRD 03, TRD 03 §5).
-- New: table stock_openings (the document header), private.opening_stock_rows (the row checks both RPCs share), the RPCs
-- opening_stock_validate(p_company_id, p_rows) and opening_stock_apply(p_company_id, p_rows), the rate rule rpc:opening_stock_apply.
-- No earlier function is redefined. No onboarding change, nothing is created for existing companies: no BACKFILL block.
-- Decisions:
--  A. Payload: p_rows is the array of rows {warehouse_code, item_code, unit, qty, unit_cost, batch_no?, expiry_date?}, or the object
--     {request_id?, rows:[...]} (the T002 voucher/journal request_id pattern; other keys => {field:<key>, code:'unknown'}). 1..5000 rows.
--     warehouse_code: exact code of a normal, active warehouse (the transit warehouse => 'transit'); item_code: case-insensitive, a
--     stock, active item; unit: the name_ar (or name_en, case-insensitive) of one of the item's units; qty > 0, at most 6 decimals,
--     and qty x factor must fit 6 decimals; unit_cost >= 0 (explicit zero allowed), at most 6 decimals, per ROW unit. A batch-tracked
--     item needs batch_no (row error code BATCH_REQUIRED, field batch_no); an untracked item takes neither batch_no nor expiry_date.
--     An existing batch is used as it is (another expiry_date => conflict); an unknown batch_no is created with its expiry_date.
--  B. Who may enter opening stock: BOTH inventory.opening AND inventory.cost.view. Entering quantities with unit costs means typing
--     costs, and the journal entry (Dr inventory / Cr opening_balance) is a restricted entry (Task CC). By default every role that
--     holds inventory.opening (owner, accountant, external_accountant) holds inventory.cost.view too; the second test only bites an
--     accountant whose cost view the owner revoked (role_override_set): INSUFFICIENT_PERMISSION {permission:'inventory.cost.view'}.
--  C. Cost: each row is one engine receipt (move_type 'opening') with p_unit_cost_base = round(unit_cost / factor, 10); the document
--     posts EXACTLY the cost_amount the engine returns. Entry: ONE journal entry, source_type 'opening_stock' (NOT 'opening': the
--     opening-balances tools count, refuse a second and undo entries of source 'opening', and none of them may touch stock),
--     dated the first day of the current fiscal year (like opening_balances_apply; PERIOD_CLOSED when that period is closed), lines
--     per branch: Dr inventory / Cr opening_balance (by account key), so it balances per branch. All-zero costs => no entry.
--     Receipts into negative stock produce the engine's own stock_cost_diff entry; the document does not post it.
--  D. One opening per (warehouse, item, batch): a key that already has an 'opening' move is refused with row error already_opened,
--     and a key twice in the payload with duplicate_row. A balance that exists from other moves does not block (stock may have
--     gone negative before the opening was entered). Corrections are stock adjustments (Task 6).
--  E. Locks: the transaction advisory lock 'opening:<company>' (the one opening_balances_apply/undo and fiscal_year_close take) is
--     taken before anything is read or posted; then private.lock_items(all items, ascending), the batches, the engine moves
--     (item_costs, balances), and the journal entry last (period, sequence). The replay lookup runs after it, so two sessions with
--     the same request_id serialize and the second one replays.
--  F. request_id: a repeat in the company with the same rows by the same user returns {…, replayed:true} (no write, no audit, no
--     rate-limit hit); another user's => DUPLICATE {field:'request_id'}; other rows => VALIDATION_FAILED request_id/conflict. The
--     lookup comes after authorization and the shape checks and before the state-dependent checks (already_opened, period ...).
--     Without a request_id the already_opened rule keeps a double submit from posting twice.
--  G. Cost confidentiality: stock_openings holds no cost; its rows_hash (a hash of the rows, costs included, named *_hash so
--     audit_strip drops it) is readable only with BOTH permissions (policy). The RPC results carry `value` (a cost figure) only for
--     a caller with inventory.cost.view, which the permission test above makes every caller; per-move cost_base/cost_amount are
--     never returned. Errors carry no figure. The audit event names counts and ids only.
--  H. The document has no draft stage: apply validates and posts in one transaction, so there is no status to transition; the
--     advisory lock + the request_id unique index + already_opened make a double click safe.

-- ================================================================ stock_openings
create table public.stock_openings (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid not null references public.companies (id) on delete restrict,
  entry_date       date not null,
  row_count        int not null check (row_count between 1 and 5000),
  rows_hash        text not null check (rows_hash ~ '^[0-9a-f]{32}$'),
  journal_entry_id uuid,
  client_request_id uuid,
  created_at       timestamptz not null default now(),
  created_by       uuid,
  unique (company_id, id),
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create index stock_openings_entry_idx on public.stock_openings (company_id, journal_entry_id);
create unique index stock_openings_request_uq on public.stock_openings (company_id, client_request_id)
  where client_request_id is not null;

alter table public.stock_openings enable row level security;
alter table public.stock_openings force row level security;
revoke all on public.stock_openings from public, anon, authenticated;
grant select on public.stock_openings to authenticated;
create policy stock_openings_select on public.stock_openings for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.opening'))
         and (select private.has_permission(company_id, 'inventory.cost.view')));
create trigger audit_stock_openings after insert or update or delete on public.stock_openings
  for each row execute function private.audit_trigger();

-- 10 applications per hour per company (like import_*_apply and opening_balances_apply)
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values
  ('rpc:opening_stock_apply', 'company', 10, 3600);

-- ================================================================ private.opening_stock_rows
-- The row checks of validate and apply. p_rows is a non-empty array (the callers checked the shape). Returns
-- {errors:[{row, field, code}], rows:[resolved rows of the rows WITHOUT errors], branches:[uuid of every resolved warehouse],
--  value: sum of round(base_qty x unit_cost_base, 2) over the resolved rows, truncated: bool}. Stops collecting after 500 errors.
create or replace function private.opening_stock_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_out jsonb := '[]'::jsonb;
  v_branches uuid[] := '{}';
  v_value numeric := 0;
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_n0 int;
  v_wh public.warehouses%rowtype;
  v_wfound boolean;
  v_item public.items%rowtype;
  v_ifound boolean;
  v_unit uuid;
  v_factor numeric;
  v_txt text;
  v_qty numeric;
  v_cost numeric;
  v_base numeric;
  v_cbase numeric;
  v_bno text;
  v_exp date;
  v_expgiven boolean;
  v_bt public.batches%rowtype;
  v_btfound boolean;
  v_seen text[] := '{}';
  v_key text;
  v_amount numeric;
begin
  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    if jsonb_array_length(v_errors) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := jsonb_array_length(v_errors);
    v_wfound := false; v_ifound := false; v_unit := null; v_factor := null; v_qty := null; v_cost := null; v_base := null;
    v_cbase := null; v_bno := null; v_exp := null; v_expgiven := false; v_btfound := false;

    if jsonb_typeof(v_row) <> 'object' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid');
      continue;
    end if;

    -- ---------------------------------------------------------------- warehouse
    if jsonb_typeof(v_row -> 'warehouse_code') in ('string', 'number') and btrim(v_row ->> 'warehouse_code') <> '' then
      select * into v_wh from public.warehouses w where w.company_id = p_company and w.code = btrim(v_row ->> 'warehouse_code');
      v_wfound := found;
      if not v_wfound then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'not_found');
      else
        v_branches := v_branches || v_wh.branch_id;
        if v_wh.kind = 'transit' then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'transit');
        elsif not v_wh.is_active then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'inactive');
        end if;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'warehouse_code'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'required');
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'invalid');
    end if;

    -- ---------------------------------------------------------------- item
    if jsonb_typeof(v_row -> 'item_code') in ('string', 'number') and btrim(v_row ->> 'item_code') <> '' then
      select * into v_item from public.items i where i.company_id = p_company and lower(i.code) = lower(btrim(v_row ->> 'item_code'));
      v_ifound := found;
      if not v_ifound then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'not_found');
      elsif v_item.kind <> 'stock' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'not_stock');
        v_ifound := false;
      elsif not v_item.is_active then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'inactive');
        v_ifound := false;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'item_code'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'required');
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'invalid');
    end if;

    -- ---------------------------------------------------------------- unit (one of the item's units)
    if jsonb_typeof(v_row -> 'unit') = 'string' and btrim(v_row ->> 'unit') <> '' then
      if v_ifound then
        select iu.unit_id, iu.factor into v_unit, v_factor
          from public.item_units iu join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
         where iu.company_id = p_company and iu.item_id = v_item.id
           and (u.name_ar = btrim(v_row ->> 'unit') or lower(u.name_en) = lower(btrim(v_row ->> 'unit')))
         order by (u.name_ar = btrim(v_row ->> 'unit')) desc limit 1;
        if v_unit is null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'not_found');
        end if;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'unit'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'required');
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'invalid');
    end if;

    -- ---------------------------------------------------------------- batch and expiry
    if v_ifound then
      if coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') <> 'null' then
        if jsonb_typeof(v_row -> 'batch_no') in ('string', 'number') and btrim(v_row ->> 'batch_no') <> ''
           and char_length(btrim(v_row ->> 'batch_no')) <= 60 then
          v_bno := btrim(v_row ->> 'batch_no');
        else
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'invalid');
        end if;
      end if;
      v_expgiven := coalesce(jsonb_typeof(v_row -> 'expiry_date'), 'null') <> 'null';
      if v_expgiven then
        if jsonb_typeof(v_row -> 'expiry_date') = 'string' and (v_row ->> 'expiry_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          begin
            v_exp := (v_row ->> 'expiry_date')::date;
          exception when others then
            v_exp := null;
          end;
        end if;
        if v_exp is null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'invalid');
        end if;
      end if;
      if not v_item.track_batches then
        if coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') <> 'null' then
          -- replace a possible 'invalid' report of the same field by the structural one
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'not_tracked');
        end if;
        if v_expgiven and v_exp is not null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'not_tracked');
        end if;
      elsif v_bno is null and coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'BATCH_REQUIRED');
      elsif v_bno is not null then
        select * into v_bt from public.batches b where b.company_id = p_company and b.item_id = v_item.id and b.batch_no = v_bno;
        v_btfound := found;
        if v_btfound and v_expgiven and v_exp is not null and v_bt.expiry_date is distinct from v_exp then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'conflict');
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- quantity and cost
    v_txt := case when jsonb_typeof(v_row -> 'qty') in ('number', 'string') then v_row ->> 'qty' end;
    if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
      v_qty := v_txt::numeric;
      if v_factor is not null then
        v_base := v_qty * v_factor;
        if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'qty', 'code', 'invalid');
          v_base := null;
        end if;
      end if;
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'qty', 'code', 'invalid');
    end if;
    v_txt := case when jsonb_typeof(v_row -> 'unit_cost') in ('number', 'string') then v_row ->> 'unit_cost' end;
    if coalesce(jsonb_typeof(v_row -> 'unit_cost'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'required');
    elsif v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' then
      v_cost := v_txt::numeric;
      if v_factor is not null then
        v_cbase := round(v_cost / v_factor, 10);
        if v_base is not null and round(v_base * v_cbase, 2) >= 1000000000000000 then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'overflow');
          v_cbase := null;
        end if;
      end if;
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'invalid');
    end if;

    -- ---------------------------------------------------------------- the key: once per payload, once ever
    if v_wfound and v_ifound and jsonb_array_length(v_errors) = v_n0 then
      v_key := v_wh.id::text || ':' || v_item.id::text || ':' || coalesce(v_bno, '');
      if v_key = any (v_seen) then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'duplicate_row');
      else
        v_seen := v_seen || v_key;
        if exists (select 1 from public.stock_moves m
                    where m.company_id = p_company and m.warehouse_id = v_wh.id and m.item_id = v_item.id
                      and m.move_type = 'opening' and m.batch_id is not distinct from v_bt.id and (v_btfound or not v_item.track_batches)) then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'item', 'code', 'already_opened');
        end if;
      end if;
    end if;

    if jsonb_array_length(v_errors) = v_n0 then
      v_amount := round(v_base * v_cbase, 2);
      v_value := v_value + v_amount;
      v_out := v_out || jsonb_build_object('row', v_i, 'warehouse_id', v_wh.id, 'branch_id', v_wh.branch_id, 'item_id', v_item.id,
                 'batch_no', v_bno, 'expiry_date', v_exp, 'batch_id', case when v_btfound then v_bt.id end,
                 'base_qty', v_base, 'unit_cost_base', v_cbase);
    end if;
  end loop;

  return jsonb_build_object('errors', v_errors, 'rows', v_out, 'branches', to_jsonb(v_branches), 'value', v_value, 'truncated', v_trunc);
end $$;
revoke execute on function private.opening_stock_rows(uuid, jsonb) from public, anon, authenticated;

-- ================================================================ opening_stock_validate
-- Same checks as apply, writes nothing. Row problems come back as {valid:false, errors:[{row, field, code}]}; a bad payload shape,
-- a missing permission or a branch out of scope raise. Result {valid, errors, rows, items, value, entry_date, fiscal_year_pending,
-- warnings, truncated}; value only for a caller with inventory.cost.view (every caller, see B).
create or replace function public.opening_stock_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rows jsonb;
  v_res jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_bid uuid;
  v_tz text;
  v_today date;
  v_date date;
  v_pending boolean := false;
  v_items int;
begin
  perform private.authorize(p_company_id, 'inventory.opening', null, false);
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;

  -- shape
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id') then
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
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > 5000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', 5000)))::text;
  end if;

  v_res := private.opening_stock_rows(p_company_id, v_rows);
  for v_bid in select distinct (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'inventory.opening', v_bid, false);
  end loop;
  v_errors := v_res -> 'errors';

  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_today := (now() at time zone v_tz)::date;
  select f.start_date into v_date from public.fiscal_years f
   where f.company_id = p_company_id and f.start_date <= v_today and f.end_date >= v_today;
  if v_date is null then
    if exists (select 1 from public.fiscal_years f where f.company_id = p_company_id
               having max(f.end_date) = make_date(extract(year from v_today)::int - 1, 12, 31)) then
      v_pending := true;
      v_date := make_date(extract(year from v_today)::int, 1, 1);
    else
      v_errors := v_errors || jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period');
    end if;
  end if;

  select count(distinct r ->> 'item_id')::int into v_items from jsonb_array_elements(v_res -> 'rows') r;
  return jsonb_build_object('valid', jsonb_array_length(v_errors) = 0, 'errors', v_errors,
    'rows', jsonb_array_length(v_rows), 'items', v_items, 'value', (v_res ->> 'value')::numeric,
    'entry_date', v_date, 'fiscal_year_pending', v_pending, 'warnings', '[]'::jsonb,
    'truncated', (v_res ->> 'truncated')::boolean);
end $$;
revoke execute on function public.opening_stock_validate(uuid, jsonb) from public, anon;
grant execute on function public.opening_stock_validate(uuid, jsonb) to authenticated;

-- ================================================================ opening_stock_apply
-- Result {id, entry_id (null when every cost is 0), entry_date, rows, items, value, warnings} (+ replayed: true on a repeat).
create or replace function public.opening_stock_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rows jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_k text;
  v_md5 text;
  v_prev public.stock_openings%rowtype;
  v_res jsonb;
  v_bid uuid;
  v_tz text;
  v_fy uuid;
  v_date date;
  v_at timestamptz;
  v_doc uuid := gen_random_uuid();
  v_row jsonb;
  v_bn jsonb;
  v_bt uuid;
  v_move jsonb;
  v_amt numeric;
  v_bt_tot jsonb := '{}'::jsonb;     -- branch id -> sum of cost_amount
  v_value numeric := 0;
  v_warn jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_entry uuid;
  v_first uuid;
  v_items uuid[];
  v_cv boolean;
  v_w jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.opening');
  v_cv := private.has_permission(p_company_id, 'inventory.cost.view');
  if not v_cv then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id') then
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
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > 5000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', 5000)))::text;
  end if;
  v_md5 := md5(v_rows::text);   -- jsonb text is canonical

  -- ---------------------------------------------------------------- the opening lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));
  if v_req is not null then
    select * into v_prev from public.stock_openings o where o.company_id = p_company_id and o.client_request_id = v_req;
    if found then
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 or v_prev.row_count <> jsonb_array_length(v_rows) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      for v_bid in select distinct m.branch_id from public.stock_moves m
                    where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_prev.id loop
        perform private.authorize(p_company_id, 'inventory.opening', v_bid);
      end loop;
      return jsonb_build_object('id', v_prev.id, 'entry_id', v_prev.journal_entry_id, 'entry_date', v_prev.entry_date,
        'rows', v_prev.row_count,
        'items', (select count(distinct m.item_id) from public.stock_moves m
                   where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_prev.id),
        'value', (select coalesce(sum(c.cost_amount), 0) from public.stock_moves m
                    join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
                   where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_prev.id),
        'warnings', '[]'::jsonb, 'replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':opening_stock_apply', 10, 3600);

  -- ---------------------------------------------------------------- the rows
  v_res := private.opening_stock_rows(p_company_id, v_rows);
  for v_bid in select distinct (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'inventory.opening', v_bid);
  end loop;
  if jsonb_array_length(v_res -> 'errors') > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_res -> 'errors')::text;
  end if;

  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_fy := private.ensure_fiscal_year(p_company_id, (now() at time zone v_tz)::date);
  if v_fy is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period')))::text;
  end if;
  select f.start_date into v_date from public.fiscal_years f where f.company_id = p_company_id and f.id = v_fy;
  v_at := v_date::timestamp at time zone v_tz;

  -- ---------------------------------------------------------------- items (ascending), batches, moves
  select array_agg(distinct (r ->> 'item_id')::uuid) into v_items from jsonb_array_elements(v_res -> 'rows') r;
  perform private.lock_items(v_items);

  for v_row in select e from jsonb_array_elements(v_res -> 'rows') e order by (e ->> 'row')::int loop
    v_bt := (v_row ->> 'batch_id')::uuid;
    if v_bt is null and v_row ->> 'batch_no' is not null then
      insert into public.batches (company_id, item_id, batch_no, expiry_date, created_by, updated_by)
      values (p_company_id, (v_row ->> 'item_id')::uuid, v_row ->> 'batch_no', (v_row ->> 'expiry_date')::date, auth.uid(), auth.uid())
      on conflict (company_id, item_id, batch_no) do nothing;
      select b.id into v_bt from public.batches b
       where b.company_id = p_company_id and b.item_id = (v_row ->> 'item_id')::uuid and b.batch_no = v_row ->> 'batch_no';
    end if;
    v_move := private.apply_stock_move(p_company_id, (v_row ->> 'branch_id')::uuid, (v_row ->> 'warehouse_id')::uuid,
                (v_row ->> 'item_id')::uuid, v_bt, (v_row ->> 'base_qty')::numeric, (v_row ->> 'unit_cost_base')::numeric,
                'opening', 'opening_stock', v_doc, null, v_at, null);
    v_amt := (v_move ->> 'cost_amount')::numeric;
    v_value := v_value + v_amt;
    v_bt_tot := jsonb_set(v_bt_tot, array[v_row ->> 'branch_id'],
                  to_jsonb(coalesce((v_bt_tot ->> (v_row ->> 'branch_id'))::numeric, 0) + v_amt));
    for v_w in select w from jsonb_array_elements(v_move -> 'warnings') w loop
      v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'row', (v_row ->> 'row')::int, 'detail', v_w -> 'detail');
    end loop;
  end loop;

  -- ---------------------------------------------------------------- the one entry: Dr inventory / Cr opening_balance per branch
  for v_bn in select jsonb_build_object('b', k, 'a', v) from jsonb_each(v_bt_tot) t(k, v) order by k loop
    if (v_bn ->> 'a')::numeric > 0 then
      v_first := coalesce(v_first, (v_bn ->> 'b')::uuid);
      v_lines := v_lines || jsonb_build_array(
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_bn ->> 'b', 'debit', (v_bn ->> 'a')::numeric),
        jsonb_build_object('account_key', 'opening_balance', 'branch_id', v_bn ->> 'b', 'credit', (v_bn ->> 'a')::numeric));
    end if;
  end loop;
  if jsonb_array_length(v_lines) > 0 then
    v_entry := private.post_journal(p_company_id, v_first, v_date, 'opening_stock', v_doc, 'المخزون الافتتاحي', v_lines);
  end if;

  insert into public.stock_openings (id, company_id, entry_date, row_count, rows_hash, journal_entry_id, client_request_id, created_by)
  values (v_doc, p_company_id, v_date, jsonb_array_length(v_rows), v_md5, v_entry, v_req, auth.uid());
  perform private.audit_event(p_company_id, 'opening_stock_apply', 'stock_openings', v_doc, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'items', cardinality(v_items), 'entry_id', v_entry, 'entry_date', v_date));

  return jsonb_build_object('id', v_doc, 'entry_id', v_entry, 'entry_date', v_date, 'rows', jsonb_array_length(v_rows),
                            'items', cardinality(v_items), 'value', v_value, 'warnings', v_warn);
end $$;
revoke execute on function public.opening_stock_apply(uuid, jsonb) from public, anon;
grant execute on function public.opening_stock_apply(uuid, jsonb) to authenticated;
