-- T003 Task 4: opening stock, the first public stock document built on the stock engine (PRD 03, TRD 03 §5).
-- New: table stock_openings (the document header), private.opening_stock_rows (the row checks both RPCs share), the RPCs
-- opening_stock_validate(p_company_id, p_rows) and opening_stock_apply(p_company_id, p_rows), the rate rule rpc:opening_stock_apply.
-- No earlier function is redefined. No onboarding change, nothing is created for existing companies: no BACKFILL block.
-- Decisions:
--  A. Payload: p_rows is the array of rows {warehouse_code, item_code, unit, qty, unit_cost, batch_no?, expiry_date?}, or the object
--     {request_id?, rows:[...]} (the T002 voucher/journal request_id pattern; other keys => {field:<key>, code:'unknown'}). 1..1000 rows (fix round 2, R29: 2000 rows took 8.2 s on CI-class hardware, which is the default 8 s limit of the authenticated role; 1000 rows take about 4 s there, so the cap stays safe even where the function's own setting is not applied).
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
--  I. (fix round 1) Correction path: opening_stock_undo(p_company_id, p_opening_id, p_reason), owner only (like opening_balances_undo),
--     rate-limited (rpc:opening_stock_undo, 10/h per company), under the same 'opening:<company>' lock, then the document row. The
--     transition posted -> undone is conditional on the status (a second call: DOCUMENT_NOT_DRAFT {status}). Allowed only while
--     nothing moved after the document: no stock move of any of its items (any warehouse, any batch) is newer than the document's
--     last move, the opening made no stock_cost_diff entry, and each item's quantity before the opening was not negative; else
--     VALIDATION_FAILED {field:'opening_id', code:'not_reversible', reason, item_id} (first item by id; no cost figure). The stock is
--     reversed move by move with move_type 'opening_reversal' (a new issue-only type: none of sale / purchase_return / transfer_out /
--     write_off means "undo a receipt") using the engine's exact issue (p_cost_amount = the original cost_amount, the same quantity),
--     so value and quantity return exactly, and the average and the last cost are RESTORED to what the item had before each
--     opening move (the engine records them on the move's cost row and puts them back; R29, so the typo cost of an undone opening
--     into empty stock is gone and the next cost-less receipt is ZERO_COST again). Each reversal names the move it undoes
--     (source_line_id); the reversals run newest move first. The later-move rule (R29) ignores every move of documents that are
--     already undone and every opening_reversal move: documents that share an item are undone newest first, and an undone
--     document never blocks an older one; a real move (sale, transfer, count, receipt) still blocks. The entry is reversed with private.reverse_journal
--     (unchanged: it refuses only year_close and, without its flag, opening; journal_reverse still refuses every non-manual entry),
--     dated the document's entry date, and so are the reversal moves (R30, as opening_balances_undo reverses on the original dates), so
--     inventory and opening_balance net to zero for the document in its own year; PERIOD_CLOSED when that period is closed, nothing
--     written. The later-move rule keeps using creation order (created_at), not dates. O12: refused when the fiscal year of the
--     document's entry date is closed (VALIDATION_FAILED period/year_closed, the code the period-reopen RPC already uses), checked
--     under the opening lock. Speed (P1, fix rounds 3 and 4): no query of the undo or re-open path reads the company's stock history:
--     the later-move probe reads per item only the moves created after the document (stock_moves_item_created_idx), the engine's
--     'reversed already?' probe uses the partial unique index stock_moves_reversal_line_uidx, the newest-opening probe and
--     already_opened read the item's opening moves (stock_moves_opening_item_idx), the batch probes carry the item, and the
--     document's own moves come from stock_moves_source_idx (timings in the report). The undo
--     rate limit (10 per hour per company) bounds how many stacked files can be undone in a row. The document stays as history (status 'undone'); already_opened
--     ignores undone documents; batches the document created stay.
--  J. Speed: the row checker is linear (arrays, no per-row jsonb rebuilds; duplicates and already_opened are one set-based pass
--     after the loop). Each RPC carries `set statement_timeout = '15s'`. That setting takes effect ONLY through PostgREST, which hoists a
--     function's settings into the request transaction (as for the report RPCs); PostgreSQL itself arms the statement timer before
--     the function's SET applies, so a direct connection is bound by its role's 8 s. That is why the cap is 1000, not more.
--     Expiry correction (R29): a re-opened batch whose every move belongs to undone documents (their openings and reversals) takes
--     the new row's expiry date (audited by the batches trigger); any other existing batch with a different date: expiry_date/conflict.
--     Cap: see v_max in the RPCs. Rows are checked after the items are locked (apply), so kind / active / batch tracking / unit factor cannot
--     change under the check.
--  H. The document has no draft stage: apply validates and posts in one transaction, so there is no status to transition; the
--     advisory lock + the request_id unique index + already_opened make a double click safe. (Undo adds the 'undone' status.)

-- ================================================================ stock_openings
create table public.stock_openings (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  status            text not null default 'posted' check (status in ('posted', 'undone')),
  entry_date        date not null,
  row_count         int not null check (row_count between 1 and 1000),
  rows_hash         text not null check (rows_hash ~ '^[0-9a-f]{32}$'),
  branch_ids        uuid[] not null check (cardinality(branch_ids) >= 1),   -- the branches of the document's warehouses (read scope)
  journal_entry_id  uuid,
  client_request_id uuid,
  created_at        timestamptz not null default clock_timestamp(),
  created_by        uuid,
  undone_at         timestamptz,
  undone_by         uuid,
  undone_reason     text check (undone_reason is null or char_length(undone_reason) <= 400),
  undo_entry_id     uuid,
  unique (company_id, id),
  check ((status = 'undone') = (undone_at is not null)),
  check ((status = 'undone') or (undone_by is null and undone_reason is null and undo_entry_id is null)),
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, undo_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create index stock_openings_entry_idx on public.stock_openings (company_id, journal_entry_id);
create index stock_openings_undo_entry_idx on public.stock_openings (company_id, undo_entry_id);
create unique index stock_openings_request_uq on public.stock_openings (company_id, client_request_id)
  where client_request_id is not null;

alter table public.stock_openings enable row level security;
alter table public.stock_openings force row level security;
revoke all on public.stock_openings from public, anon, authenticated;
grant select on public.stock_openings to authenticated;
-- both permissions, and access to EVERY branch the document touches (a member limited to some branches does not read a document
-- that also holds other branches' warehouses)
create policy stock_openings_select on public.stock_openings for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.opening'))
         and (select private.has_permission(company_id, 'inventory.cost.view'))
         and not exists (select 1 from unnest(branch_ids) b where not (select private.can_access_branch(stock_openings.company_id, b))));
create trigger audit_stock_openings after insert or update or delete on public.stock_openings
  for each row execute function private.audit_trigger();

-- 10 applications and 10 undos per hour per company (like import_*_apply and opening_balances_apply / undo)
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values
  ('rpc:opening_stock_apply', 'company', 10, 3600),
  ('rpc:opening_stock_undo', 'company', 10, 3600);

-- ================================================================ private.opening_stock_rows
-- The row checks of validate and apply (linear: arrays, indexed lookups, one set-based pass for duplicates and already_opened).
-- p_rows is a non-empty array (the callers checked the shape). Returns
-- {errors:[{row, field, code}] ordered by row, rows:[resolved rows of the rows WITHOUT errors], branches:[uuid of every resolved
--  warehouse], value: sum of round(base_qty x unit_cost_base, 2) over the resolved rows, truncated: bool}. Stops after 500 errors.
create or replace function private.opening_stock_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errs jsonb[] := '{}';
  v_outs jsonb[] := '{}';
  v_post jsonb[] := '{}';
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
  v_cnt int;
  v_txt text;
  v_qty numeric;
  v_cost numeric;
  v_base numeric;
  v_cbase numeric;
  v_bno text;
  v_exp date;
  v_bt public.batches%rowtype;
  v_btfound boolean;
  v_fixexp boolean;
  v_amount numeric;
  v_all jsonb;
begin
  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    -- every per-row variable starts empty: nothing of an earlier row may leak into this one (fix round 1, I1)
    v_wh := null; v_wfound := false; v_item := null; v_ifound := false; v_unit := null; v_factor := null; v_txt := null;
    v_qty := null; v_cost := null; v_base := null; v_cbase := null; v_bno := null; v_exp := null; v_bt := null; v_btfound := false;
    v_fixexp := false; v_amount := null;

    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;

    -- ---------------------------------------------------------------- warehouse
    if jsonb_typeof(v_row -> 'warehouse_code') in ('string', 'number') and btrim(v_row ->> 'warehouse_code') <> '' then
      select * into v_wh from public.warehouses w where w.company_id = p_company and w.code = btrim(v_row ->> 'warehouse_code');
      v_wfound := found;
      if not v_wfound then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'not_found'));
      else
        v_branches := array_append(v_branches, v_wh.branch_id);
        if v_wh.kind = 'transit' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'transit'));
        elsif not v_wh.is_active then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'inactive'));
        end if;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'warehouse_code'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'required'));
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'invalid'));
    end if;

    -- ---------------------------------------------------------------- item
    if jsonb_typeof(v_row -> 'item_code') in ('string', 'number') and btrim(v_row ->> 'item_code') <> '' then
      select * into v_item from public.items i where i.company_id = p_company and lower(i.code) = lower(btrim(v_row ->> 'item_code'));
      v_ifound := found;
      if not v_ifound then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'not_found'));
      elsif v_item.kind <> 'stock' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'not_stock'));
        v_ifound := false;
      elsif not v_item.is_active then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'inactive'));
        v_ifound := false;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'item_code'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'required'));
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'invalid'));
    end if;

    -- ---------------------------------------------------------------- unit (one of the item's units; name_ar first, else name_en)
    if jsonb_typeof(v_row -> 'unit') = 'string' and btrim(v_row ->> 'unit') <> '' then
      if v_ifound then
        select iu.unit_id, iu.factor into v_unit, v_factor
          from public.item_units iu join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
         where iu.company_id = p_company and iu.item_id = v_item.id and u.name_ar = btrim(v_row ->> 'unit');
        if v_unit is null then
          select count(*)::int, (array_agg(iu.unit_id))[1], (array_agg(iu.factor))[1] into v_cnt, v_unit, v_factor
            from public.item_units iu join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
           where iu.company_id = p_company and iu.item_id = v_item.id and lower(u.name_en) = lower(btrim(v_row ->> 'unit'));
          if v_cnt > 1 then
            v_unit := null; v_factor := null;
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'ambiguous'));
          elsif v_cnt = 0 then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'not_found'));
          end if;
        end if;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'unit'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'required'));
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'invalid'));
    end if;

    -- ---------------------------------------------------------------- batch and expiry
    if v_ifound then
      if not v_item.track_batches then
        if coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') <> 'null' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'not_tracked'));
        end if;
        if coalesce(jsonb_typeof(v_row -> 'expiry_date'), 'null') <> 'null' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'not_tracked'));
        end if;
      else
        if coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') = 'null' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'BATCH_REQUIRED'));
        elsif jsonb_typeof(v_row -> 'batch_no') in ('string', 'number') and btrim(v_row ->> 'batch_no') <> ''
              and char_length(btrim(v_row ->> 'batch_no')) <= 60 then
          v_bno := btrim(v_row ->> 'batch_no');
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'invalid'));
        end if;
        if coalesce(jsonb_typeof(v_row -> 'expiry_date'), 'null') <> 'null' then
          if jsonb_typeof(v_row -> 'expiry_date') = 'string' and (v_row ->> 'expiry_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
            begin
              v_exp := (v_row ->> 'expiry_date')::date;
            exception when others then
              v_exp := null;
            end;
          end if;
          if v_exp is null then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'invalid'));
          end if;
        end if;
        if v_bno is not null then
          select * into v_bt from public.batches b where b.company_id = p_company and b.item_id = v_item.id and b.batch_no = v_bno;
          v_btfound := found;
          if v_btfound and v_exp is not null and v_bt.expiry_date is distinct from v_exp then
            -- a batch only the undone documents touched (their openings and reversals) takes the corrected date (R29)
            if exists (select 1 from public.stock_moves m where m.company_id = p_company and m.item_id = v_item.id and m.batch_id = v_bt.id)
               and not exists (select 1 from public.stock_moves m
                                where m.company_id = p_company and m.item_id = v_item.id and m.batch_id = v_bt.id
                                  and not (m.source_type in ('opening_stock', 'opening_stock_undo')
                                           and exists (select 1 from public.stock_openings o
                                                        where o.company_id = p_company and o.id = m.source_id and o.status = 'undone'))) then
              v_fixexp := true;
            else
              v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'conflict'));
            end if;
          end if;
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
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'qty', 'code', 'invalid'));
          v_base := null;
        end if;
      end if;
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'qty', 'code', 'invalid'));
    end if;
    v_txt := case when jsonb_typeof(v_row -> 'unit_cost') in ('number', 'string') then v_row ->> 'unit_cost' end;
    if coalesce(jsonb_typeof(v_row -> 'unit_cost'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'required'));
    elsif v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' then
      v_cost := v_txt::numeric;
      if v_factor is not null then
        v_cbase := round(v_cost / v_factor, 10);
        if v_base is not null and round(v_base * v_cbase, 2) >= 1000000000000000 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'overflow'));
          v_cbase := null;
        end if;
      end if;
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'invalid'));
    end if;

    if cardinality(v_errs) = v_n0 then
      v_amount := round(v_base * v_cbase, 2);
      v_value := v_value + v_amount;
      v_outs := array_append(v_outs, jsonb_build_object('row', v_i, 'warehouse_id', v_wh.id, 'branch_id', v_wh.branch_id,
                 'item_id', v_item.id, 'track', v_item.track_batches, 'batch_no', v_bno, 'expiry_date', v_exp,
                 'batch_id', case when v_btfound then v_bt.id end, 'fix_expiry', v_fixexp, 'base_qty', v_base, 'unit_cost_base', v_cbase));
    end if;
  end loop;

  -- ---------------------------------------------------------------- the key: once per payload, once ever (documents that are not undone)
  select coalesce(array_agg(jsonb_build_object('row', x.rw, 'field', 'item', 'code', x.code) order by x.rw), '{}') into v_post
    from (select o.rw,
                 case when o.rn > 1 then 'duplicate_row'
                      when exists (select 1 from public.stock_moves m
                                    where m.company_id = p_company and m.warehouse_id = o.wh and m.item_id = o.it
                                      and m.move_type = 'opening' and (o.bt is not null or not o.track)
                                      and m.batch_id is not distinct from o.bt
                                      and exists (select 1 from public.stock_openings d
                                                   where d.company_id = m.company_id and d.id = m.source_id and d.status = 'posted'))
                      then 'already_opened' end as code
            from (select (e ->> 'row')::int as rw, (e ->> 'warehouse_id')::uuid as wh, (e ->> 'item_id')::uuid as it,
                         (e ->> 'batch_id')::uuid as bt, (e ->> 'track')::boolean as track,
                         row_number() over (partition by e ->> 'warehouse_id', e ->> 'item_id', coalesce(e ->> 'batch_no', '')
                                            order by (e ->> 'row')::int) as rn
                    from unnest(v_outs) e) o) x
   where x.code is not null;

  -- one batch, one expiry date per payload: a later row with another date than the first dated row of the same (item, batch_no) conflicts
  -- (no silent last-row-wins, for new batches and corrected ones alike). For a NEW batch an undated row takes part too (fix round 4,
  -- m-1): its rows must agree, undated included, in any order, so the batch is never created without a date another row declares.
  v_post := v_post || coalesce((
    select array_agg(jsonb_build_object('row', y.rw, 'field', 'expiry_date', 'code', 'conflict') order by y.rw)
      from (select o.rw, o.ex, first_value(o.ex) over (partition by o.it, o.bno order by o.rw) as fe
              from (select (e ->> 'row')::int as rw, (e ->> 'item_id')::uuid as it, e ->> 'batch_no' as bno, (e ->> 'expiry_date')::date as ex
                      from unnest(v_outs) e
                     where e ->> 'batch_no' is not null and (e ->> 'expiry_date' is not null or e ->> 'batch_id' is null)) o) y
     where y.ex is distinct from y.fe), '{}');

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.n), '[]'::jsonb) into v_all
    from unnest(v_errs || v_post) with ordinality t(e, n);

  return jsonb_build_object('errors', v_all, 'rows', to_jsonb(v_outs), 'branches', to_jsonb(v_branches), 'value', v_value,
                            'truncated', v_trunc);
end $$;
revoke execute on function private.opening_stock_rows(uuid, jsonb) from public, anon, authenticated;

-- ================================================================ opening_stock_validate
-- Same checks as apply, writes nothing. Row problems come back as {valid:false, errors:[{row, field, code}]}; a bad payload shape,
-- a missing permission or a branch out of scope raise. Result {valid, errors, rows, items, value, entry_date, fiscal_year_pending,
-- warnings, truncated}; a closed period of the opening date is an error {field:'entry_date', code:'period_closed'}. value only for a
-- caller with inventory.cost.view (every caller, see B).
create or replace function public.opening_stock_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_max constant int := 1000;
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
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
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
  if v_date is not null and exists (select 1 from public.fiscal_periods p
                                     where p.company_id = p_company_id and p.start_date <= v_date and p.end_date >= v_date
                                       and p.status = 'closed') then
    v_errors := v_errors || jsonb_build_object('field', 'entry_date', 'code', 'period_closed');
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
-- Result {id, status, entry_id (null when every cost is 0), entry_date, rows, items, value, warnings} (+ replayed: true on a repeat).
create or replace function public.opening_stock_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_max constant int := 1000;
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
  v_bt uuid;
  v_move jsonb;
  v_amt numeric;
  v_fixed int := 0;                  -- batches whose expiry date was corrected (re-open after an undo)
  v_bt_tot jsonb := '{}'::jsonb;     -- branch id -> sum of cost_amount
  v_value numeric := 0;
  v_warn jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_entry uuid;
  v_first uuid;
  v_items uuid[];
  v_pre uuid[];
  v_br uuid[];
  v_w jsonb;
  v_bn record;
begin
  perform private.authorize(p_company_id, 'inventory.opening');
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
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
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
  end if;
  v_md5 := md5(v_rows::text);   -- jsonb text is canonical

  -- ---------------------------------------------------------------- the opening lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));
  if v_req is not null then
    select * into v_prev from public.stock_openings o where o.company_id = p_company_id and o.client_request_id = v_req;
    if found then
      -- the caller's scope over the stored document first (as T002-D), then the other user's / other rows' answers
      for v_bid in select distinct b from unnest(v_prev.branch_ids) b loop
        perform private.authorize(p_company_id, 'inventory.opening', v_bid);
      end loop;
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 or v_prev.row_count <> jsonb_array_length(v_rows) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_prev.id, 'status', v_prev.status, 'entry_id', v_prev.journal_entry_id,
        'entry_date', v_prev.entry_date, 'rows', v_prev.row_count,
        'items', (select count(distinct m.item_id) from public.stock_moves m
                   where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_prev.id
                     and m.move_type = 'opening'),
        'value', (select coalesce(sum(c.cost_amount), 0) from public.stock_moves m
                    join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
                   where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_prev.id
                     and m.move_type = 'opening'),
        'warnings', '[]'::jsonb, 'replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':opening_stock_apply', 10, 3600);

  -- ---------------------------------------------------------------- the items named by the rows are locked BEFORE the rows are checked
  select array_agg(i.id) into v_pre from public.items i
   where i.company_id = p_company_id
     and lower(i.code) in (select lower(btrim(r ->> 'item_code')) from jsonb_array_elements(v_rows) r
                            where jsonb_typeof(r -> 'item_code') in ('string', 'number'));
  perform private.lock_items(v_pre);

  -- ---------------------------------------------------------------- the rows
  v_res := private.opening_stock_rows(p_company_id, v_rows);
  select array_agg(distinct (e #>> '{}')::uuid) into v_br from jsonb_array_elements(v_res -> 'branches') e;
  for v_bid in select unnest(v_br) loop
    perform private.authorize(p_company_id, 'inventory.opening', v_bid);
  end loop;
  if jsonb_array_length(v_res -> 'errors') > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_res -> 'errors', 'truncated', (v_res ->> 'truncated')::boolean)::text;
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

  -- ---------------------------------------------------------------- batches, moves
  select array_agg(distinct (r ->> 'item_id')::uuid) into v_items from jsonb_array_elements(v_res -> 'rows') r;
  select count(distinct r ->> 'batch_id')::int into v_fixed from jsonb_array_elements(v_res -> 'rows') r where (r ->> 'fix_expiry')::boolean;

  for v_row in select e from jsonb_array_elements(v_res -> 'rows') e order by (e ->> 'row')::int loop
    v_bt := (v_row ->> 'batch_id')::uuid;
    if v_bt is not null and (v_row ->> 'fix_expiry')::boolean then
      update public.batches b set expiry_date = (v_row ->> 'expiry_date')::date, updated_by = auth.uid()
       where b.company_id = p_company_id and b.id = v_bt and b.expiry_date is distinct from (v_row ->> 'expiry_date')::date;
    end if;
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

  -- ---------------------------------------------------------------- the period (also for a document without an entry), then the one entry
  perform private.assert_period_open(p_company_id, v_date);
  for v_bn in select k as b, (v::text)::numeric as a from jsonb_each(v_bt_tot) t(k, v) order by k loop
    if v_bn.a > 0 then
      v_first := coalesce(v_first, v_bn.b::uuid);
      v_lines := v_lines || jsonb_build_array(
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_bn.b, 'debit', v_bn.a),
        jsonb_build_object('account_key', 'opening_balance', 'branch_id', v_bn.b, 'credit', v_bn.a));
    end if;
  end loop;
  if jsonb_array_length(v_lines) > 0 then
    v_entry := private.post_journal(p_company_id, v_first, v_date, 'opening_stock', v_doc, 'المخزون الافتتاحي', v_lines);
  end if;

  insert into public.stock_openings (id, company_id, entry_date, row_count, rows_hash, branch_ids, journal_entry_id,
                                     client_request_id, created_by)
  values (v_doc, p_company_id, v_date, jsonb_array_length(v_rows), v_md5, v_br, v_entry, v_req, auth.uid());
  perform private.audit_event(p_company_id, 'opening_stock_apply', 'stock_openings', v_doc, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'items', cardinality(v_items), 'entry_id', v_entry, 'entry_date', v_date,
                       'expiry_corrected', v_fixed));

  return jsonb_build_object('id', v_doc, 'status', 'posted', 'entry_id', v_entry, 'entry_date', v_date,
                            'rows', jsonb_array_length(v_rows), 'items', cardinality(v_items), 'value', v_value, 'warnings', v_warn);
end $$;
revoke execute on function public.opening_stock_apply(uuid, jsonb) from public, anon;
grant execute on function public.opening_stock_apply(uuid, jsonb) to authenticated;

-- ================================================================ opening_stock_undo
-- The correction path (decision I). Owner only; reason 1..400 characters. Result {id, status:'undone', undo_entry_id, moves, items}.
-- Errors: INSUFFICIENT_PERMISSION {permission: owner | inventory.opening | inventory.cost.view}, BRANCH_OUT_OF_SCOPE, NOT_FOUND,
-- DOCUMENT_NOT_DRAFT {status} (already undone), VALIDATION_FAILED {period/year_closed (O12) | reason/invalid | opening_id/invalid | opening_id/not_reversible
-- {reason: later_move | cost_difference | negative_before, item_id}}, PERIOD_CLOSED (the period of the entry date), RATE_LIMITED.
create or replace function public.opening_stock_undo(p_company_id uuid, p_opening_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_reason text;
  v_doc public.stock_openings%rowtype;
  v_bid uuid;
  v_tz text;
  v_at timestamptz;
  v_items uuid[];
  v_last timestamptz;
  v_bad uuid;
  v_it uuid;
  v_why text;
  v_mv record;
  v_res jsonb;
  v_orig numeric := 0;
  v_rev numeric := 0;
  v_n int := 0;
  v_entry uuid;
begin
  v_member := private.authorize(p_company_id, 'inventory.opening');
  if not exists (select 1 from public.company_members m
                  where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;
  v_reason := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if p_opening_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'invalid')))::text;
  end if;

  perform private.hit('c:' || p_company_id::text || ':opening_stock_undo', 10, 3600);
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

  select * into v_doc from public.stock_openings o where o.company_id = p_company_id and o.id = p_opening_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_doc.status <> 'posted' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  for v_bid in select distinct b from unnest(v_doc.branch_ids) b loop
    perform private.authorize(p_company_id, 'inventory.opening', v_bid);
  end loop;
  -- O12: a closed fiscal year is final. Checked under the opening lock (fiscal_year_close takes the same lock, so a closing cannot race
  -- this check) and before anything is written. The project's code for it is VALIDATION_FAILED {field:'period', code:'year_closed'}.
  if exists (select 1 from public.fiscal_years f
              where f.company_id = p_company_id and f.status = 'closed' and v_doc.entry_date between f.start_date and f.end_date) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'period', 'code', 'year_closed')))::text;
  end if;

  select array_agg(distinct m.item_id), max(m.created_at) into v_items, v_last
    from public.stock_moves m
   where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and m.move_type = 'opening';
  perform private.lock_items(v_items);

  -- reversible only while nothing came after the document (any warehouse, any batch of its items). R29: the moves of documents that
  -- are already undone (their openings) and every opening_reversal do not count: each such pair nets quantity, value, average and
  -- last cost to exactly nothing, so an older document is undone after the newer ones.
  -- One probe per item, in item id order (the first blocking item is reported), each an index range on stock_moves_item_created_idx
  -- (company, item, created_at > v_last): it reads only the moves created after the document, so its cost does not grow with the
  -- company's history (fix round 4, I-1). A loop, not one set-based statement: with ORDER BY .. LIMIT 1 (or a semi join) the planner
  -- may walk the whole company's index range in item order instead.
  foreach v_it in array (select array_agg(x.i order by x.i) from unnest(v_items) x(i)) loop
    if exists (select 1 from public.stock_moves m
                where m.company_id = p_company_id and m.item_id = v_it and m.created_at > v_last
                  and m.move_type <> 'opening_reversal'
                  and not (m.source_type = 'opening_stock'
                           and exists (select 1 from public.stock_openings o where o.company_id = p_company_id and o.id = m.source_id and o.status = 'undone'))) then
      v_bad := v_it;
      exit;
    end if;
  end loop;
  v_why := 'later_move';
  if v_bad is null then
    select m.item_id into v_bad from public.stock_moves m
      join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
     where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and c.journal_entry_id is not null
     order by m.item_id limit 1;
    v_why := 'cost_difference';
  end if;
  if v_bad is null then
    select x.item_id into v_bad
      from (select m.item_id, sum(m.qty) as dq from public.stock_moves m
             where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and m.move_type = 'opening'
             group by m.item_id) x
     where (select coalesce(sum(sb.qty), 0) from public.stock_balances sb
              join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
             where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit') - x.dq < 0
     order by x.item_id limit 1;
    v_why := 'negative_before';
  end if;
  if v_bad is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', v_why, 'item_id', v_bad)))::text;
  end if;

  -- the stock: every opening move reversed with its own quantity and cost_amount (exact issue), on the document's entry date (R30)
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_at := v_doc.entry_date::timestamp at time zone v_tz;
  for v_mv in
    select m.id as move_id, m.branch_id, m.warehouse_id, m.item_id, m.batch_id, m.qty, c.cost_amount
      from public.stock_moves m join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
     where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and m.move_type = 'opening'
     order by m.created_at desc, m.id desc
  loop
    v_res := private.apply_stock_move(p_company_id, v_mv.branch_id, v_mv.warehouse_id, v_mv.item_id, v_mv.batch_id, - v_mv.qty, null,
               'opening_reversal', 'opening_stock_undo', v_doc.id, v_mv.move_id, v_at, v_mv.cost_amount);
    v_orig := v_orig + v_mv.cost_amount;
    v_rev := v_rev + (v_res ->> 'cost_amount')::numeric;
    v_n := v_n + 1;
  end loop;
  if v_rev <> - v_orig then
    raise exception using errcode = 'P0001', message = 'INTERNAL_ERROR', detail = jsonb_build_object('where', 'opening_stock_undo')::text;
  end if;

  -- the books: the document's entry reversed on its own date (R30, as opening_balances_undo does), so opening_balance and inventory net
  -- to zero for the document in its own year; a closed period of that date => PERIOD_CLOSED and everything above is rolled back. A
  -- document without an entry still needs that period open.
  if v_doc.journal_entry_id is not null then
    v_entry := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_doc.entry_date, v_reason);
  else
    perform private.assert_period_open(p_company_id, v_doc.entry_date);
  end if;

  update public.stock_openings o
     set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason, undo_entry_id = v_entry
   where o.company_id = p_company_id and o.id = v_doc.id and o.status = 'posted';
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'undone')::text;
  end if;
  perform private.audit_event(p_company_id, 'opening_stock_undo', 'stock_openings', v_doc.id, null,
    jsonb_build_object('reason', v_reason, 'moves', v_n, 'items', cardinality(v_items), 'entry_id', v_doc.journal_entry_id,
                       'undo_entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'status', 'undone', 'undo_entry_id', v_entry, 'moves', v_n, 'items', cardinality(v_items));
end $$;
revoke execute on function public.opening_stock_undo(uuid, uuid, text) from public, anon;
grant execute on function public.opening_stock_undo(uuid, uuid, text) to authenticated;
