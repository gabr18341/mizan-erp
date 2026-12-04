-- SV-a (owner decisions O25 to O28, 2026-12-04): manual stock issue and receipt vouchers (إذن صرف / إذن إضافة), the DATABASE half.
-- New: tables stock_voucher_reasons, stock_vouchers, stock_voucher_lines, stock_voucher_line_costs (the cost-bearing table); RPCs
-- stock_voucher_reason_upsert, stock_voucher_reason_list, stock_voucher_save_draft, stock_voucher_cancel, stock_voucher_post,
-- stock_voucher_list, stock_voucher_get; (second commit, O29 / O30) warehouse_upsert: a warehouse with stock or open documents cannot be stopped, the
-- branch default cannot be un-ticked, BACKFILL WH-1; the permissions inventory.voucher (prepare) and inventory.voucher.post; the move types
-- manual_issue and manual_receipt. Redefined (same signatures, grants kept by create or replace): private.apply_stock_move (the two new
-- types), role_override_set (inventory.voucher.post is overridable), item_upsert and unit_upsert (a draft voucher is an open document that
-- holds the item and its quantities). Nothing else is touched; no report enumerates move types except the ones named below.
-- Decisions:
--  A. Lifecycle: draft -> posted, or draft -> cancelled. save_draft creates or (with id) replaces a draft; post is the only step that
--     moves stock; a posted voucher is final (a mistake is corrected by the opposite voucher or a write-off; there is no reversal in this
--     task). Every transition is a status-conditional UPDATE ... WHERE status = 'draft' under the document's row lock; zero rows =>
--     DOCUMENT_NOT_DRAFT {status}, so two posts of one draft move the stock once. There is no maker-checker and no approval: O28 lets the
--     storekeeper prepare AND post, like transfers and write-offs by their entry permission.
--  B. Permissions (naming of the inventory keys): inventory.voucher prepares (save_draft, cancel), inventory.voucher.post posts; defaults:
--     owner, branch_manager, storekeeper and accountant hold both. (The brief names storekeeper, owner and accountant; branch_manager is
--     added because it holds every other inventory document permission, and the owner can switch it off with role_override_set.)
--     inventory.voucher.post is added to the overridable permissions of role_override_set (any role but the owner, like inventory.cost.view).
--     Reading (list, get, reasons) needs any of inventory.voucher, inventory.voucher.post, inventory.cost.view. Managing the reasons
--     (reason_upsert) needs accounting.settings.manage (owner and accountants); the reason table is readable by those too. Branch scope:
--     every document RPC checks the warehouse's branch and the stored document's branch, and post / cancel again on the locked row.
--  C. Reasons (O26): public.stock_voucher_reasons per company, direction issue | receipt, name_ar / name_en, account_id (nullable), is_active,
--     unique (company, direction, name_ar). The counter account of a voucher's entry is the account of its reason: a reason without a mapped
--     account (or with an account that is no longer usable) cannot post: VALIDATION_FAILED {errors:[{field:'reason_id', code:'account_not_mapped'
--     | 'account_invalid'}]} and nothing is written. A usable account (ruling S14) is an active, SDG, posting (leaf) account that is no control account, no cash / bank box, no tax account and
--     carries no system key (so no inventory, cogs, sales, ar, ap, employee, rounding, ... account) except the two inventory result
--     accounts inventory_loss and inventory_adjust; the T002 party-less counter-account rule, tightened (private.stock_voucher_account_check, used by reason_upsert,
--     the seed and post). Seeded defaults (see SEED): issue: استخدام داخلي (unmapped), عينات وهدايا (5311 advertising), أخرى (inventory_loss 5113);
--     receipt: إضافة بلا فاتورة (unmapped), فائض وتسوية (inventory_adjust 5114), أخرى (inventory_adjust 5114). A seed is mapped only when a
--     usable account of that key / code exists in the company.
--  D. Payload of save_draft {id?, request_id?, direction ('issue'|'receipt', required on create, immutable), warehouse_id, reason_id, note?,
--     lines:[{item_id, unit_id?, qty, note?, + issue: batch_id? ; + receipt: batch_no?, expiry_date?, unit_cost?}]}. At most 200 lines. unit_id is
--     optional (the item's base unit); quantities have at most 6 decimals; the server converts to the base unit. R54: private.qty_fraction_check
--     per line. ISSUE of a batch-tracked item: batch_id optional; absent => private.allocate_fefo at post (FEFO, like a sale; the stored line
--     keeps no batch, the moves name the batches); present => that batch. RECEIPT of a batch-tracked item: batch_no and expiry_date both
--     required (BATCH_REQUIRED on batch_no, expiry_date/required); an existing batch with another expiry date => expiry_date/conflict (judged
--     again at post); an unknown batch_no is created at post. The transit warehouse and an inactive warehouse are refused (draft and post).
--     Stock is judged at POST time, never at draft time.
--  E. Cost (O27, R20): a receipt line costs unit_cost (per ENTERED unit, optional) or, when absent, the current average cost of the item
--     (p_unit_cost_base null; the engine). Only a member holding inventory.cost.view may send unit_cost (INSUFFICIENT_PERMISSION
--     {permission:'inventory.cost.view'}), and a member without it cannot edit a draft that already holds explicit costs (the editor never
--     shows them, so an edit would silently drop them). A receipt line of an item with NO KNOWN COST (no item_costs row, or average 0 and no
--     last cost: the engine's ZERO_COST state) and no explicit unit_cost cannot post, for anybody: VALIDATION_FAILED {errors:[{line, field:
--     'unit_cost', code:'cost_required', item_id}]} naming every such line. unit_cost_base (per base unit, 10 decimals) lives in
--     stock_voucher_line_costs with cost_amount (what the move posted); the header and the lines carry no cost; the cost table is readable by
--     inventory.cost.view only (policy), audit_strip drops both columns; every read RPC returns costs only to such a member.
--  F. Money: ONE entry per voucher (source_type 'stock_voucher', the warehouse's branch), amounts EXACTLY the cost_amounts the engine returned,
--     aggregated: issue Dr reason account / Cr inventory, receipt Dr inventory / Cr reason account; no value => no entry. The entry has an
--     inventory line, so it is a restricted (cost) entry of Task CC, hidden from members without inventory.cost.view. A closed period =>
--     PERIOD_CLOSED (nothing is written, no number is used by a post). The issue obeys allow_negative_stock exactly like a write-off
--     (INSUFFICIENT_STOCK with false, else the NEGATIVE_STOCK warning); manual_issue is not sale / transfer_out, so a batch the caller NAMES leaves under both expired_batch_policy values (like a write-off); only the
--     FEFO allocation of a line with no batch follows private.allocate_fefo, which under policy 'block' skips expired batches and raises EXPIRED_BATCH when only
--     expired stock would cover the line (name the batch to issue expired stock).
--  G. Numbering at draft creation: ISS-<branch code>-<n> for an issue (إذن صرف), ADD-<branch code>-<n> for a receipt (إذن إضافة).
--  H. request_id (T002-D): save_draft in the payload (creation only), post as p_request_id; a replay writes nothing and returns the stored
--     document with replayed: true (a replayed post has warnings: null); another user => DUPLICATE {field:'request_id'}, another payload or
--     document => VALIDATION_FAILED request_id/conflict.
--  I. Lock order (every RPC): request advisory lock -> the document row (FOR UPDATE) -> the number's sequence row (creation) ->
--     private.lock_items (ascending) -> the fiscal period -> the engine -> the journal. Item rows are read FOR KEY SHARE by the draft save.
--  J. Seeds for new companies: a DEFERRED constraint trigger on public.companies (fires at commit, when onboarding has created the chart)
--     calls the seed instead of redefining onboarding_create_company, because 20270112000001 (sales, later in the order) redefines it from an
--     earlier body and would silently drop a call added here. The BACKFILL for existing companies is the marked block below (seeds a company
--     only when it has no reason yet, so an owner's later edits survive a re-run).
--  K. (O32, owner decision 2026-12-04 «تقبل السندات المخزنية تاريخاً سابق»; controller ruling S15) STOCK DOCUMENTS ACCEPT A PAST DATE: manual vouchers
--     (issue and receipt), write-offs, transfers (the send date and the receive date). Not counts (anchored to their start) and not opening stock.
--     Field and column: doc_date ('YYYY-MM-DD', the company's calendar). It is an optional field of the save_draft payloads (voucher, write-off,
--     transfer: the SEND date) and of the receive payload (object form of p_lines: the RECEIVE date), so no RPC signature changes. Absent = today in the
--     company's time zone, evaluated when the document posts / sends / receives (a draft stores null until it is given a date). Rules: a date after
--     today is refused (VALIDATION_FAILED doc_date/future); the fiscal period of the date must be open (the existing PERIOD_CLOSED {date}, unchanged);
--     a receive date before the send date is refused (doc_date/before_send); a reversal of a write-off and the cancel of a sent transfer are dated
--     today and are refused when today is before the original's date (doc_date/before_original, doc_date/before_send: unreachable but for a clock or
--     time-zone change); an invalid value is doc_date/invalid; a date before the company's first fiscal year is doc_date/no_fiscal_period.
--     (O33, controller ruling S16) A BACK-dated document (doc_date before today in the company's zone) is refused, per line, when its date is on or before the
--     day of the latest POSTED count that covered the item (a counted line) in the document's warehouse (the source warehouse of a send, the destination of a
--     receive): VALIDATION_FAILED {line, field:'doc_date', code:'before_count', count_id, count_number, count_date}, because that count's adjustment already
--     absorbed the movement; and when it is before the item's (not undone) opening-stock date in that warehouse: {line, field:'doc_date', code:'before_opening',
--     opening_date}. Judged at POST / SEND / RECEIVE only (a count can be posted after the draft was saved); never for a document dated today, a reversal or a cancel. Anyone who may post the document may back-date it: the period lock is the control.
--     Effects: the stock moves' move_date (a past date: the END of that day, minus a microsecond, in the company's time zone, so that every report filters by the
--     business date and a back-dated move sorts after that day's real moves, ties falling back to the posting time; today: the real timestamp) and the journal entry's entry_date are the document date; numbering is unaffected; stock_moves.created_at,
--     posted_at / sent_at / received_at and the audit log keep the real timestamps and users. COST AND BALANCE ARE CURRENT: a back-dated document is
--     posted at the CURRENT moving-average cost and against the CURRENT balance (the average is never recomputed backwards, sufficiency and the
--     negative-stock policy are judged on today's balance, FEFO and expiry on the document date); say so wherever a date is chosen.
--     Columns: stock_vouchers.doc_date, stock_adjustments.doc_date (a reversal's own date), stock_transfers.doc_date (send) and receive_date;
--     existing rows are backfilled with the company-time date of their real timestamp; checks keep posted / sent / received rows dated.
--     Redefined here for it (same signatures, grants kept by create or replace; each section below names its latest earlier body): stock_adjustment_save_draft,
--     stock_adjustment_post, stock_adjustment_reverse, stock_transfer_save_draft, stock_transfer_send, stock_transfer_receive, stock_transfer_cancel, and
--     the report report_goods_in_transit (days in transit from the send date); stock_voucher_save_draft / post / list / get are this file's own.
set local lock_timeout = '5s';

-- ================================================================ permissions
insert into public.role_permissions (role_code, permission) values
  ('owner', 'inventory.voucher'), ('owner', 'inventory.voucher.post'),
  ('branch_manager', 'inventory.voucher'), ('branch_manager', 'inventory.voucher.post'),
  ('storekeeper', 'inventory.voucher'), ('storekeeper', 'inventory.voucher.post'),
  ('accountant', 'inventory.voucher'), ('accountant', 'inventory.voucher.post')
on conflict do nothing;

-- ================================================================ role_override_set (latest earlier body: 20261218000001)
-- the whitelist gains inventory.voucher.post (any role but the owner); everything else is unchanged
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
                             'inventory.items.manage', 'inventory.prices.manage',
                             'inventory.voucher.post') then          -- SV-a: any role but the owner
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
revoke execute on function public.role_override_set(uuid, text, text, boolean) from public, anon;
grant execute on function public.role_override_set(uuid, text, text, boolean) to authenticated;

-- ================================================================ move types manual_issue / manual_receipt
alter table public.stock_moves drop constraint stock_moves_move_type_check;
alter table public.stock_moves add constraint stock_moves_move_type_check
  check (move_type in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'transfer_out', 'transfer_in', 'count_adjust', 'opening',
                       'write_off', 'opening_reversal', 'write_off_reversal', 'manual_issue', 'manual_receipt')) not valid;
alter table public.stock_moves validate constraint stock_moves_move_type_check;

-- ================================================================ private.apply_stock_move (latest earlier body: 20261218000004)
-- Same signature, locks, arithmetic and errors. manual_issue is an ISSUE type (outbound, obeys allow_negative_stock, refuses an exact
-- amount, cost = the current average) and manual_receipt a RECEIPT type (inbound; p_unit_cost_base or the current average); both are
-- refused for the transit warehouse. The three marked lines are the only change.
create or replace function private.apply_stock_move(
  p_company uuid, p_branch uuid, p_warehouse uuid, p_item uuid, p_batch uuid, p_base_qty numeric,
  p_unit_cost_base numeric, p_move_type text, p_source_type text, p_source_id uuid, p_source_line_id uuid, p_at timestamptz,
  p_cost_amount numeric default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_item public.items%rowtype;
  v_wh public.warehouses%rowtype;
  v_batch public.batches%rowtype;
  v_cost public.item_costs%rowtype;
  v_tz text;
  v_date date;
  v_in boolean;
  v_q numeric;       -- company quantity before the move
  v_a numeric;       -- average before
  v_val numeric;     -- stock value before
  v_c numeric;       -- cost of this move
  v_avg numeric;     -- average after
  v_val_new numeric; -- value after
  v_amt numeric;     -- cost_amount (signed)
  v_n numeric;       -- |q|
  v_neg numeric;
  v_pos numeric;         -- an issue across zero: the amount of the positive part, round(Q x A, 2)
  v_rnd numeric := 0;    -- Task EN (O11): the residual the engine posts to `rounding`: + Dr rounding / Cr inventory, - Dr inventory / Cr rounding
  v_strict boolean := false;   -- Task EN (O10): companies.settings.allow_negative_stock = false
  v_target numeric;
  v_diff numeric := 0;   -- the cost-difference entry on the inventory side: + Dr inventory, - Cr inventory
  v_entry uuid;
  v_move uuid := gen_random_uuid();
  v_bal numeric;
  v_warnings jsonb := '[]'::jsonb;
  v_policy text;
  v_cost_null boolean := p_unit_cost_base is null;
  v_transit boolean := false;   -- the move is into or out of the transit warehouse: quantity only
  v_line public.stock_moves%rowtype;              -- opening_reversal: the move being reversed
  v_line_costs public.stock_move_costs%rowtype;   -- opening_reversal: the cost row of the move being reversed
  v_restore boolean := false;   -- opening_reversal: restore the average and the last cost of before that move
begin
  -- ---------------------------------------------------------------- shape
  if p_company is null then
    v_errors := v_errors || jsonb_build_object('field', 'company_id', 'code', 'invalid');
  end if;
  if p_base_qty is null or p_base_qty = 0 or p_base_qty <> round(p_base_qty, 6) or abs(p_base_qty) >= 100000000000000 then
    v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'invalid');
  end if;
  if p_move_type is null or p_move_type not in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'transfer_out',
                                                'transfer_in', 'count_adjust', 'opening', 'write_off', 'opening_reversal', 'write_off_reversal',
                                                'manual_issue', 'manual_receipt') then          -- SV-a
    v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'invalid');
  elsif p_base_qty is not null and p_base_qty <> 0
        and ((p_move_type in ('sale', 'purchase_return', 'transfer_out', 'write_off', 'opening_reversal', 'manual_issue') and p_base_qty > 0)          -- SV-a
             or (p_move_type in ('purchase_receipt', 'sale_return', 'transfer_in', 'opening', 'write_off_reversal', 'manual_receipt') and p_base_qty < 0)) then
    v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'wrong_direction');
  end if;
  if p_source_type is null or p_source_type !~ '^[a-z][a-z_]{0,39}$' then
    v_errors := v_errors || jsonb_build_object('field', 'source_type', 'code', 'invalid');
  end if;
  if p_source_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'source_id', 'code', 'invalid');
  end if;
  if p_at is null then
    v_errors := v_errors || jsonb_build_object('field', 'at', 'code', 'invalid');
  end if;
  if p_unit_cost_base is not null and (p_unit_cost_base < 0 or p_unit_cost_base >= 1000000000000000000) then
    v_errors := v_errors || jsonb_build_object('field', 'unit_cost_base', 'code', 'invalid');
  end if;
  if p_cost_amount is not null then
    if p_unit_cost_base is not null then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'conflict');
    elsif p_cost_amount < 0 or p_cost_amount <> round(p_cost_amount, 2) or p_cost_amount >= 1000000000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'invalid');
    elsif p_base_qty < 0 and p_move_type is distinct from 'opening_reversal' then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'not_inbound');
    end if;
  end if;
  if p_move_type = 'write_off_reversal' and p_cost_amount is null then
    -- the exact original cost is the contract (like opening_reversal): a reversal without it would be priced at the current average
    v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'required');
  end if;
  if p_move_type = 'opening_reversal' and p_base_qty < 0 then
    if p_cost_amount is null then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'required');
    end if;
    if p_source_line_id is null then
      v_errors := v_errors || jsonb_build_object('field', 'source_line_id', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the rows it refers to (all of this company)
  -- the item row is locked here (R18): what is checked below (kind, batch tracking) cannot change until this transaction ends
  select * into v_item from public.items i where i.company_id = p_company and i.id = p_item for no key update;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'item_id', 'code', 'not_found');
  elsif v_item.kind <> 'stock' then
    v_errors := v_errors || jsonb_build_object('field', 'item_id', 'code', 'not_stock');
  end if;
  -- O29: the warehouse row is locked FOR KEY SHARE here (it conflicts with warehouse_upsert's FOR UPDATE), so a stop either waited for this move
  -- (and then sees its stock) or has committed before it and the inactive check below sees the stopped warehouse
  select * into v_wh from public.warehouses w where w.company_id = p_company and w.id = p_warehouse for key share;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
  else
    v_transit := v_wh.kind = 'transit';
    -- O29 / S13 (owner ruling): stock never enters a stopped warehouse. EVERY inbound (positive) move is refused, reversals and a customer return
    -- included, with ONE exception: transfer_in, which completes a transfer that was already sent. (S12 already refuses to stop a warehouse while such a
    -- transfer is open, so this is belt and braces for legacy data; the goods are in flight and must be able to land.) Outbound moves stay allowed.
    if not v_wh.is_active and p_base_qty > 0 and p_move_type <> 'transfer_in' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', p_warehouse);
    end if;
    if v_transit and p_cost_amount is not null then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'transit');
    end if;
    -- Task 5 carry: the transit warehouse holds goods in transit, quantity only. It takes transfer_in, transfer_out and write_off (the
    -- shortage of a transfer) and nothing else, and no unit cost at all (the engine would ignore it; a caller that passes one is wrong)
    if v_transit and p_move_type in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'count_adjust', 'opening', 'opening_reversal', 'write_off_reversal',
                                     'manual_issue', 'manual_receipt') then          -- SV-a
      v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'transit');
    end if;
    if v_transit and p_unit_cost_base is not null then
      v_errors := v_errors || jsonb_build_object('field', 'unit_cost_base', 'code', 'transit');
    end if;
  end if;
  if not exists (select 1 from public.branches b where b.company_id = p_company and b.id = p_branch) then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
  elsif v_wh.id is not null and v_wh.kind = 'normal' and v_wh.branch_id is distinct from p_branch then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'branch_mismatch');
  end if;
  if v_item.id is not null and v_item.kind = 'stock' then
    if v_item.track_batches and p_batch is null then
      v_errors := v_errors || jsonb_build_object('field', 'batch_id', 'code', 'required');
    elsif not v_item.track_batches and p_batch is not null then
      v_errors := v_errors || jsonb_build_object('field', 'batch_id', 'code', 'not_tracked');
    elsif p_batch is not null then
      select * into v_batch from public.batches b where b.company_id = p_company and b.item_id = p_item and b.id = p_batch;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'batch_id', 'code', 'not_found');
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- the reversed move (opening_reversal): an 'opening' move of this item, warehouse and batch, not reversed yet, with the move's own quantity and
  -- amount, and the newest live opening move of the item (the engine owns the reversal: R29 and fix round 3)
  if p_move_type = 'opening_reversal' then
    select m.* into v_line from public.stock_moves m
     where m.company_id = p_company and m.id = p_source_line_id and m.move_type = 'opening' and m.item_id = p_item
       and m.warehouse_id = p_warehouse and m.batch_id is not distinct from p_batch;
    if not found then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'not_found')))::text;
    end if;
    select c.* into v_line_costs from public.stock_move_costs c where c.company_id = p_company and c.move_id = v_line.id;
    if exists (select 1 from public.stock_moves m where m.company_id = p_company and m.move_type = 'opening_reversal' and m.source_line_id = v_line.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'conflict')))::text;
    end if;
    if v_line.qty <> - p_base_qty then
      v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'conflict');
    end if;
    if p_cost_amount is distinct from v_line_costs.cost_amount then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'conflict');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    if exists (select 1 from public.stock_moves m2
                where m2.company_id = p_company and m2.item_id = p_item and m2.move_type = 'opening'
                  and (m2.created_at, m2.id) > (v_line.created_at, v_line.id)
                  and not exists (select 1 from public.stock_moves r
                                   where r.company_id = p_company and r.move_type = 'opening_reversal' and r.source_line_id = m2.id)) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'not_newest')))::text;
    end if;
    v_restore := true;
  end if;

  select c.timezone, coalesce(c.settings -> 'allow_negative_stock' = 'false'::jsonb, false) into v_tz, v_strict
    from public.companies c where c.id = p_company;
  v_date := (p_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
  v_in := p_base_qty > 0;
  v_n := abs(p_base_qty);

  -- ---------------------------------------------------------------- allow_negative_stock = false (Task EN, O10)
  -- Under the item lock taken above, so two sessions selling the last unit queue and the second sees the first one's balance. Quantities
  -- only in the error. A count (count_adjust), the undo of an opening and the transit warehouse are exempt. Judged before the expired
  -- batch rule: a quantity the balance cannot cover is refused as INSUFFICIENT_STOCK whatever the batch's expiry.
  if v_strict and not v_in and not v_transit and p_move_type not in ('count_adjust', 'opening_reversal') then
    select sb.qty into v_bal from public.stock_balances sb
     where sb.company_id = p_company and sb.warehouse_id = p_warehouse and sb.item_id = p_item and sb.batch_id is not distinct from p_batch;
    v_bal := coalesce(v_bal, 0);
    if v_bal - v_n < 0 then
      raise exception using errcode = 'P0001', message = 'INSUFFICIENT_STOCK',
        detail = jsonb_strip_nulls(jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch,
                                                      'available', trim_scale(greatest(v_bal, 0)), 'requested', trim_scale(v_n)))::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- expired batch (issues for sale or transfer only)
  if not v_in and not v_transit and p_move_type in ('sale', 'transfer_out') and v_batch.id is not null
     and v_batch.expiry_date is not null and v_batch.expiry_date < v_date then
    select c.settings ->> 'expired_batch_policy' into v_policy from public.companies c where c.id = p_company;
    if v_policy = 'block' then
      raise exception using errcode = 'P0001', message = 'EXPIRED_BATCH',
        detail = jsonb_build_object('batch_id', v_batch.id, 'expiry_date', v_batch.expiry_date)::text;
    end if;
    v_warnings := v_warnings || jsonb_build_object('code', 'EXPIRED_BATCH',
      'detail', jsonb_build_object('batch_id', v_batch.id, 'expiry_date', v_batch.expiry_date));
  end if;

  -- ---------------------------------------------------------------- the cost row (lock) and the company quantity
  if v_transit then
    -- quantity only (R19): no amount, and V, A, Q and the last cost are not touched; the cost row keeps the average for information
    select ic.avg_cost_base into v_c from public.item_costs ic where ic.item_id = p_item and ic.company_id = p_company;
    v_c := coalesce(v_c, 0);
    v_amt := 0;
  else
    insert into public.item_costs (company_id, item_id) values (p_company, p_item) on conflict (item_id) do nothing;
    select * into v_cost from public.item_costs ic where ic.item_id = p_item and ic.company_id = p_company for update;
    v_a := v_cost.avg_cost_base;
    v_val := v_cost.stock_value_base;
    -- Q: the normal warehouses only; the stock in transit is not part of the cost quantity
    select coalesce(sum(sb.qty), 0) into v_q
      from public.stock_balances sb
      join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
     where sb.company_id = p_company and sb.item_id = p_item and w.kind <> 'transit';

    -- -------------------------------------------------------------- cost, amount and the new average and value (decision C)
    if not v_in then
      v_c := v_a;
      if p_cost_amount is not null then
        -- an EXACT issue (undoing a receipt, Task 4): the amount is the caller's. It must leave a consistent state: the value
        -- stays >= 0, the quantity stays >= 0 and reaching exactly 0 leaves exactly 0 value; otherwise cost_amount/invalid
        v_c := round(p_cost_amount / v_n, 10);
        v_amt := p_cost_amount;
        v_val_new := v_val - v_amt;
        if v_val_new < 0 or v_q - v_n < 0 or (v_q - v_n = 0 and v_val_new <> 0) then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'cost_amount', 'code', 'invalid')))::text;
        end if;
        v_avg := coalesce(v_line_costs.avg_cost_before, v_a);   -- restored, not recomputed (R29)
      else
      if v_a = 0 and v_cost.last_cost_base is null then
        v_warnings := v_warnings || jsonb_build_object('code', 'ZERO_COST', 'detail', jsonb_build_object('item_id', p_item));
      end if;
      if v_q <= 0 then
        v_amt := round(v_n * v_a, 2);
        v_val_new := v_val - v_amt;
        v_avg := v_a;
      elsif v_q - v_n > 0 then
        v_amt := round(v_n * v_a, 2);
        v_val_new := v_val - v_amt;
        v_avg := greatest(round(v_val_new / (v_q - v_n), 10), 0);
      elsif v_q - v_n = 0 then
        -- the last unit out: the document's expense is round(n x A, 2) like any issue, the engine posts what is left of the value
        v_amt := round(v_n * v_a, 2);
        v_rnd := v_val - v_amt;
        v_val_new := 0;
        v_avg := v_a;
      else
        v_neg := round((v_n - v_q) * v_a, 2);
        v_pos := round(v_q * v_a, 2);
        v_amt := v_pos + v_neg;
        v_rnd := v_val - v_pos;
        v_val_new := - v_neg;
        v_avg := v_a;
      end if;
      end if;
      v_amt := - v_amt;
    else
      if p_cost_amount is not null then
        v_c := round(p_cost_amount / p_base_qty, 10);
        v_amt := p_cost_amount;
      else
        v_c := p_unit_cost_base;
        if v_c is null then
          v_c := v_a;
          if v_c = 0 then
            v_warnings := v_warnings || jsonb_build_object('code', 'ZERO_COST', 'detail', jsonb_build_object('item_id', p_item));
          end if;
        end if;
        v_c := round(v_c, 10);
        v_amt := round(p_base_qty * v_c, 2);
      end if;
      if v_q >= 0 then
        v_val_new := v_val + v_amt;
        v_avg := greatest(round(v_val_new / (v_q + p_base_qty), 10), 0);
      else
        if v_q + p_base_qty > 0 then
          v_target := round((v_q + p_base_qty) * v_c, 2);
          v_avg := v_c;
        elsif v_q + p_base_qty = 0 then
          v_target := 0;
          v_avg := v_a;
        else
          v_target := round((v_q + p_base_qty) * v_a, 2);
          v_avg := v_a;
        end if;
        v_diff := v_target - (v_val + v_amt);
        v_val_new := v_target;
      end if;
    end if;
    -- nothing that cannot be stored reaches a column (a raw overflow or CHECK error would print cost figures)
    if abs(v_amt) >= 1000000000000000000 or abs(v_val_new) >= 1000000000000000000 or abs(v_diff) >= 1000000000000000000
       or abs(v_rnd) >= 1000000000000000000 or abs(v_avg) >= 100000000000000000000 or abs(v_c) >= 100000000000000000000 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'cost_amount', 'code', 'overflow')))::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- balance and move
  insert into public.stock_balances as sb (company_id, warehouse_id, item_id, batch_id, qty)
  values (p_company, p_warehouse, p_item, p_batch, p_base_qty)
  on conflict (warehouse_id, item_id, batch_id)
  do update set qty = sb.qty + excluded.qty, updated_at = now()
  returning sb.qty into v_bal;

  -- an opening_reversal needs no exception block: "reversed already?" was answered above under the item lock, which every writer of
  -- a reversal holds; the partial unique index stays the database guarantee (fix round 4, m-3: no subtransaction per reversal)
  insert into public.stock_moves (id, company_id, branch_id, warehouse_id, item_id, batch_id, move_date, qty, move_type,
                                  source_type, source_id, source_line_id, created_by, created_at)
  values (v_move, p_company, p_branch, p_warehouse, p_item, p_batch, p_at, p_base_qty, p_move_type,
          p_source_type, p_source_id, p_source_line_id, auth.uid(), clock_timestamp());   -- clock time: ordered after the item lock (Task 4 undo)

  if not v_transit then
    update public.item_costs ic
       set avg_cost_base = v_avg,
           stock_value_base = v_val_new,
           last_cost_base = case when v_in and not v_cost_null then v_c
                                 when v_restore then v_line_costs.last_cost_before
                                 else ic.last_cost_base end,
           updated_at = now()
     where ic.item_id = p_item and ic.company_id = p_company;
  end if;

  -- ---------------------------------------------------------------- balancing cost-difference entry (receipt after a negative balance)
  if v_diff <> 0 then
    v_entry := private.post_journal(p_company, p_branch, v_date, 'stock_cost_diff', v_move,
      'فرق تكلفة استلام بعد رصيد سالب',
      case when v_diff < 0
           then jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'debit', - v_diff),
                                  jsonb_build_object('account_key', 'inventory', 'credit', - v_diff))
           else jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', v_diff),
                                  jsonb_build_object('account_key', 'cogs', 'credit', v_diff)) end);
  end if;

  -- ---------------------------------------------------------------- rounding entry (an issue that leaves Q = 0 or crosses zero), Task EN
  if v_rnd <> 0 then
    v_entry := private.post_journal(p_company, p_branch, v_date, 'stock_rounding', v_move,
      'فرق تقريب عند نفاد الصنف',
      case when v_rnd > 0
           then jsonb_build_array(jsonb_build_object('account_key', 'rounding', 'debit', v_rnd),
                                  jsonb_build_object('account_key', 'inventory', 'credit', v_rnd))
           else jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', - v_rnd),
                                  jsonb_build_object('account_key', 'rounding', 'credit', - v_rnd)) end);
  end if;

  insert into public.stock_move_costs (move_id, company_id, unit_cost_base, cost_amount, cost_diff_amount, rounding_amount, journal_entry_id,
                                       avg_cost_before, last_cost_before)
  values (v_move, p_company, v_c, v_amt, - v_diff, v_rnd, v_entry,
          case when v_transit then null else v_a end, case when v_transit then null else v_cost.last_cost_base end);

  if not v_in and v_bal < 0 then
    v_warnings := v_warnings || jsonb_build_object('code', 'NEGATIVE_STOCK',
      'detail', jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch, 'balance', v_bal));
  end if;

  return jsonb_build_object('move_id', v_move, 'cost_base', v_c, 'cost_amount', v_amt, 'rounding_amount', v_rnd, 'warnings', v_warnings);
end $$;

-- ================================================================ stock_voucher_reasons
create table public.stock_voucher_reasons (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  direction  text not null check (direction in ('issue', 'receipt')),
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 80),
  name_en    text check (name_en is null or char_length(name_en) <= 80),
  account_id uuid,                                          -- the counter account of the entry; null = not mapped yet (cannot post)
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),
  unique (company_id, direction, name_ar),
  foreign key (company_id, account_id) references public.accounts (company_id, id) on delete restrict
);
create index stock_voucher_reasons_account_idx on public.stock_voucher_reasons (company_id, account_id);

-- ================================================================ stock_vouchers
create table public.stock_vouchers (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  number            text not null,
  direction         text not null check (direction in ('issue', 'receipt')),
  status            text not null default 'draft' check (status in ('draft', 'posted', 'cancelled')),
  warehouse_id      uuid not null,
  branch_id         uuid not null,                          -- the warehouse's branch
  reason_id         uuid not null,
  note              text check (note is null or char_length(note) <= 400),
  doc_date          date,                                   -- O32: the business date of the document (a past date is allowed); null on a draft = the day it is posted
  client_request_id uuid,                                   -- save_draft creation
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  post_request_id   uuid,
  posted_at         timestamptz,
  posted_by         uuid,
  cancelled_at      timestamptz,
  cancelled_by      uuid,
  cancel_reason     text check (cancel_reason is null or char_length(cancel_reason) <= 400),
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  unique (company_id, id),
  unique (company_id, number),
  check (status <> 'posted' or doc_date is not null),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, reason_id) references public.stock_voucher_reasons (company_id, id) on delete restrict
);
create index stock_vouchers_warehouse_idx on public.stock_vouchers (company_id, warehouse_id);
create index stock_vouchers_branch_idx on public.stock_vouchers (company_id, branch_id, created_at desc);
create index stock_vouchers_reason_idx on public.stock_vouchers (company_id, reason_id);
create unique index stock_vouchers_request_uq on public.stock_vouchers (company_id, client_request_id) where client_request_id is not null;
create unique index stock_vouchers_post_request_uq on public.stock_vouchers (company_id, post_request_id) where post_request_id is not null;

-- ================================================================ stock_voucher_lines (quantities only)
create table public.stock_voucher_lines (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  voucher_id uuid not null,
  line_no    int not null check (line_no >= 1),
  item_id    uuid not null,
  unit_id    uuid not null,
  factor     numeric(20, 6) not null check (factor > 0),
  qty        numeric(20, 6) not null check (qty > 0),
  base_qty   numeric(20, 6) not null check (base_qty > 0),
  batch_id   uuid,                                          -- issue: the batch chosen by the user (null = FEFO at post, or untracked)
  batch_no   text check (batch_no is null or (btrim(batch_no) <> '' and char_length(batch_no) <= 60)),   -- receipt of a tracked item
  expiry_date date,                                         -- receipt of a tracked item
  note       text check (note is null or char_length(note) <= 400),
  unique (company_id, id),
  unique (company_id, voucher_id, line_no),
  check (batch_id is null or batch_no is null),
  check (expiry_date is null or batch_no is not null),
  foreign key (company_id, voucher_id) references public.stock_vouchers (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict,
  foreign key (company_id, item_id, unit_id) references public.item_units (company_id, item_id, unit_id) on delete restrict
);
create index stock_voucher_lines_item_batch_idx on public.stock_voucher_lines (company_id, item_id, batch_id);
create index stock_voucher_lines_item_unit_idx on public.stock_voucher_lines (company_id, item_id, unit_id);

-- ================================================================ stock_voucher_line_costs (protected)
create table public.stock_voucher_line_costs (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  voucher_id     uuid not null,
  line_id        uuid not null,
  unit_cost_base numeric(30, 10) check (unit_cost_base is null or unit_cost_base >= 0),   -- receipt: the explicit cost per BASE unit (null = the average)
  cost_amount    numeric(20, 2) check (cost_amount is null or cost_amount >= 0),          -- set at post: exactly the engine's amount of the line
  unique (company_id, line_id),
  foreign key (company_id, voucher_id) references public.stock_vouchers (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.stock_voucher_lines (company_id, id) on delete restrict
);
create index stock_voucher_line_costs_voucher_idx on public.stock_voucher_line_costs (company_id, voucher_id);

-- ================================================================ RLS, grants, audit
do $mzsv_rls$
declare t text;
begin
  foreach t in array array['stock_voucher_reasons', 'stock_vouchers', 'stock_voucher_lines', 'stock_voucher_line_costs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()',
                   'audit_' || t, t);
  end loop;
end $mzsv_rls$;

create policy stock_voucher_reasons_select on public.stock_voucher_reasons for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.voucher'))
         or (select private.has_permission(company_id, 'inventory.voucher.post'))
         or (select private.has_permission(company_id, 'accounting.settings.manage')));
create policy stock_vouchers_select on public.stock_vouchers for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'inventory.voucher'))
              or (select private.has_permission(company_id, 'inventory.voucher.post'))
              or (select private.has_permission(company_id, 'inventory.cost.view'))));
create policy stock_voucher_lines_select on public.stock_voucher_lines for select to authenticated
  using (exists (select 1 from public.stock_vouchers v where v.company_id = stock_voucher_lines.company_id and v.id = stock_voucher_lines.voucher_id));
create policy stock_voucher_line_costs_select on public.stock_voucher_line_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.stock_vouchers v where v.company_id = stock_voucher_line_costs.company_id and v.id = stock_voucher_line_costs.voucher_id));

-- ================================================================ private.stock_voucher_account_check
-- Null when the account can be the counter account of a voucher entry, else the code: not_found | group | inactive | currency | control |
-- cash_box | tax_account | system_account. Used by reason_upsert, the seed and post. Reads only; not for API roles.
create or replace function private.stock_voucher_account_check(p_company uuid, p_account uuid)
returns text
language plpgsql stable security definer set search_path = ''
as $mzsv_account_check$
declare
  v_a public.accounts%rowtype;
begin
  select * into v_a from public.accounts a where a.company_id = p_company and a.id = p_account;
  if not found then
    return 'not_found';
  elsif v_a.is_group then
    return 'group';
  elsif not v_a.is_active then
    return 'inactive';
  elsif v_a.currency <> 'SDG' then
    return 'currency';
  elsif v_a.is_control then
    return 'control';
  elsif exists (select 1 from public.cash_accounts c where c.company_id = p_company and c.account_id = v_a.id) then
    return 'cash_box';
  elsif exists (select 1 from public.taxes t where t.company_id = p_company and v_a.id in (t.account_in, t.account_out)) then
    return 'tax_account';
  elsif exists (select 1 from public.account_mappings am where am.company_id = p_company and am.account_id = v_a.id
                 and am.key not in ('inventory_loss', 'inventory_adjust')) then
    -- m-6: a company (or a branch) may point a protected role (cogs, inventory, ar, ap, sales, ...) at an account whose own system_key says otherwise
    return 'system_account';
  elsif v_a.system_key is not null and v_a.system_key not in ('inventory_loss', 'inventory_adjust') then
    -- S14, the T002 rule for a party-less counter account (a cash voucher: system_key null): every system-keyed account is refused (inventory, cogs,
    -- sales, ar, ap, employee advances, tax, rounding, ...) except the two inventory result accounts the seeds use. A keyless revenue account (other
    -- income, e.g. 4213) IS allowed: only sales revenue is protected, and it carries a system key.
    return 'system_account';
  end if;
  return null;
end $mzsv_account_check$;
revoke all on function private.stock_voucher_account_check(uuid, uuid) from public, anon, authenticated;

-- ================================================================ SEED: the default reasons
-- Only for a company with no reason yet (an owner's later edits are never overridden, a re-run changes nothing). Account mapping: the account
-- carrying a system key, or an account code of the T002 chart, when it passes the check above; else left unmapped (the owner or an accountant
-- maps it in the settings; until then the reason cannot post).
create or replace function private.seed_stock_voucher_reasons(p_company uuid)
returns void
language plpgsql security definer set search_path = ''
as $mzsv_seed$
begin
  if not exists (select 1 from public.companies c where c.id = p_company)
     or exists (select 1 from public.stock_voucher_reasons r where r.company_id = p_company) then
    return;
  end if;
  insert into public.stock_voucher_reasons (company_id, direction, name_ar, name_en, account_id)
  select p_company, s.direction, s.name_ar, s.name_en,
         (select a.id from public.accounts a
           where a.company_id = p_company and private.stock_voucher_account_check(p_company, a.id) is null
             and ((s.skey is not null and a.system_key = s.skey) or (s.code is not null and a.code = s.code))
           order by a.code limit 1)
    from (values ('issue',   'استخدام داخلي',     'Internal use',          null::text, null::text),
                 ('issue',   'عينات وهدايا',      'Samples and gifts',     null,       '5311'),
                 ('issue',   'أخرى',              'Other',                 'inventory_loss', null),
                 ('receipt', 'إضافة بلا فاتورة',  'Receipt without invoice', null,     null),
                 ('receipt', 'فائض وتسوية',       'Surplus and adjustment', 'inventory_adjust', null),
                 ('receipt', 'أخرى',              'Other',                 'inventory_adjust', null)) s(direction, name_ar, name_en, skey, code);
end $mzsv_seed$;
revoke all on function private.seed_stock_voucher_reasons(uuid) from public, anon, authenticated;

-- a new company is seeded at COMMIT, after onboarding has created its chart (see J); the trigger function only forwards
create or replace function private.tg_seed_stock_voucher_reasons()
returns trigger
language plpgsql security definer set search_path = ''
as $mzsv_seed_tg$
begin
  perform private.seed_stock_voucher_reasons(new.id);
  return null;
end $mzsv_seed_tg$;
revoke all on function private.tg_seed_stock_voucher_reasons() from public, anon, authenticated;
create constraint trigger companies_seed_stock_voucher_reasons after insert on public.companies
  deferrable initially deferred for each row execute function private.tg_seed_stock_voucher_reasons();

-- ==== BEGIN BACKFILL SV-1 ====
do $$
declare
  r record;
begin
  for r in select c.id from public.companies c order by c.id loop
    perform private.seed_stock_voucher_reasons(r.id);
  end loop;
end $$;
-- ==== END BACKFILL SV-1 ====

-- ================================================================ stock_voucher_reason_upsert
-- p_reason = {id?, direction, name_ar, name_en?, account_id?, is_active?}. Creates a reason (direction and name_ar required) or, with id,
-- changes it (a key that is absent keeps its value; account_id null clears the mapping; the direction never changes). Permission
-- accounting.settings.manage (owner, accountant). Result {id, direction, name_ar, name_en, account_id, is_active, created}.
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {permission}, SUBSCRIPTION_READ_ONLY, NOT_FOUND (id), DUPLICATE {field:'name_ar'},
-- VALIDATION_FAILED {errors:[{field, code}]}: reason (invalid), unknown keys (unknown), id (invalid), direction (required | invalid | immutable),
-- name_ar (required | invalid), name_en (invalid), is_active (invalid), account_id (invalid | not_found | group | inactive | currency | control |
-- cash_box | tax_account | system_account).
create or replace function public.stock_voucher_reason_upsert(p_company_id uuid, p_reason jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsv_reason_upsert$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_new boolean;
  v_cur public.stock_voucher_reasons%rowtype;
  v_dir text;
  v_name_ar text;
  v_name_en text;
  v_acc uuid;
  v_active boolean;
  v_code text;
begin
  perform private.authorize(p_company_id, 'accounting.settings.manage');
  if p_reason is null or jsonb_typeof(p_reason) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_reason) k loop
    if v_k not in ('id', 'direction', 'name_ar', 'name_en', 'account_id', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_reason -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_reason -> 'id') = 'string' and (p_reason ->> 'id') ~* c_uuid then
      v_id := (p_reason ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_new := v_id is null;
  if not v_new then
    select * into v_cur from public.stock_voucher_reasons r where r.company_id = p_company_id and r.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- direction
  if p_reason ? 'direction' and coalesce(jsonb_typeof(p_reason -> 'direction'), 'null') <> 'null' then
    if jsonb_typeof(p_reason -> 'direction') = 'string' and (p_reason ->> 'direction') in ('issue', 'receipt') then
      v_dir := p_reason ->> 'direction';
      if not v_new and v_dir <> v_cur.direction then
        v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'immutable');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'invalid');
    end if;
  elsif v_new then
    v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'required');
  end if;
  v_dir := coalesce(v_dir, v_cur.direction);
  -- names
  if p_reason ? 'name_ar' and coalesce(jsonb_typeof(p_reason -> 'name_ar'), 'null') <> 'null' then
    if jsonb_typeof(p_reason -> 'name_ar') = 'string' and btrim(p_reason ->> 'name_ar') <> '' and char_length(btrim(p_reason ->> 'name_ar')) <= 80 then
      v_name_ar := btrim(p_reason ->> 'name_ar');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  elsif v_new or p_reason ? 'name_ar' then
    v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'required');
  else
    v_name_ar := v_cur.name_ar;
  end if;
  if not p_reason ? 'name_en' then
    v_name_en := v_cur.name_en;
  elsif coalesce(jsonb_typeof(p_reason -> 'name_en'), 'null') = 'null' then
    v_name_en := null;
  elsif jsonb_typeof(p_reason -> 'name_en') = 'string' and char_length(btrim(p_reason ->> 'name_en')) <= 80 then
    v_name_en := nullif(btrim(p_reason ->> 'name_en'), '');
  else
    v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
  end if;
  -- active
  if not p_reason ? 'is_active' or coalesce(jsonb_typeof(p_reason -> 'is_active'), 'null') = 'null' then
    v_active := coalesce(v_cur.is_active, true);
  elsif jsonb_typeof(p_reason -> 'is_active') = 'boolean' then
    v_active := (p_reason -> 'is_active')::text = 'true';
  else
    v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
  end if;
  -- the account: absent keeps it, null clears it
  if not p_reason ? 'account_id' then
    v_acc := v_cur.account_id;
  elsif coalesce(jsonb_typeof(p_reason -> 'account_id'), 'null') = 'null' then
    v_acc := null;
  elsif jsonb_typeof(p_reason -> 'account_id') <> 'string' or (p_reason ->> 'account_id') !~* c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid');
  else
    v_acc := (p_reason ->> 'account_id')::uuid;
    perform 1 from public.accounts a where a.company_id = p_company_id and a.id = v_acc for share;   -- account_deactivate / account_upsert (FOR UPDATE) cannot pass between the check and the write
    v_code := private.stock_voucher_account_check(p_company_id, v_acc);
    if v_code is not null and (v_new or v_acc is distinct from v_cur.account_id) then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', v_code);
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  begin
    if v_new then
      insert into public.stock_voucher_reasons (company_id, direction, name_ar, name_en, account_id, is_active, created_by, updated_by)
      values (p_company_id, v_dir, v_name_ar, v_name_en, v_acc, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.stock_voucher_reasons r
         set name_ar = v_name_ar, name_en = v_name_en, account_id = v_acc, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where r.company_id = p_company_id and r.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;
  return jsonb_build_object('id', v_id, 'direction', v_dir, 'name_ar', v_name_ar, 'name_en', v_name_en, 'account_id', v_acc,
                            'is_active', v_active, 'created', v_new);
end $mzsv_reason_upsert$;
revoke execute on function public.stock_voucher_reason_upsert(uuid, jsonb) from public, anon;
grant execute on function public.stock_voucher_reason_upsert(uuid, jsonb) to authenticated;

-- ================================================================ stock_voucher_reason_list
-- STABLE read. p_filters = {direction?: 'issue'|'receipt', active_only?: boolean (default false)}. Needs inventory.voucher, inventory.voucher.post
-- or accounting.settings.manage. Result {reasons:[{id, direction, name_ar, name_en, is_active, account_mapped, usable [, account_id, account_code,
-- account_name_ar, account_name_en]}]} ordered direction (issue first), then name; the account keys only for accounting.settings.manage;
-- usable = the account passes the voucher account check, i.e. a voucher of the reason can post.
create or replace function public.stock_voucher_reason_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mzsv_reason_list$
declare
  v_manage boolean;
  v_dir text;
  v_active boolean := false;
begin
  perform private.authorize(p_company_id, null, null, false);
  v_manage := private.has_permission(p_company_id, 'accounting.settings.manage');
  if not (v_manage or private.has_permission(p_company_id, 'inventory.voucher') or private.has_permission(p_company_id, 'inventory.voucher.post')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.voucher')::text;
  end if;
  if p_filters is null or jsonb_typeof(p_filters) <> 'object' then
    p_filters := '{}'::jsonb;
  end if;
  if jsonb_typeof(p_filters -> 'direction') = 'string' and (p_filters ->> 'direction') in ('issue', 'receipt') then
    v_dir := p_filters ->> 'direction';
  end if;
  v_active := coalesce(jsonb_typeof(p_filters -> 'active_only') = 'boolean' and (p_filters -> 'active_only')::text = 'true', false);
  return jsonb_build_object('reasons', (
    select coalesce(jsonb_agg(
             jsonb_build_object('id', r.id, 'direction', r.direction, 'name_ar', r.name_ar, 'name_en', r.name_en, 'is_active', r.is_active,
                                'account_mapped', r.account_id is not null,
                                'usable', r.account_id is not null and private.stock_voucher_account_check(p_company_id, r.account_id) is null)
             || case when v_manage then jsonb_build_object('account_id', r.account_id, 'account_code', a.code, 'account_name_ar', a.name_ar,
                                                           'account_name_en', a.name_en) else '{}'::jsonb end
             order by r.direction, r.name_ar, r.id), '[]'::jsonb)
      from public.stock_voucher_reasons r
      left join public.accounts a on a.company_id = r.company_id and a.id = r.account_id
     where r.company_id = p_company_id and (v_dir is null or r.direction = v_dir) and (not v_active or r.is_active)));
end $mzsv_reason_list$;
revoke execute on function public.stock_voucher_reason_list(uuid, jsonb) from public, anon;
grant execute on function public.stock_voucher_reason_list(uuid, jsonb) to authenticated;

-- ================================================================ stock_voucher_save_draft
-- p_voucher per decision D: {id?, request_id?, direction, warehouse_id, reason_id, note?, doc_date? (O32, decision K), lines:[{item_id, unit_id?, qty, note?, batch_id? (issue),
-- batch_no? / expiry_date? / unit_cost? (receipt)}]}. Creates a draft (number ISS-<branch code>-<n> or ADD-<branch code>-<n>) or, with id,
-- replaces the header and the lines of a draft. Nothing moves and nothing is posted. Permission inventory.voucher + the warehouse's branch (and the
-- stored draft's). unit_cost needs inventory.cost.view (decision E).
-- Result {id, number, status:'draft', direction, warehouse_id, branch_id, reason_id, doc_date (null when none given), created, lines:[{line_id, line_no, item_id, unit_id, qty, base_qty,
-- batch_id, batch_no, expiry_date [, unit_cost (per entered unit; only for inventory.cost.view)]}], warnings:[]} (+ replayed:true).
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {permission} (inventory.voucher; inventory.cost.view for unit_cost, or for editing a
-- draft that holds explicit costs without it), BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND (id), DOCUMENT_NOT_DRAFT {status},
-- DUPLICATE {field:'request_id'}, VALIDATION_FAILED {errors:[{field, code, line?}]}: voucher (invalid), unknown keys (unknown), lines (invalid |
-- too_many_lines {max}), id (invalid), request_id (invalid | conflict), direction (required | invalid | immutable), warehouse_id (required | invalid |
-- not_found | transit | inactive), reason_id (required | invalid | not_found | wrong_direction | inactive), note (invalid), doc_date (invalid | future), per line {line, field}:
-- item_id (required | invalid | not_found | not_stock), unit_id (invalid | not_found), qty (invalid | fraction_not_allowed | fraction_base_qty),
-- batch_id (invalid | not_tracked | not_found | not_allowed), batch_no (BATCH_REQUIRED | invalid | not_tracked), expiry_date (required | invalid |
-- not_tracked | conflict | not_allowed), unit_cost (invalid | not_allowed), note (invalid), line (invalid).
create or replace function public.stock_voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsv_save$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_cost boolean;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_note text;
  v_dir text;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_reason public.stock_voucher_reasons%rowtype;
  v_pre public.stock_vouchers%rowtype;
  v_prev public.stock_vouchers%rowtype;
  v_doc public.stock_vouchers%rowtype;
  v_lines jsonb;
  v_line jsonb;
  v_i int := 0;
  v_txt text;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_batch uuid;
  v_bno text;
  v_exp date;
  v_ucb numeric;
  v_lnote text;
  v_fx jsonb;
  v_bt public.batches%rowtype;
  v_seen jsonb := '{}'::jsonb;
  v_n0 int;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_replay boolean := false;
  v_dd date;
begin
  perform private.authorize(p_company_id, 'inventory.voucher');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');

  -- ---------------------------------------------------------------- shape
  if p_voucher is null or jsonb_typeof(p_voucher) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'voucher', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_voucher) k loop
    if v_k not in ('id', 'request_id', 'direction', 'warehouse_id', 'reason_id', 'note', 'doc_date', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_voucher -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'request_id') = 'string' and (p_voucher ->> 'request_id') ~* c_uuid then
      v_req := (p_voucher ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'id') = 'string' and (p_voucher ->> 'id') ~* c_uuid then
      v_id := (p_voucher ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_voucher -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- a cost is set only by a member who may see costs (O27)
  if not v_cost and exists (select 1 from jsonb_array_elements(v_lines) e
                             where jsonb_typeof(e) = 'object' and coalesce(jsonb_typeof(e -> 'unit_cost'), 'null') <> 'null') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;

  -- ---------------------------------------------------------------- the stored draft's branch, the new warehouse's branch
  if v_id is not null then
    select * into v_pre from public.stock_vouchers v where v.company_id = p_company_id and v.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.voucher', v_pre.branch_id);
  end if;
  if jsonb_typeof(p_voucher -> 'warehouse_id') = 'string' and (p_voucher ->> 'warehouse_id') ~* c_uuid then
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_voucher ->> 'warehouse_id')::uuid for key share;   -- O29: a stop waits for this save
    v_whf := found;
  end if;
  if v_whf then
    perform private.authorize(p_company_id, 'inventory.voucher', v_wh.branch_id);
  end if;
  v_hash := md5((p_voucher - 'request_id' - 'id')::text);

  -- ---------------------------------------------------------------- the replay of a creation, after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_voucher_save_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.voucher', v_prev.branch_id);
      if v_prev.created_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;

    -- -------------------------------------------------------------- the header
    if coalesce(jsonb_typeof(p_voucher -> 'direction'), 'null') <> 'null' then
      if jsonb_typeof(p_voucher -> 'direction') = 'string' and (p_voucher ->> 'direction') in ('issue', 'receipt') then
        v_dir := p_voucher ->> 'direction';
        if v_id is not null and v_dir <> v_pre.direction then
          v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'immutable');
        end if;
      else
        v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'invalid');
      end if;
    elsif v_id is null then
      v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'required');
    end if;
    if v_id is not null then
      v_dir := v_pre.direction;
    end if;
    if v_whf then
      if v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_wh.id);
      end if;
    elsif coalesce(jsonb_typeof(p_voucher -> 'warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_voucher -> 'warehouse_id') <> 'string' or (p_voucher ->> 'warehouse_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_voucher -> 'reason_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'reason_id', 'code', 'required');
    elsif jsonb_typeof(p_voucher -> 'reason_id') <> 'string' or (p_voucher ->> 'reason_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'reason_id', 'code', 'invalid');
    else
      select * into v_reason from public.stock_voucher_reasons r
       where r.company_id = p_company_id and r.id = (p_voucher ->> 'reason_id')::uuid for key share;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'reason_id', 'code', 'not_found');
      elsif v_dir is not null and v_reason.direction <> v_dir then
        v_errors := v_errors || jsonb_build_object('field', 'reason_id', 'code', 'wrong_direction');
      elsif not v_reason.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'reason_id', 'code', 'inactive');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_voucher -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_voucher -> 'note') = 'string' and char_length(btrim(p_voucher ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_voucher ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- O32: the document date. Optional ('YYYY-MM-DD', the company's calendar); absent = the day the document is posted. A past date is allowed
    -- (the period of that date must be open when the document posts); a date after today in the company's time zone is not.
    if coalesce(jsonb_typeof(p_voucher -> 'doc_date'), 'null') <> 'null' then
      if jsonb_typeof(p_voucher -> 'doc_date') = 'string' and (p_voucher ->> 'doc_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_dd := (p_voucher ->> 'doc_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
      end if;
      if v_dd is not null and v_dd > (now() at time zone coalesce((select c.timezone from public.companies c where c.id = p_company_id), 'Africa/Khartoum'))::date then
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'future');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_lnote := null;
      v_bno := null; v_exp := null; v_ucb := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'note', 'batch_id', 'batch_no', 'expiry_date', 'unit_cost') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      -- item (FOR KEY SHARE: item_upsert, FOR UPDATE, never changes the item between this read and the line)
      if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      else
        select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid for key share;
        v_itemf := found;
        if not v_itemf then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
        elsif v_item.kind <> 'stock' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
          v_itemf := false;
        end if;
      end if;
      -- unit: one of the item's units, or (absent) its base unit
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        if v_itemf then
          v_unit := v_item.base_unit_id;
          select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          v_factor := coalesce(v_factor, 1);
        end if;
      elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
      elsif v_itemf then
        v_unit := (v_line ->> 'unit_id')::uuid;
        select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
        if v_factor is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
        end if;
      end if;
      -- quantity
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
        v_qty := v_txt::numeric;
        if v_factor is not null then
          v_base := v_qty * v_factor;
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 or v_base <= 0 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
            v_base := null;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      -- O22 / R54: the quantity in the line's unit, and on a whole-only base unit the quantity converted to base
      if v_itemf and v_qty is not null and v_factor is not null then
        v_fx := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
        if v_fx is not null then
          v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
        end if;
      end if;
      -- batch: an issue names an existing batch or none (FEFO at post); a receipt of a tracked item names the batch number and its expiry date
      if v_dir = 'issue' then
        if coalesce(jsonb_typeof(v_line -> 'batch_no'), 'null') <> 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_no', 'code', 'not_allowed');
        end if;
        if coalesce(jsonb_typeof(v_line -> 'expiry_date'), 'null') <> 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'not_allowed');
        end if;
        if coalesce(jsonb_typeof(v_line -> 'unit_cost'), 'null') <> 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_cost', 'code', 'not_allowed');
        end if;
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' and v_itemf then
          if not v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
          elsif jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
          else
            select b.id into v_batch from public.batches b
             where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
            if v_batch is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
            end if;
          end if;
        end if;
      elsif v_dir = 'receipt' then
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_allowed');
        end if;
        if v_itemf then
          if not v_item.track_batches then
            if coalesce(jsonb_typeof(v_line -> 'batch_no'), 'null') <> 'null' then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_no', 'code', 'not_tracked');
            end if;
            if coalesce(jsonb_typeof(v_line -> 'expiry_date'), 'null') <> 'null' then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'not_tracked');
            end if;
          else
            if coalesce(jsonb_typeof(v_line -> 'batch_no'), 'null') = 'null' then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_no', 'code', 'BATCH_REQUIRED');
            elsif jsonb_typeof(v_line -> 'batch_no') in ('string', 'number') and btrim(v_line ->> 'batch_no') <> ''
                  and char_length(btrim(v_line ->> 'batch_no')) <= 60 then
              v_bno := btrim(v_line ->> 'batch_no');
            else
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_no', 'code', 'invalid');
            end if;
            if coalesce(jsonb_typeof(v_line -> 'expiry_date'), 'null') = 'null' then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'required');
            else
              if jsonb_typeof(v_line -> 'expiry_date') = 'string' and (v_line ->> 'expiry_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
                begin
                  v_exp := (v_line ->> 'expiry_date')::date;
                exception when others then
                  v_exp := null;
                end;
              end if;
              if v_exp is null then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'invalid');
              end if;
            end if;
            if v_bno is not null and v_exp is not null then
              select * into v_bt from public.batches b where b.company_id = p_company_id and b.item_id = v_item.id and b.batch_no = v_bno;
              if (found and v_bt.expiry_date is distinct from v_exp)
                 or ((v_seen -> (v_item.id::text || '|' || v_bno)) is not null and (v_seen ->> (v_item.id::text || '|' || v_bno)) <> v_exp::text) then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'conflict');
              end if;
              v_seen := v_seen || jsonb_build_object(v_item.id::text || '|' || v_bno, v_exp::text);
            end if;
          end if;
        end if;
        -- the cost per ENTERED unit (a member who may see costs); stored per base unit
        if coalesce(jsonb_typeof(v_line -> 'unit_cost'), 'null') <> 'null' then
          v_txt := case when jsonb_typeof(v_line -> 'unit_cost') in ('number', 'string') then v_line ->> 'unit_cost' end;
          if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' then
            if v_factor is not null then
              v_ucb := round(v_txt::numeric / v_factor, 10);
            end if;
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_cost', 'code', 'invalid');
          end if;
        end if;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'batch_no', v_bno, 'expiry_date', v_exp,
                                               'unit_id', v_unit, 'factor', trim_scale(v_factor), 'qty', trim_scale(v_qty), 'base_qty', trim_scale(v_base),
                                               'note', v_lnote, 'unit_cost_base', v_ucb);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the document (its row is the first lock), then the number's sequence row
    if v_id is null then
      insert into public.stock_vouchers (company_id, number, direction, status, warehouse_id, branch_id, reason_id, note, doc_date, client_request_id, request_hash,
                                         created_by, updated_by)
      values (p_company_id, private.next_number(p_company_id, v_wh.branch_id, case v_dir when 'issue' then 'iss' else 'add' end), v_dir, 'draft',
              v_wh.id, v_wh.branch_id, v_reason.id, v_note, v_dd, v_req, v_hash, v_uid, v_uid)
      returning * into v_doc;
    else
      select * into v_doc from public.stock_vouchers v where v.company_id = p_company_id and v.id = v_id for update;
      if v_doc.status <> 'draft' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      -- the scope is judged again on the row as locked (a concurrent save may have moved the draft to another branch)
      if v_doc.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'inventory.voucher', v_doc.branch_id);
      end if;
      -- decision E: the editor of a member without cost permission never shows explicit costs, so such an edit would drop them
      if not v_cost and exists (select 1 from public.stock_voucher_line_costs k
                                 where k.company_id = p_company_id and k.voucher_id = v_doc.id and k.unit_cost_base is not null) then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
      end if;
      update public.stock_vouchers v
         set warehouse_id = v_wh.id, branch_id = v_wh.branch_id, reason_id = v_reason.id, note = v_note, doc_date = v_dd, updated_at = now(), updated_by = v_uid
       where v.company_id = p_company_id and v.id = v_id and v.status = 'draft'
       returning * into v_doc;
      delete from public.stock_voucher_line_costs k where k.company_id = p_company_id and k.voucher_id = v_doc.id;
      delete from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id;
    end if;
    insert into public.stock_voucher_lines (company_id, voucher_id, line_no, item_id, unit_id, factor, qty, base_qty, batch_id, batch_no, expiry_date, note)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'factor')::numeric,
           (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'batch_id')::uuid, x ->> 'batch_no', (x ->> 'expiry_date')::date, x ->> 'note'
      from jsonb_array_elements(v_rows) x;
    insert into public.stock_voucher_line_costs (company_id, voucher_id, line_id, unit_cost_base)
    select p_company_id, v_doc.id, l.id, (x ->> 'unit_cost_base')::numeric
      from jsonb_array_elements(v_rows) x
      join public.stock_voucher_lines l on l.company_id = p_company_id and l.voucher_id = v_doc.id and l.line_no = (x ->> 'line_no')::int
     where x ->> 'unit_cost_base' is not null;
    perform private.audit_event(p_company_id, 'stock_voucher_save_draft', 'stock_vouchers', v_doc.id, v_doc.number,
      jsonb_build_object('direction', v_doc.direction, 'reason_id', v_doc.reason_id, 'doc_date', v_doc.doc_date, 'lines', jsonb_array_length(v_rows), 'created', v_id is null));
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'direction', v_doc.direction, 'warehouse_id', v_doc.warehouse_id,
    'branch_id', v_doc.branch_id, 'reason_id', v_doc.reason_id, 'doc_date', v_doc.doc_date, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', l.qty,
                                                           'base_qty', l.base_qty, 'batch_id', l.batch_id, 'batch_no', l.batch_no, 'expiry_date', l.expiry_date)
                                        || case when v_cost and k.unit_cost_base is not null
                                                then jsonb_build_object('unit_cost', trim_scale(round(k.unit_cost_base * l.factor, 6))) else '{}'::jsonb end
                                        order by l.line_no), '[]'::jsonb)
                from public.stock_voucher_lines l
                left join public.stock_voucher_line_costs k on k.company_id = l.company_id and k.line_id = l.id
               where l.company_id = p_company_id and l.voucher_id = v_doc.id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsv_save$;
revoke execute on function public.stock_voucher_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.stock_voucher_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ stock_voucher_cancel
-- A draft only (posted or cancelled => DOCUMENT_NOT_DRAFT {status}). No stock effect, no entry, no period check. p_reason optional, at most 400
-- characters. Permission inventory.voucher + the branch (again on the locked row). Result {id, number, status:'cancelled'}.
-- Errors: INSUFFICIENT_PERMISSION {inventory.voucher}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- VALIDATION_FAILED {reason/invalid}.
create or replace function public.stock_voucher_cancel(p_company_id uuid, p_voucher_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsv_cancel$
declare
  v_uid uuid := auth.uid();
  v_reason text := nullif(btrim(p_reason), '');
  v_pre public.stock_vouchers%rowtype;
  v_doc public.stock_vouchers%rowtype;
begin
  perform private.authorize(p_company_id, 'inventory.voucher');
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.voucher', v_pre.branch_id);
  select * into v_doc from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.voucher', v_doc.branch_id);
  end if;
  update public.stock_vouchers v
     set status = 'cancelled', cancelled_at = now(), cancelled_by = v_uid, cancel_reason = v_reason, updated_at = now()
   where v.company_id = p_company_id and v.id = p_voucher_id and v.status = 'draft'
   returning * into v_doc;
  if not found then
    select v.status into v_pre.status from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
  end if;
  perform private.audit_event(p_company_id, 'stock_voucher_cancel', 'stock_vouchers', v_doc.id, v_doc.number, jsonb_build_object('reason', v_reason));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'cancelled');
end $mzsv_cancel$;
revoke execute on function public.stock_voucher_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.stock_voucher_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ stock_voucher_post
-- draft -> posted, the only step that moves stock (decisions A, E, F). p_request_id per H. Everything is judged now: the warehouse still usable, the
-- reason (active, of the voucher's direction, with a usable account: account_not_mapped / account_invalid), the fiscal period of the document date (decision K: its doc_date, or today; PERIOD_CLOSED),
-- every receipt line's cost (cost_required, naming the lines), batch expiry conflicts, the stock (INSUFFICIENT_STOCK with allow_negative_stock = false, else
-- the NEGATIVE_STOCK warning); nothing is written on any error. An issue line of a batch-tracked item without a batch is allocated FEFO.
-- Result {id, number, status:'posted', direction, warehouse_id, branch_id, reason_id, doc_date (the date used), entry_id (null when nothing has a value), created:false,
-- lines:[{line_id, line_no, item_id, unit_id, qty, base_qty, batch_id, batch_no, expiry_date}], batches:[{line_no, batch_id, base_qty}] (the batch of every
-- move: FEFO splits included), warnings:[{code, line, detail}] [, total_cost (only for inventory.cost.view)]} (+ replayed:true with warnings: null).
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {inventory.voucher.post}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND,
-- DOCUMENT_NOT_DRAFT {status}, DUPLICATE {field:'request_id'}, VALIDATION_FAILED {errors}: request_id (conflict), doc_date (future), warehouse_id (transit | inactive), reason_id
-- (inactive | account_not_mapped | account_invalid), per line {line, field}: unit_cost (cost_required, + item_id), expiry_date (conflict); and what the
-- engine raises: INSUFFICIENT_STOCK {item_id, warehouse_id, batch_id?, available, requested}, PERIOD_CLOSED {date}, EXPIRED_BATCH {batch_id, expiry_date} (FEFO allocation under expired_batch_policy 'block', see decision F).
create or replace function public.stock_voucher_post(p_company_id uuid, p_voucher_id uuid, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsv_post$
declare
  v_uid uuid := auth.uid();
  v_cost boolean;
  v_pre public.stock_vouchers%rowtype;
  v_prev public.stock_vouchers%rowtype;
  v_doc public.stock_vouchers%rowtype;
  v_wh public.warehouses%rowtype;
  v_reason public.stock_voucher_reasons%rowtype;
  v_replay boolean := false;
  v_code text;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  v_today date;
  v_mat timestamptz;                -- the moves' timestamp (O32)
  v_derr jsonb;                     -- the per-line refusals of a back-dated document (O33)
  v_errors jsonb := '[]'::jsonb;
  r record;
  a record;
  v_bt public.batches%rowtype;
  v_bid uuid;
  v_mv jsonb;
  v_w jsonb;
  v_x numeric;
  v_line_total numeric;
  v_total numeric := 0;
  v_warn jsonb := '[]'::jsonb;
  v_entry uuid;
  v_jl jsonb;
  v_desc text;
begin
  perform private.authorize(p_company_id, 'inventory.voucher.post');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  select * into v_pre from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.voucher.post', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_voucher_post:' || p_company_id::text || ':' || p_request_id::text, 0));
    select * into v_prev from public.stock_vouchers v where v.company_id = p_company_id and v.post_request_id = p_request_id;
    if found then
      perform private.authorize(p_company_id, 'inventory.voucher.post', v_prev.branch_id);
      if v_prev.posted_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.id <> p_voucher_id then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the document row lock, then the state
    select * into v_doc from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id for update;
    -- the scope is judged again on the row as locked (a concurrent save may have moved the draft to another branch)
    if v_doc.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'inventory.voucher.post', v_doc.branch_id);
    end if;
    if v_doc.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
    end if;
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id;
    if v_wh.kind = 'transit' or not v_wh.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                   'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end, 'warehouse_id', v_wh.id)))::text;
    end if;
    -- the reason and its account (O26)
    select * into v_reason from public.stock_voucher_reasons x where x.company_id = p_company_id and x.id = v_doc.reason_id for share;
    if not v_reason.is_active then
      v_code := 'inactive';
    elsif v_reason.account_id is null then
      v_code := 'account_not_mapped';
    elsif private.stock_voucher_account_check(p_company_id, v_reason.account_id) is not null then
      v_code := 'account_invalid';
    end if;
    if v_code is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason_id', 'code', v_code)))::text;
    end if;

    -- -------------------------------------------------------------- the items ascending, the fiscal period, then the checks that need the locks
    select array_agg(distinct l.item_id) into v_items from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id;
    perform private.lock_items(v_items);
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_tz := coalesce(v_tz, 'Africa/Khartoum');
    v_today := (v_at at time zone v_tz)::date;
    -- O32: the document date (a draft without one = today). Everything below is dated with it: the moves (a past date: the END of that day in the company's
    -- time zone, so they sort by business date) and the entry. Cost, balances and FEFO are the CURRENT ones (the moving average is never recomputed backwards).
    v_date := coalesce(v_doc.doc_date, v_today);
    if v_date > v_today then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'future')))::text;
    end if;
    -- O33: a back-dated document is refused, per line, on or before the day of the latest posted count that covered the item in the warehouse
    -- (before_count) and before its opening-stock date (before_opening); a date with no fiscal period is doc_date/no_fiscal_period
    v_derr := private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
                (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                   from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id));
    if jsonb_array_length(v_derr) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_derr)::text;
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    -- a back-dated move is stamped at the END of its day (minus a microsecond): it sorts after that day's real moves, ties fall back to the posting time
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;

    if v_doc.direction = 'receipt' then
      for r in select l.id, l.line_no, l.item_id, l.batch_no, l.expiry_date, k.unit_cost_base
                 from public.stock_voucher_lines l
                 left join public.stock_voucher_line_costs k on k.company_id = l.company_id and k.line_id = l.id
                where l.company_id = p_company_id and l.voucher_id = v_doc.id order by l.line_no loop
        -- O27: no explicit cost and no known cost (no item_costs row, or average 0 and no last cost) => the line cannot post, for anybody
        -- (an EARLIER line of the same item with an explicit cost makes the item known for the lines after it: lines post in line order)
        if r.unit_cost_base is null
           and not exists (select 1 from public.item_costs ic
                            where ic.company_id = p_company_id and ic.item_id = r.item_id and (ic.avg_cost_base > 0 or ic.last_cost_base is not null))
           and not exists (select 1 from public.stock_voucher_lines l2 join public.stock_voucher_line_costs k2 on k2.company_id = l2.company_id and k2.line_id = l2.id
                            where l2.company_id = p_company_id and l2.voucher_id = v_doc.id and l2.item_id = r.item_id and l2.line_no < r.line_no
                              and k2.unit_cost_base is not null) then
          v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'unit_cost', 'code', 'cost_required', 'item_id', r.item_id);
        end if;
        if r.batch_no is not null then
          select * into v_bt from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
          if found and v_bt.expiry_date is distinct from r.expiry_date then
            v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'expiry_date', 'code', 'conflict');
          end if;
        end if;
      end loop;
      if jsonb_array_length(v_errors) > 0 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
      end if;
    end if;

    -- -------------------------------------------------------------- the moves; every amount is exactly what the engine returned
    for r in select l.*, k.unit_cost_base from public.stock_voucher_lines l
               left join public.stock_voucher_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.voucher_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_line_total := 0;
      if v_doc.direction = 'issue' then
        if r.batch_id is null then
          -- no batch named: an untracked item is one move without a batch; a tracked one is split FEFO (the earliest expiry first)
          for a in select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, v_doc.warehouse_id, r.item_id, r.base_qty, v_date) f loop
            v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, a.batch_id, - a.base_qty, null,
                      'manual_issue', 'stock_voucher', v_doc.id, r.id, v_mat);
            for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
              v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
            end loop;
            v_line_total := v_line_total - (v_mv ->> 'cost_amount')::numeric;
          end loop;
        else
          v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
                    'manual_issue', 'stock_voucher', v_doc.id, r.id, v_mat);
          for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
            v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
          end loop;
          v_line_total := v_line_total - (v_mv ->> 'cost_amount')::numeric;
        end if;
      else
        v_bid := null;
        if r.batch_no is not null then
          -- an unknown batch number is created now (the item row is locked); a concurrent creator of the same number wins the insert, we read it
          insert into public.batches (company_id, item_id, batch_no, expiry_date, created_by, updated_by)
          values (p_company_id, r.item_id, r.batch_no, r.expiry_date, v_uid, v_uid)
          on conflict (company_id, item_id, batch_no) do nothing;
          select * into v_bt from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
          v_bid := v_bt.id;
          if v_bt.expiry_date is distinct from r.expiry_date then
            raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
              detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('line', r.line_no, 'field', 'expiry_date', 'code', 'conflict')))::text;
          end if;
        end if;
        v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, v_bid, r.base_qty, r.unit_cost_base,
                  'manual_receipt', 'stock_voucher', v_doc.id, r.id, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_line_total := (v_mv ->> 'cost_amount')::numeric;
      end if;
      insert into public.stock_voucher_line_costs (company_id, voucher_id, line_id, cost_amount)
      values (p_company_id, v_doc.id, r.id, v_line_total)
      on conflict (company_id, line_id) do update set cost_amount = excluded.cost_amount;
      v_total := v_total + v_line_total;
    end loop;

    -- ONE entry: exactly the engine's cost_amounts, aggregated (two lines whatever the number of document lines)
    if v_total > 0 then
      v_desc := case v_doc.direction when 'issue' then 'إذن صرف مخزون ' else 'إذن إضافة مخزون ' end || v_doc.number;
      if v_doc.direction = 'issue' then
        v_jl := jsonb_build_array(
          jsonb_build_object('account_id', v_reason.account_id, 'branch_id', v_doc.branch_id, 'debit', v_total, 'memo', v_reason.name_ar),
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_total, 'memo', v_reason.name_ar));
      else
        v_jl := jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'debit', v_total, 'memo', v_reason.name_ar),
          jsonb_build_object('account_id', v_reason.account_id, 'branch_id', v_doc.branch_id, 'credit', v_total, 'memo', v_reason.name_ar));
      end if;
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_voucher', v_doc.id, v_desc, v_jl);
    end if;

    update public.stock_vouchers v
       set status = 'posted', doc_date = v_date, posted_at = v_at, posted_by = v_uid, post_request_id = p_request_id, updated_at = now()
     where v.company_id = p_company_id and v.id = v_doc.id and v.status = 'draft'
     returning * into v_doc;
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
    end if;
    perform private.audit_event(p_company_id, 'stock_voucher_post', 'stock_vouchers', v_doc.id, v_doc.number,
      jsonb_build_object('direction', v_doc.direction, 'reason_id', v_doc.reason_id, 'doc_date', v_doc.doc_date, 'entry_id', v_entry,
                         'lines', (select count(*) from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id)));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_voucher' and e.source_id = v_doc.id;
    if v_cost then
      select coalesce(sum(k.cost_amount), 0) into v_total from public.stock_voucher_line_costs k where k.company_id = p_company_id and k.voucher_id = v_doc.id;
    end if;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'direction', v_doc.direction, 'warehouse_id', v_doc.warehouse_id,
    'branch_id', v_doc.branch_id, 'reason_id', v_doc.reason_id, 'doc_date', v_doc.doc_date, 'entry_id', v_entry, 'created', false,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', l.qty,
                                                           'base_qty', l.base_qty, 'batch_id', l.batch_id, 'batch_no', l.batch_no, 'expiry_date', l.expiry_date)
                                        order by l.line_no), '[]'::jsonb)
                from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'batch_id', m.batch_id, 'base_qty', abs(m.qty)) order by l.line_no, m.created_at, m.id), '[]'::jsonb)
                  from public.stock_moves m join public.stock_voucher_lines l on l.company_id = m.company_id and l.id = m.source_line_id
                 where m.company_id = p_company_id and m.source_type = 'stock_voucher' and m.source_id = v_doc.id and m.batch_id is not null),
    'warnings', case when v_replay then 'null'::jsonb else v_warn end)
    || case when v_cost then jsonb_build_object('total_cost', v_total) else '{}'::jsonb end
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsv_post$;
revoke execute on function public.stock_voucher_post(uuid, uuid, uuid) from public, anon;
grant execute on function public.stock_voucher_post(uuid, uuid, uuid) to authenticated;

-- ================================================================ stock_voucher_list
-- STABLE read (never counted against the caller's rpc budget). p_filters = {direction?, status? (text or array of draft | posted | cancelled), warehouse_id?,
-- branch_id?, reason_id?, item_id? (a voucher with a line of that item), from? / to? ('YYYY-MM-DD', the BUSINESS date: doc_date, or for a draft without one the
-- company-time date of creation; to inclusive),
-- q? (part of the number), limit? (1..500, default 100), offset? (default 0)}. Newest first (business date, created_at, id). Needs inventory.voucher,
-- inventory.voucher.post or inventory.cost.view; only the vouchers of the caller's branches. Result {rows:[{id, number, direction, status, warehouse_id,
-- warehouse_code, warehouse_name_ar, branch_id, branch_name_ar, reason_id, reason_name_ar, reason_name_en, note, doc_date (null on a draft without a date), lines, created_at, created_by, posted_at,
-- posted_by, cancelled_at [, total_cost (posted vouchers; only for inventory.cost.view)]}], has_more, limit, offset, cost_visible}.
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {inventory.voucher}, VALIDATION_FAILED {errors:[{field, code:'invalid'}]}.
create or replace function public.stock_voucher_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mzsv_list$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_f jsonb := case when jsonb_typeof(p_filters) = 'object' then p_filters else '{}'::jsonb end;
  v_cost boolean;
  v_errors jsonb := '[]'::jsonb;
  v_dir text;
  v_status text[];
  v_wh uuid;
  v_br uuid;
  v_reason uuid;
  v_item uuid;
  v_from date;
  v_to date;
  v_q text;
  v_limit int := 100;
  v_off int := 0;
  v_tz text;
  v_e jsonb;
  v_rows jsonb;
  v_n int;
begin
  perform private.authorize(p_company_id, null, null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  if not (v_cost or private.has_permission(p_company_id, 'inventory.voucher') or private.has_permission(p_company_id, 'inventory.voucher.post')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.voucher')::text;
  end if;
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_tz := coalesce(v_tz, 'Africa/Khartoum');

  if coalesce(jsonb_typeof(v_f -> 'direction'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'direction') = 'string' and (v_f ->> 'direction') in ('issue', 'receipt') then v_dir := v_f ->> 'direction';
    else v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'invalid'); end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'status'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'status') = 'string' and (v_f ->> 'status') in ('draft', 'posted', 'cancelled') then
      v_status := array[v_f ->> 'status'];
    elsif jsonb_typeof(v_f -> 'status') = 'array' and jsonb_array_length(v_f -> 'status') between 1 and 3
          and not exists (select 1 from jsonb_array_elements(v_f -> 'status') s where jsonb_typeof(s) <> 'string' or (s #>> '{}') not in ('draft', 'posted', 'cancelled')) then
      select array_agg(s #>> '{}') into v_status from jsonb_array_elements(v_f -> 'status') s;
    else v_errors := v_errors || jsonb_build_object('field', 'status', 'code', 'invalid'); end if;
  end if;
  foreach v_e in array array['{"k":"warehouse_id"}', '{"k":"branch_id"}', '{"k":"reason_id"}', '{"k":"item_id"}']::jsonb[] loop
    if coalesce(jsonb_typeof(v_f -> (v_e ->> 'k')), 'null') <> 'null' then
      if jsonb_typeof(v_f -> (v_e ->> 'k')) = 'string' and (v_f ->> (v_e ->> 'k')) ~* c_uuid then
        case v_e ->> 'k' when 'warehouse_id' then v_wh := (v_f ->> 'warehouse_id')::uuid; when 'branch_id' then v_br := (v_f ->> 'branch_id')::uuid;
                         when 'reason_id' then v_reason := (v_f ->> 'reason_id')::uuid; else v_item := (v_f ->> 'item_id')::uuid; end case;
      else v_errors := v_errors || jsonb_build_object('field', v_e ->> 'k', 'code', 'invalid'); end if;
    end if;
  end loop;
  foreach v_e in array array['{"k":"from"}', '{"k":"to"}']::jsonb[] loop
    if coalesce(jsonb_typeof(v_f -> (v_e ->> 'k')), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_f -> (v_e ->> 'k')) <> 'string' or (v_f ->> (v_e ->> 'k')) !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        if v_e ->> 'k' = 'from' then v_from := (v_f ->> 'from')::date; else v_to := (v_f ->> 'to')::date; end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', v_e ->> 'k', 'code', 'invalid');
      end;
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'q'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'q') = 'string' and char_length(btrim(v_f ->> 'q')) <= 60 then v_q := nullif(btrim(v_f ->> 'q'), '');
    else v_errors := v_errors || jsonb_build_object('field', 'q', 'code', 'invalid'); end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') = 'number' and (v_f ->> 'limit') ~ '^[0-9]{1,3}$' and (v_f ->> 'limit')::int between 1 and 500 then v_limit := (v_f ->> 'limit')::int;
    else v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid'); end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'offset'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'offset') = 'number' and (v_f ->> 'offset') ~ '^[0-9]{1,7}$' then v_off := (v_f ->> 'offset')::int;
    else v_errors := v_errors || jsonb_build_object('field', 'offset', 'code', 'invalid'); end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  with q as (
    select v.*, coalesce(v.doc_date, (v.created_at at time zone v_tz)::date) as eff_date
      from public.stock_vouchers v
     where v.company_id = p_company_id and private.can_access_branch(p_company_id, v.branch_id)
       and (v_dir is null or v.direction = v_dir) and (v_status is null or v.status = any (v_status))
       and (v_wh is null or v.warehouse_id = v_wh) and (v_br is null or v.branch_id = v_br) and (v_reason is null or v.reason_id = v_reason)
       and (v_from is null or coalesce(v.doc_date, (v.created_at at time zone v_tz)::date) >= v_from) and (v_to is null or coalesce(v.doc_date, (v.created_at at time zone v_tz)::date) <= v_to)
       and (v_q is null or v.number ilike '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%')
       and (v_item is null or exists (select 1 from public.stock_voucher_lines l where l.company_id = v.company_id and l.voucher_id = v.id and l.item_id = v_item))
     order by coalesce(v.doc_date, (v.created_at at time zone v_tz)::date) desc, v.created_at desc, v.id desc
     limit v_limit + 1 offset v_off)
  select count(*)::int,
         coalesce(jsonb_agg(
           jsonb_build_object('id', q.id, 'number', q.number, 'direction', q.direction, 'status', q.status, 'warehouse_id', q.warehouse_id,
                              'warehouse_code', w.code, 'warehouse_name_ar', w.name_ar, 'branch_id', q.branch_id, 'branch_name_ar', b.name_ar,
                              'reason_id', q.reason_id, 'reason_name_ar', r.name_ar, 'reason_name_en', r.name_en, 'note', q.note, 'doc_date', q.doc_date,
                              'lines', (select count(*) from public.stock_voucher_lines l where l.company_id = q.company_id and l.voucher_id = q.id),
                              'created_at', q.created_at, 'created_by', q.created_by, 'posted_at', q.posted_at, 'posted_by', q.posted_by,
                              'cancelled_at', q.cancelled_at)
           || case when v_cost and q.status = 'posted'
                   then jsonb_build_object('total_cost', (select coalesce(sum(k.cost_amount), 0) from public.stock_voucher_line_costs k
                                                           where k.company_id = q.company_id and k.voucher_id = q.id)) else '{}'::jsonb end
           order by q.eff_date desc, q.created_at desc, q.id desc) filter (where q.rn <= v_limit), '[]'::jsonb)
    into v_n, v_rows
    from (select q0.*, row_number() over (order by q0.eff_date desc, q0.created_at desc, q0.id desc) as rn from q q0) q
    join public.warehouses w on w.company_id = q.company_id and w.id = q.warehouse_id
    join public.branches b on b.company_id = q.company_id and b.id = q.branch_id
    join public.stock_voucher_reasons r on r.company_id = q.company_id and r.id = q.reason_id;
  return jsonb_build_object('rows', v_rows, 'has_more', v_n > v_limit, 'limit', v_limit, 'offset', v_off, 'cost_visible', v_cost);
end $mzsv_list$;
revoke execute on function public.stock_voucher_list(uuid, jsonb) from public, anon;
grant execute on function public.stock_voucher_list(uuid, jsonb) to authenticated;

-- ================================================================ stock_voucher_get
-- STABLE read: one voucher with its lines, for the editor and the print. Needs inventory.voucher, inventory.voucher.post or inventory.cost.view and the
-- voucher's branch (BRANCH_OUT_OF_SCOPE). Result {voucher:{id, number, direction, status, warehouse_id, warehouse_code, warehouse_name_ar, branch_id,
-- branch_name_ar, reason_id, reason_name_ar, reason_name_en, note, doc_date (null on a draft without a date), created_at, created_by, updated_at, updated_by, posted_at, posted_by, cancelled_at,
-- cancelled_by, cancel_reason, entry_id (posted, with a value)}, lines:[{line_id, line_no, item_id, item_code, item_name_ar, unit_id, unit_name_ar, factor,
-- qty, base_qty, batch_id, batch_no, expiry_date, note, batches:[{batch_id, batch_no, expiry_date, base_qty}] (posted: the batch of every move, FEFO splits
-- included), cost_known (receipt lines: true when the item has a known cost; a flag, no amount) [, unit_cost (explicit, per entered unit), cost_amount
-- (posted)]}], cost_visible [, total_cost (posted)]}. Costs only for inventory.cost.view.
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {inventory.voucher}, BRANCH_OUT_OF_SCOPE, NOT_FOUND.
create or replace function public.stock_voucher_get(p_company_id uuid, p_voucher_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mzsv_get$
declare
  v_cost boolean;
  v_v public.stock_vouchers%rowtype;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, null, null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  if not (v_cost or private.has_permission(p_company_id, 'inventory.voucher') or private.has_permission(p_company_id, 'inventory.voucher.post')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.voucher')::text;
  end if;
  select * into v_v from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, null, v_v.branch_id, false);
  select e.id into v_entry from public.journal_entries e where e.company_id = p_company_id and e.source_type = 'stock_voucher' and e.source_id = v_v.id;
  return jsonb_build_object(
    'voucher', (select jsonb_build_object('id', v.id, 'number', v.number, 'direction', v.direction, 'status', v.status, 'warehouse_id', v.warehouse_id,
                                          'warehouse_code', w.code, 'warehouse_name_ar', w.name_ar, 'branch_id', v.branch_id, 'branch_name_ar', b.name_ar,
                                          'reason_id', v.reason_id, 'reason_name_ar', r.name_ar, 'reason_name_en', r.name_en, 'note', v.note, 'doc_date', v.doc_date,
                                          'created_at', v.created_at, 'created_by', v.created_by, 'updated_at', v.updated_at, 'updated_by', v.updated_by,
                                          'posted_at', v.posted_at, 'posted_by', v.posted_by, 'cancelled_at', v.cancelled_at, 'cancelled_by', v.cancelled_by,
                                          'cancel_reason', v.cancel_reason, 'entry_id', v_entry)
                  from public.stock_vouchers v
                  join public.warehouses w on w.company_id = v.company_id and w.id = v.warehouse_id
                  join public.branches b on b.company_id = v.company_id and b.id = v.branch_id
                  join public.stock_voucher_reasons r on r.company_id = v.company_id and r.id = v.reason_id
                 where v.company_id = p_company_id and v.id = v_v.id),
    'lines', (select coalesce(jsonb_agg(
                jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_code', i.code, 'item_name_ar', i.name_ar,
                                   'unit_id', l.unit_id, 'unit_name_ar', u.name_ar, 'factor', l.factor, 'qty', l.qty, 'base_qty', l.base_qty,
                                   'batch_id', l.batch_id, 'batch_no', coalesce(l.batch_no, ob.batch_no), 'expiry_date', coalesce(l.expiry_date, ob.expiry_date), 'note', l.note,
                                   'batches', case when v_v.status = 'posted' then
                                                (select coalesce(jsonb_agg(jsonb_build_object('batch_id', m.batch_id, 'batch_no', mb.batch_no, 'expiry_date', mb.expiry_date,
                                                                                              'base_qty', m.q) order by mb.expiry_date nulls last, mb.batch_no), '[]'::jsonb)
                                                   from (select sm.batch_id, abs(sum(sm.qty)) as q from public.stock_moves sm
                                                          where sm.company_id = l.company_id and sm.source_type = 'stock_voucher' and sm.source_id = l.voucher_id
                                                            and sm.source_line_id = l.id and sm.batch_id is not null group by sm.batch_id) m
                                                   join public.batches mb on mb.company_id = l.company_id and mb.id = m.batch_id)
                                              else '[]'::jsonb end)
                || case when v_v.direction = 'receipt' then
                     jsonb_build_object('cost_known', exists (select 1 from public.item_costs ic where ic.company_id = l.company_id and ic.item_id = l.item_id
                                                                and (ic.avg_cost_base > 0 or ic.last_cost_base is not null))) else '{}'::jsonb end
                || case when v_cost then
                     jsonb_build_object('unit_cost', case when k.unit_cost_base is not null then trim_scale(round(k.unit_cost_base * l.factor, 6)) end,
                                        'cost_amount', k.cost_amount) else '{}'::jsonb end
                order by l.line_no), '[]'::jsonb)
                from public.stock_voucher_lines l
                join public.items i on i.company_id = l.company_id and i.id = l.item_id
                join public.units u on u.company_id = l.company_id and u.id = l.unit_id
                left join public.batches ob on ob.company_id = l.company_id and ob.id = l.batch_id
                left join public.stock_voucher_line_costs k on k.company_id = l.company_id and k.line_id = l.id
               where l.company_id = p_company_id and l.voucher_id = v_v.id),
    'cost_visible', v_cost)
    || case when v_cost and v_v.status = 'posted'
            then jsonb_build_object('total_cost', (select coalesce(sum(k.cost_amount), 0) from public.stock_voucher_line_costs k
                                                    where k.company_id = p_company_id and k.voucher_id = v_v.id)) else '{}'::jsonb end;
end $mzsv_get$;
revoke execute on function public.stock_voucher_get(uuid, uuid) from public, anon;
grant execute on function public.stock_voucher_get(uuid, uuid) to authenticated;

-- ================================================================ unit_upsert (latest earlier body: 20261218000012)
-- Same body; the open-fraction query (O22 / R54) also reads the lines of DRAFT vouchers (marked SV-a): a voucher draft holds a quantity in its unit and
-- in the base unit of its item like a write-off draft.
create or replace function public.unit_upsert(p_company_id uuid, p_unit jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mz12_unit_upsert$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.units%rowtype;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
  v_frac boolean;                                   -- T003 9c (O22)
  v_docs jsonb;                                     -- T003 9c (O22)
  v_bal int;                                        -- T003 9c (O22)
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
    v_frac := false;                                -- T003 9c (O22)
  else
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := v_cur.is_active;
    v_frac := v_cur.allows_fractions;               -- T003 9c (O22)
  end if;

  if v_new or p_unit ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_unit -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_unit ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_unit -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_unit ->> 'name_en'), '');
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
  -- T003 9c (O22)
  if p_unit ? 'allows_fractions' then
    if jsonb_typeof(p_unit -> 'allows_fractions') = 'boolean' then
      v_frac := (p_unit ->> 'allows_fractions')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'allows_fractions', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.units u where u.company_id = p_company_id and lower(private.trim_ws(u.name_ar)) = lower(v_name_ar) and u.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id
                where iu.company_id = p_company_id and iu.unit_id = v_id and i.is_active)
       or exists (select 1 from public.items i where i.company_id = p_company_id and i.base_unit_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
  end if;
  -- T003 9c (O22): turning fractions off is refused while a fractional quantity of the unit is open: a line of an open document (transfer draft or
  -- sent, write-off draft, count in progress or submitted; a count is in the item's base unit) or a balance of an item whose base unit it is.
  -- The unit row is locked above (for update) and every quantity path reads the flags through private.qty_fraction_check, which takes the row
  -- for share before it accepts a fraction, so a save that is adding a fraction either committed before this check (and is seen) or waits
  -- and then sees the flag off. The O22/R54 rule is written four times: private.qty_fraction_check, BACKFILL T003-12, GUARD T003-12 and here (the
  -- set-based ones cannot call the helper per row cheaply): a change to the rule is made in all four.
  if not v_new and v_cur.allows_fractions and not v_frac then
    with q as (
      select t.number as doc, l.item_id, l.unit_id, l.qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.unit_id = v_id

      union all
      select a.number, l.item_id, l.unit_id, l.qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
       where a.company_id = p_company_id and a.status = 'draft' and l.unit_id = v_id
      union all
      select v.number, l.item_id, l.unit_id, l.qty                                                                   -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
       where v.company_id = p_company_id and v.status = 'draft' and l.unit_id = v_id
      -- R54: the BASE quantity of open lines of items based on this unit, whatever unit the line was entered in
      union all
      select t.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select a.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where a.company_id = p_company_id and a.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select v.number, l.item_id, i.base_unit_id, l.base_qty                                                         -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where v.company_id = p_company_id and v.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select k.number, l.item_id, i.base_unit_id, l.counted_qty
        from public.stock_counts k join public.stock_count_lines l on l.company_id = k.company_id and l.count_id = k.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and i.base_unit_id = v_id and l.counted_qty is not null
      union all
      select null, sb.item_id, i.base_unit_id, sb.qty
        from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0),
    f as (
      select q.* from q join public.items i on i.company_id = p_company_id and i.id = q.item_id
       where q.qty <> trunc(q.qty) and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
    select (select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) from (select distinct f.doc from f where f.doc is not null order by f.doc limit 20) d),
           (select count(distinct f.item_id)::int from f where f.doc is null)
      into v_docs, v_bal;
    if jsonb_array_length(v_docs) > 0 or v_bal > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'documents', v_docs, 'balances', v_bal)::text;
    end if;
    -- T003 9c (R52): nor while the unit is the base of an item with a non-integer factor (that item's balance in the unit may be fractional);
    -- item_upsert takes this row FOR SHARE before it accepts such a factor, so the two never pass each other
    select coalesce(jsonb_agg(x.code order by x.code), '[]'::jsonb) into v_docs
      from (select distinct i.code from public.items i
              join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
             where i.company_id = p_company_id and i.base_unit_id = v_id and iu.factor <> trunc(iu.factor)
             order by i.code limit 20) x;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractional_factors', 'items', v_docs)::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.units (company_id, name_ar, name_en, is_active, allows_fractions, created_by, updated_by)   -- T003 9c (O22): allows_fractions
      values (p_company_id, v_name_ar, v_name_en, v_active, v_frac, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.units u
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, allows_fractions = v_frac,   -- T003 9c (O22)
             updated_at = now(), updated_by = auth.uid()
       where u.company_id = p_company_id and u.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active, 'allows_fractions', v_frac,   -- T003 9c (O22)
                            'created', v_new);
end $mz12_unit_upsert$;

-- ================================================================ item_upsert (latest earlier body: 20261218000012)
-- Same body; the open-documents list that holds an item's stock identity (base unit, batch tracking, weighed flag, kind) also names DRAFT vouchers
-- (marked SV-a).
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_item_upsert$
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
  v_ref_active boolean;               -- T003 Task 8 (R39 m-2): is the category / unit a NEW reference active
  v_field text;                       -- final fix wave (I-1 / M-1): the stock-identity field that changes
  v_docs jsonb;                       -- final fix wave (I-1): the open documents that hold the item
  v_scale_bad boolean := false;       -- final fix wave (I-4): the scale code itself is wrong (no extra 'required')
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
    -- final fix wave (I-4): the invisible characters at the ends go (private.trim_ws, as the import); one left inside => invalid_chars
    if jsonb_typeof(p_item -> 'code') = 'string' then v_code := private.trim_ws(p_item ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid_chars');
    end if;
  end if;
  if v_new or p_item ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_item -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_item ->> 'name_ar'); end if;   -- I-4
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_item -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_item ->> 'name_en'), '');   -- I-4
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
      v_scale := private.trim_ws(p_item ->> 'scale_code');   -- I-4
      if v_scale ~ '[^\u0001-\u007f]' then
        -- I-4: Arabic-Indic / Persian digits or a mark inside: invalid_chars, as the import says
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid_chars');
        v_scale := null; v_scale_bad := true;
      elsif v_scale !~ '^[0-9]{1,12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
        v_scale := null; v_scale_bad := true;
      else
        -- canonical form: '00123' and '123' are the same scale code (the scale's item-code field is compared as a number)
        v_scale := regexp_replace(v_scale, '^0+(?=[0-9])', '');
      end if;
    elsif jsonb_typeof(p_item -> 'scale_code') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
      v_scale_bad := true;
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
          -- T003 Task 8 (R39 m-2): a NEW reference to an inactive category is refused; the row is locked FOR SHARE so that a deactivation
          -- (item_category_upsert takes it FOR UPDATE) waits for this transaction and then finds the item (IN_USE), or has committed and is seen here
          if v_tmp is distinct from v_cur.category_id then
            select c.is_active into v_ref_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'inactive');
            end if;
          end if;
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
          -- T003 Task 8 (R39 m-2), as the category above (unit_upsert locks the row FOR UPDATE). A unit the item ALREADY holds in item_units is
          -- not a new reference (round 2): making it the base unit is allowed even when it has been deactivated since.
          if v_tmp is distinct from v_cur.base_unit_id
             and not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_cur.id and iu.unit_id = v_tmp) then
            select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'inactive');
            end if;
          end if;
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

  -- cross-field rules (I-4: a scale code already refused as invalid / invalid_chars adds no 'required')
  if v_scale_bad then
    null;
  elsif v_weighed and v_scale is null then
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
                -- T003 Task 8 (R39 m-2): a unit the item does not have yet must be active (locked FOR SHARE, as above)
                if not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                  select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
                  if not v_ref_active then
                    v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'inactive');
                  end if;
                end if;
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
          -- T003 9c (R52): a factor that is not a whole number makes part of a base unit, so the base unit must take fractions (else a count in
          -- the base unit could not record the balance); the answer is to make the smallest unit the base. This also refuses moving the item to
          -- a whole-only base while it keeps such a factor (the payload's factors are relative to the new base). The base unit row is taken FOR
          -- SHARE, so unit_upsert (FOR UPDATE, then it looks for such factors) and this save never pass each other.
          elsif v_factor is not null and v_factor <> trunc(v_factor) and v_base is not null
                and not coalesce((select u.allows_fractions from public.units u where u.company_id = p_company_id and u.id = v_base for share), false) then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'fraction_base');
          end if;
          -- barcodes: this unit's complete set (key present), each unique in the payload
          if v_e ? 'barcodes' then
            if jsonb_typeof(v_e -> 'barcodes') <> 'array' or jsonb_array_length(v_e -> 'barcodes') > 20 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes', v_i), 'code', 'invalid');
            else
              v_bcs := '[]'::jsonb;
              for v_b, v_j in select b.value, (b.ordinality - 1)::int from jsonb_array_elements(v_e -> 'barcodes') with ordinality b loop
                v_txt := null;
                -- final fix wave (I-4): explicit code points, not the collation: a blank or a control inside (or a length outside 1..64) is
                -- invalid; any other character outside printable ASCII (Arabic-Indic digits, marks) is invalid_chars, as the import says
                if jsonb_typeof(v_b) = 'string' then v_txt := private.trim_ws(v_b #>> '{}'); end if;
                if v_txt is null or v_txt = '' or char_length(v_txt) > 64 or v_txt ~ '[\u0001-\u0020\u007f]' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid');
                elsif v_txt !~ '^[\u0021-\u007e]+$' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid_chars');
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
    -- final fix wave (M-1): nor may is_weighed be cleared: a weighed item on a whole-only base legitimately holds up to 3 decimals
    if v_track is distinct from v_cur.track_batches or v_base is distinct from v_cur.base_unit_id
       or (v_cur.kind = 'stock' and v_kind <> 'stock') or (v_cur.is_weighed and not v_weighed) then
      v_field := case when v_track is distinct from v_cur.track_batches then 'track_batches'
                      when v_base is distinct from v_cur.base_unit_id then 'base_unit_id'
                      when v_cur.is_weighed and not v_weighed then 'is_weighed' else 'kind' end;
      -- public.stock_moves comes with Task 3; until then no item has moves
      if to_regclass('public.stock_moves') is not null then
        execute 'select exists (select 1 from public.stock_moves m where m.company_id = $1 and m.item_id = $2)'
          into v_moves using p_company_id, v_id;
      end if;
      if v_moves then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'has_moves')::text;
      end if;
      -- final fix wave (I-1): an OPEN document holds quantities of the item in its current base unit (a transfer draft or a sent transfer, a
      -- write-off draft, a count in progress or submitted, which holds its items in stock_count_open_items), so it holds the stock identity
      -- like a move: a new base would re-scale them, and the other three would change how they post. The item row is locked FOR UPDATE above
      -- (the item first, as everywhere); every document writer takes the item row FOR KEY SHARE when it reads the item (and the line insert
      -- references it), so a save either committed before this check (and is seen here) or waits for this answer and reads the new row.
      select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
        from (select distinct x.doc from (
                select t.number as doc
                  from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
                 where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.item_id = v_id
                union all
                select a.number
                  from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
                 where a.company_id = p_company_id and a.status = 'draft' and l.item_id = v_id
                union all
                select v.number                                                                                      -- SV-a
                  from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
                 where v.company_id = p_company_id and v.status = 'draft' and l.item_id = v_id
                union all
                select k.number
                  from public.stock_count_open_items o join public.stock_counts k on k.company_id = o.company_id and k.id = o.count_id
                 where o.company_id = p_company_id and o.item_id = v_id) x
              order by x.doc limit 20) d;
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'documents', v_docs)::text;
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
end $mz12_item_upsert$;

-- ================================================================ O33: private.stock_doc_date_errors
-- The refusals of a BACK-dated document (p_date before today in the company's time zone), for the lines [{line, item_id}] of a document in one warehouse.
-- Returns a jsonb array of VALIDATION_FAILED errors, empty when none (always empty for a document dated today): a date with no fiscal period (one error
-- {field:'doc_date', code:'no_fiscal_period'}, nothing else is judged); then per line {line, field:'doc_date', code:'before_count', count_id, count_number,
-- count_date} when p_date is on or before the day (company zone) a POSTED count of the warehouse that covered the item (a line with a counted quantity: an
-- uncounted line is skipped by the count post and adjusted nothing) was posted, the latest such count being named; and {line, field:'doc_date',
-- code:'before_opening', opening_date} when p_date is before the date of an opening move of the item in the warehouse that was not undone. Called under the
-- item locks of the posting RPC (a count post takes them too), before the period check. Cost per call: per line, the item's count lines through
-- stock_count_lines_item_batch_idx (company, item) joined to stock_counts by its primary key and filtered on warehouse / status / posted_at (the partial
-- index below lets the planner start from the warehouse's posted counts instead, whichever is cheaper), and one probe through stock_moves_opening_item_idx;
-- it runs only for back-dated documents.
create index stock_counts_posted_idx on public.stock_counts (company_id, warehouse_id, posted_at) where status = 'posted';
create or replace function private.stock_doc_date_errors(p_company uuid, p_warehouse uuid, p_date date, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tz text;
  v_errors jsonb;
begin
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company;
  v_tz := coalesce(v_tz, 'Africa/Khartoum');
  if p_date is null or p_date >= (now() at time zone v_tz)::date then
    return '[]'::jsonb;
  end if;
  if not exists (select 1 from public.fiscal_periods f where f.company_id = p_company and f.start_date <= p_date and f.end_date >= p_date)
     and private.ensure_fiscal_year(p_company, p_date) is null then
    return jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'no_fiscal_period'));
  end if;
  select coalesce(jsonb_agg(q.e order by (q.e ->> 'line')::int, q.e ->> 'code'), '[]'::jsonb) into v_errors
    from (
      select jsonb_build_object('line', x.line, 'field', 'doc_date', 'code', 'before_count', 'count_id', k.id, 'count_number', k.number,
                                'count_date', (k.posted_at at time zone v_tz)::date) as e
        from jsonb_to_recordset(p_lines) as x(line int, item_id uuid)
        cross join lateral (
          select kk.id, kk.number, kk.posted_at
            from public.stock_count_lines cl
            join public.stock_counts kk on kk.company_id = cl.company_id and kk.id = cl.count_id
           where cl.company_id = p_company and cl.item_id = x.item_id and cl.counted_qty is not null
             and kk.warehouse_id = p_warehouse and kk.status = 'posted'
             and kk.posted_at >= (p_date::timestamp at time zone v_tz)
           order by kk.posted_at desc, kk.id desc limit 1) k
      union all
      select jsonb_build_object('line', x.line, 'field', 'doc_date', 'code', 'before_opening', 'opening_date', o.d) as e
        from jsonb_to_recordset(p_lines) as x(line int, item_id uuid)
        cross join lateral (
          select max((m.move_date at time zone v_tz)::date) as d
            from public.stock_moves m
           where m.company_id = p_company and m.item_id = x.item_id and m.warehouse_id = p_warehouse and m.move_type = 'opening'
             and not exists (select 1 from public.stock_moves r where r.company_id = m.company_id and r.move_type = 'opening_reversal' and r.source_line_id = m.id)) o
       where o.d is not null and p_date < o.d) q;
  return v_errors;
end $$;
revoke execute on function private.stock_doc_date_errors(uuid, uuid, date, jsonb) from public, anon, authenticated;

-- ================================================================ O32: the document date of the documents of earlier tasks
-- Owner decision O32 (2026-12-04): stock documents accept a past date. The column is named doc_date everywhere (payload field and column); a transfer has
-- two business dates: doc_date = the SEND date and receive_date = the receive date. The tables of production carry no posted stock document yet (no
-- stock moves), but every existing row is made consistent anyway: a posted / sent / received document gets the company-time date of its real timestamp.
-- A draft has no date until it is saved with one (null = the day it is posted / sent). Audit rows keep the real timestamps (posted_at, sent_at, ...).
alter table public.stock_adjustments add column doc_date date;
alter table public.stock_transfers add column doc_date date;
alter table public.stock_transfers add column receive_date date;
alter table public.stock_adjustments disable trigger audit_stock_adjustments;
alter table public.stock_transfers disable trigger audit_stock_transfers;
update public.stock_adjustments a
   set doc_date = (a.posted_at at time zone coalesce((select c.timezone from public.companies c where c.id = a.company_id), 'Africa/Khartoum'))::date
 where a.posted_at is not null;
update public.stock_transfers t
   set doc_date = (t.sent_at at time zone coalesce((select c.timezone from public.companies c where c.id = t.company_id), 'Africa/Khartoum'))::date,
       receive_date = case when t.received_at is not null
                           then (t.received_at at time zone coalesce((select c.timezone from public.companies c where c.id = t.company_id), 'Africa/Khartoum'))::date end
 where t.sent_at is not null;
alter table public.stock_adjustments enable trigger audit_stock_adjustments;
alter table public.stock_transfers enable trigger audit_stock_transfers;
alter table public.stock_adjustments add constraint stock_adjustments_doc_date_chk check (posted_at is null or doc_date is not null);
alter table public.stock_transfers add constraint stock_transfers_doc_date_chk check (sent_at is null or doc_date is not null);
alter table public.stock_transfers add constraint stock_transfers_receive_date_chk
  check ((received_at is null) = (receive_date is null) and (receive_date is null or receive_date >= doc_date));

-- ================================================================ stock_adjustment_save_draft (O32; latest earlier body: 20261218000012)
-- Added: the optional payload field doc_date (stored on the draft, part of the content hash, returned). Everything else is the earlier body.
create or replace function public.stock_adjustment_save_draft(p_company_id uuid, p_adjustment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_write_off_save$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_note text;
  v_reason text;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_pre public.stock_adjustments%rowtype;
  v_prev public.stock_adjustments%rowtype;
  v_doc public.stock_adjustments%rowtype;
  v_lines jsonb;
  v_line jsonb;
  v_i int := 0;
  v_txt text;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_batch uuid;
  v_lreason text;
  v_lnote text;
  v_n0 int;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_chash text;
  v_same boolean := false;
  v_replay boolean := false;
  v_dd date;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape
  if p_adjustment is null or jsonb_typeof(p_adjustment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_adjustment) k loop
    if v_k not in ('id', 'request_id', 'warehouse_id', 'reason', 'note', 'doc_date', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_adjustment -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'request_id') = 'string' and (p_adjustment ->> 'request_id') ~* c_uuid then
      v_req := (p_adjustment ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'id') = 'string' and (p_adjustment ->> 'id') ~* c_uuid then
      v_id := (p_adjustment ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_adjustment -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the stored draft's branch, the new warehouse's branch
  if v_id is not null then
    select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = v_id and a.kind = 'write_off';
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);
  end if;
  if jsonb_typeof(p_adjustment -> 'warehouse_id') = 'string' and (p_adjustment ->> 'warehouse_id') ~* c_uuid then
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_adjustment ->> 'warehouse_id')::uuid;
    v_whf := found;
  end if;
  if v_whf then
    perform private.authorize(p_company_id, 'inventory.transfer', v_wh.branch_id);
  end if;
  v_hash := md5((p_adjustment - 'request_id' - 'id')::text);

  -- ---------------------------------------------------------------- the replay of a creation, after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_save_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.created_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;

    -- -------------------------------------------------------------- the header
    if v_whf then
      if v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_adjustment -> 'warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'warehouse_id') <> 'string' or (p_adjustment ->> 'warehouse_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_adjustment -> 'reason'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'reason') = 'string' and (p_adjustment ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
      v_reason := p_adjustment ->> 'reason';
    else
      v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
    end if;
    if coalesce(jsonb_typeof(p_adjustment -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_adjustment -> 'note') = 'string' and char_length(btrim(p_adjustment ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_adjustment ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- O32: the document date. Optional ('YYYY-MM-DD', the company's calendar); absent = the day the document is posted. A past date is allowed
    -- (the period of that date must be open when the document posts); a date after today in the company's time zone is not.
    if coalesce(jsonb_typeof(p_adjustment -> 'doc_date'), 'null') <> 'null' then
      if jsonb_typeof(p_adjustment -> 'doc_date') = 'string' and (p_adjustment ->> 'doc_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_dd := (p_adjustment ->> 'doc_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
      end if;
      if v_dd is not null and v_dd > (now() at time zone coalesce((select c.timezone from public.companies c where c.id = p_company_id), 'Africa/Khartoum'))::date then
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'future');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_lreason := v_reason; v_lnote := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'batch_id', 'reason', 'note') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      -- item
      if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      else
        select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid
           for key share;   -- final fix wave (I-1): item_upsert (FOR UPDATE) never changes the item between this read and the line
        v_itemf := found;
        if not v_itemf then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
        elsif v_item.kind <> 'stock' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
          v_itemf := false;
        end if;
      end if;
      -- unit: one of the item's units, or (absent) its base unit
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        if v_itemf then
          v_unit := v_item.base_unit_id;
          select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          v_factor := coalesce(v_factor, 1);
        end if;
      elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
      elsif v_itemf then
        v_unit := (v_line ->> 'unit_id')::uuid;
        select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
        if v_factor is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
        end if;
      end if;
      -- quantity
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
        v_qty := v_txt::numeric;
        if v_factor is not null then
          v_base := v_qty * v_factor;
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 or v_base <= 0 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
            v_base := null;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      -- T003 9c (O22) / R54: the quantity in the line's unit, and on a whole-only base unit the quantity converted to base
      if v_itemf and v_qty is not null and v_factor is not null then
        v_fx := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
        if v_fx is not null then
          v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
        end if;
      end if;
      -- batch
      if v_itemf then
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        elsif jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
        else
          select b.id into v_batch from public.batches b
           where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
          if v_batch is null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
        end if;
      end if;
      -- the line's own reason (optional override) and note
      if coalesce(jsonb_typeof(v_line -> 'reason'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'reason') = 'string' and (v_line ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
          v_lreason := v_line ->> 'reason';
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'reason', 'code', 'invalid');
        end if;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      if v_lreason = 'other' and v_lnote is null and v_note is null
         and not exists (select 1 from jsonb_array_elements(v_errors) e where (e ->> 'line')::int = v_i and e ->> 'field' = 'note') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'required');
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', trim_scale(v_factor),
                                               'qty', trim_scale(v_qty), 'base_qty', trim_scale(v_base), 'reason', v_lreason, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- the normalised content (E2): what an approver sees; scale-trimmed numbers, so 2 and 2.0 are the same content
    v_chash := md5((jsonb_build_object('warehouse_id', v_wh.id, 'reason', v_reason, 'note', v_note, 'lines', v_rows)
                    || case when v_dd is not null then jsonb_build_object('doc_date', v_dd) else '{}'::jsonb end)::text);   -- O32: a date is part of the content (a new version)

    -- -------------------------------------------------------------- the document (its row is the first lock), then the number's sequence row
    if v_id is null then
      insert into public.stock_adjustments (company_id, number, kind, status, warehouse_id, branch_id, reason, note, doc_date, makers, client_request_id, request_hash,
                                            content_hash, created_by, updated_by)
      values (p_company_id, private.next_number(p_company_id, v_wh.branch_id, 'adj'), 'write_off', 'draft', v_wh.id, v_wh.branch_id, v_reason, v_note, v_dd,
              array[v_uid], v_req, v_hash, v_chash, v_uid, v_uid)
      returning * into v_doc;
    else
      select * into v_doc from public.stock_adjustments a where a.company_id = p_company_id and a.id = v_id for update;
      if v_doc.status <> 'draft' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_doc.content_hash is not distinct from v_chash then
        v_same := true;                                  -- E2: an identical save changes nothing (no version, no maker, no audit row)
      else
        update public.stock_adjustments a
           set warehouse_id = v_wh.id, branch_id = v_wh.branch_id, reason = v_reason, note = v_note, doc_date = v_dd,
               makers = case when v_uid = any (a.makers) then a.makers else array_append(a.makers, v_uid) end,
               version = a.version + 1, content_hash = v_chash,
               updated_at = now(), updated_by = v_uid
         where a.company_id = p_company_id and a.id = v_id and a.status = 'draft'
         returning * into v_doc;
        delete from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
      end if;
    end if;
    if not v_same then
      insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason, note)
      select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
             (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'reason', x ->> 'note'
        from jsonb_array_elements(v_rows) x;
      perform private.audit_event(p_company_id, 'stock_adjustment_save_draft', 'stock_adjustments', v_doc.id, v_doc.number,
        jsonb_build_object('reason', v_doc.reason, 'doc_date', v_doc.doc_date, 'lines', jsonb_array_length(v_rows), 'created', v_id is null, 'version', v_doc.version));
    end if;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'warehouse_id', v_doc.warehouse_id,
    'reason', v_doc.reason, 'doc_date', v_doc.doc_date, 'version', v_doc.version, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_write_off_save$;

-- ================================================================ stock_adjustment_post (O32; latest earlier body: 20261218000010)
-- Added: the draft's doc_date (absent = today) is the date of the moves and of the entry; refused when in the future (VALIDATION_FAILED doc_date/future) or
-- when its period is closed (PERIOD_CLOSED, as before); the posted row keeps it. posted_at stays the real timestamp. Everything else is the earlier body.
create or replace function public.stock_adjustment_post(p_company_id uuid, p_adjustment_id uuid, p_approval jsonb default null, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_role text;
  v_pre public.stock_adjustments%rowtype;
  v_prev public.stock_adjustments%rowtype;
  v_doc public.stock_adjustments%rowtype;
  v_wh public.warehouses%rowtype;
  v_replay boolean := false;
  v_approver uuid;
  v_self boolean := false;
  v_au uuid;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  v_today date;
  v_mat timestamptz;                -- the moves' timestamp (O32)
  v_derr jsonb;                     -- the per-line refusals of a back-dated document (O33)
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_x numeric;
  v_warn jsonb := '[]'::jsonb;
  v_loss numeric := 0;
  v_entry uuid;
  v_jl jsonb;
begin
  v_member := private.authorize(p_company_id, 'inventory.transfer');
  select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id and a.kind = 'write_off';
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_post:' || p_company_id::text || ':' || p_request_id::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.post_request_id = p_request_id;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.posted_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.id <> p_adjustment_id then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the document row lock, then the state
    select * into v_doc from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id for update;
    -- final fix wave (I-2): the scope is judged again on the row as locked (a concurrent save may have moved the draft to another
    -- branch); the own-session approval below relies on it
    if v_doc.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'inventory.transfer', v_doc.branch_id);
    end if;
    if v_doc.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
    end if;
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id;
    if v_wh.kind = 'transit' or not v_wh.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                   'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end)))::text;
    end if;

    -- -------------------------------------------------------------- the approval (E): an approver who holds inventory.adjust, covers the branch, is no maker
    -- a supplied token is ALWAYS verified, consumed and recorded first; the owner exception applies only when no token is given (R37 m-3)
    select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
    if p_approval is not null and jsonb_typeof(p_approval) = 'object' and coalesce(p_approval ->> 'token', '') <> '' then
      -- E2 / R38: the context is built HERE from the version read under the row lock: a token issued for another version simply does not match
      v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                      jsonb_build_object('type', 'stock_write_off', 'id', v_doc.id, 'reason', 'post-v' || v_doc.version));
      select m.user_id into v_au from public.company_members m where m.company_id = p_company_id and m.id = v_approver;
      if v_au = any (v_doc.makers) then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off')::text;
      end if;
      if not exists (select 1 from public.company_members m
                      where m.company_id = p_company_id and m.id = v_approver
                        and (m.all_branches or exists (select 1 from public.member_branches mb
                                                        where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_doc.branch_id))) then
        raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
      end if;
    else
      if v_role = 'owner' and v_uid = any (v_doc.makers) then
        v_self := true;                                    -- O16: the owner approves the draft he made
      elsif v_uid = any (v_doc.makers) or not private.has_permission(p_company_id, 'inventory.adjust') then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off')::text;
      end if;
      v_approver := v_member;                              -- the caller's own scope over the branch was checked above, on the locked row
      -- E2: the own session approves the version it saw
      if p_approval is null or jsonb_typeof(p_approval) <> 'object'
         or jsonb_typeof(p_approval -> 'version') is distinct from 'number'
         or (p_approval -> 'version')::text !~ '^[1-9][0-9]{0,8}$' or (p_approval -> 'version')::text::int <> v_doc.version then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'version', 'code', 'stale')))::text;
      end if;
    end if;
    perform set_config('mizan.approver_id', v_approver::text, true);

    -- -------------------------------------------------------------- the items ascending, the fiscal period, then the engine
    select array_agg(distinct l.item_id) into v_items from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
    perform private.lock_items(v_items);
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_tz := coalesce(v_tz, 'Africa/Khartoum');
    v_today := (v_at at time zone v_tz)::date;
    -- O32: the document date (a draft without one = today): the moves and the entry carry it; cost, balances and sufficiency are the CURRENT ones
    v_date := coalesce(v_doc.doc_date, v_today);
    if v_date > v_today then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'future')))::text;
    end if;
    -- O33: a back-dated document is refused, per line, on or before the day of the latest posted count that covered the item in the warehouse
    -- (before_count) and before its opening-stock date (before_opening); a date with no fiscal period is doc_date/no_fiscal_period
    v_derr := private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
                (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                   from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id));
    if jsonb_array_length(v_derr) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_derr)::text;
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;   -- the end of the day (see the voucher post)

    for r in select l.* from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
                'write_off', 'stock_adjustment', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_x := - (v_mv ->> 'cost_amount')::numeric;          -- exactly what the engine returned
      insert into public.stock_adjustment_line_costs (company_id, adjustment_id, line_id, cost_amount) values (p_company_id, v_doc.id, r.id, v_x);
      v_loss := v_loss + v_x;
    end loop;

    -- ONE entry: exactly the engine's cost_amounts, aggregated (two lines whatever the number of document lines)
    if v_loss > 0 then
      v_jl := jsonb_build_array(
        jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.branch_id, 'debit', v_loss, 'memo', 'إتلاف وهالك مخزون'),
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_loss, 'memo', 'إتلاف وهالك مخزون'));
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_adjustment', v_doc.id, 'إتلاف مخزون ' || v_doc.number, v_jl);
    end if;

    update public.stock_adjustments a
       set status = 'posted', doc_date = v_date, posted_at = v_at, posted_by = v_uid, approved_by = v_approver, self_approved = v_self,
           post_request_id = p_request_id, updated_at = now()
     where a.company_id = p_company_id and a.id = v_doc.id and a.status = 'draft'
     returning * into v_doc;
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
    end if;
    perform private.audit_event(p_company_id, 'stock_adjustment_post', 'stock_adjustments', v_doc.id, v_doc.number,
      jsonb_build_object('reason', v_doc.reason, 'doc_date', v_doc.doc_date, 'lines', (select count(*) from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
                         'entry_id', v_entry, 'approved_by_member', v_approver, 'self_approved', v_self, 'made_by_users', to_jsonb(v_doc.makers),
                         'version', v_doc.version));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_adjustment' and e.source_id = v_doc.id;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'warehouse_id', v_doc.warehouse_id,
    'reason', v_doc.reason, 'doc_date', v_doc.doc_date, 'version', v_doc.version, 'entry_id', v_entry, 'created', false,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', case when v_replay then 'null'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;

-- ================================================================ stock_transfer_save_draft (O32; latest earlier body: 20261218000012)
-- Added: the optional payload field doc_date = the SEND date (absent = the day the transfer is sent), stored on the draft and returned.
create or replace function public.stock_transfer_save_draft(p_company_id uuid, p_transfer jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_transfer_save$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_staged boolean := false;
  v_note text;
  v_cur public.stock_transfers%rowtype;
  v_prev public.stock_transfers%rowtype;
  v_sw public.warehouses%rowtype;
  v_dw public.warehouses%rowtype;
  v_swf boolean := false;
  v_dwf boolean := false;
  v_lines jsonb;
  v_line jsonb;
  v_i int := 0;
  v_txt text;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_batch uuid;
  v_bt boolean;
  v_lnote text;
  v_seen text[] := '{}';
  v_key text;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_replay boolean := false;
  v_created boolean := false;
  v_number text;
  v_auto boolean;
  v_n0 int;
  v_dd date;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape (header only)
  if p_transfer is null or jsonb_typeof(p_transfer) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'transfer', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_transfer) k loop
    if v_k not in ('id', 'request_id', 'source_warehouse_id', 'dest_warehouse_id', 'note', 'staged', 'doc_date', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_transfer -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_transfer -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_transfer ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_transfer -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_transfer -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_transfer ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_transfer -> 'staged'), 'null') <> 'null' then
    if jsonb_typeof(p_transfer -> 'staged') = 'boolean' then
      v_staged := (p_transfer ->> 'staged')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'staged', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_transfer -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the warehouses named, their branches' scope, the stored draft
  if jsonb_typeof(p_transfer -> 'source_warehouse_id') = 'string' then
    begin
      select * into v_sw from public.warehouses w where w.company_id = p_company_id and w.id = (p_transfer ->> 'source_warehouse_id')::uuid;
      v_swf := found;
    exception when others then
      v_swf := false;
    end;
  end if;
  if jsonb_typeof(p_transfer -> 'dest_warehouse_id') = 'string' then
    begin
      select * into v_dw from public.warehouses w where w.company_id = p_company_id and w.id = (p_transfer ->> 'dest_warehouse_id')::uuid;
      v_dwf := found;
    exception when others then
      v_dwf := false;
    end;
  end if;
  if v_swf and v_sw.branch_id is not null then
    perform private.authorize(p_company_id, 'inventory.transfer', v_sw.branch_id);
  end if;
  if v_id is not null then
    select * into v_cur from public.stock_transfers t where t.company_id = p_company_id and t.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.transfer', v_cur.source_branch_id);
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
  end if;
  v_hash := md5((p_transfer - 'request_id')::text);

  -- ---------------------------------------------------------------- the replay (a new document only), after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_transfer_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_transfers t where t.company_id = p_company_id and t.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.source_branch_id);
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_id := v_prev.id;
      v_cur := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the header, state-dependent
    if v_swf then
      if v_sw.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'transit');
      elsif not v_sw.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_transfer -> 'source_warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_transfer -> 'source_warehouse_id') <> 'string' or (p_transfer ->> 'source_warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'not_found');
    end if;
    if v_dwf then
      if v_dw.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'transit');
      elsif not v_dw.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'inactive');
      elsif v_swf and v_sw.id = v_dw.id then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'same');
      end if;
    elsif coalesce(jsonb_typeof(p_transfer -> 'dest_warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_transfer -> 'dest_warehouse_id') <> 'string' or (p_transfer ->> 'dest_warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_transfer -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_transfer -> 'note') = 'string' and char_length(btrim(p_transfer ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_transfer ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- O32: the document date. Optional ('YYYY-MM-DD', the company's calendar); absent = the day the document is posted. A past date is allowed
    -- (the period of that date must be open when the document posts); a date after today in the company's time zone is not.
    if coalesce(jsonb_typeof(p_transfer -> 'doc_date'), 'null') <> 'null' then
      if jsonb_typeof(p_transfer -> 'doc_date') = 'string' and (p_transfer ->> 'doc_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_dd := (p_transfer ->> 'doc_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
      end if;
      if v_dd is not null and v_dd > (now() at time zone coalesce((select c.timezone from public.companies c where c.id = p_company_id), 'Africa/Khartoum'))::date then
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'future');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_bt := false; v_lnote := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'batch_id', 'note') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      -- item
      if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      else
        begin
          if jsonb_typeof(v_line -> 'item_id') <> 'string' then raise exception 'x'; end if;
          select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid
             for key share;   -- final fix wave (I-1): item_upsert (FOR UPDATE) never changes the item between this read and the line
          v_itemf := found;
          if not v_itemf then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
          elsif v_item.kind <> 'stock' then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
            v_itemf := false;
          elsif not v_item.is_active then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
            v_itemf := false;
          end if;
        exception when others then
          v_itemf := false;
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
        end;
      end if;
      -- unit (one of the item's units)
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'required');
      else
        begin
          if jsonb_typeof(v_line -> 'unit_id') <> 'string' then raise exception 'x'; end if;
          v_unit := (v_line ->> 'unit_id')::uuid;
          if v_itemf then
            select iu.factor into v_factor from public.item_units iu
             where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
            if v_factor is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
            end if;
          end if;
        exception when others then
          v_unit := null;
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
        end;
      end if;
      -- quantity
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
        v_qty := v_txt::numeric;
        if v_factor is not null then
          v_base := v_qty * v_factor;
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
            v_base := null;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      -- T003 9c (O22) / R54: the quantity in the line's unit, and on a whole-only base unit the quantity converted to base
      if v_itemf and v_qty is not null and v_factor is not null then
        v_fx := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
        if v_fx is not null then
          v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
        end if;
      end if;
      -- batch
      if v_itemf then
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        else
          begin
            if jsonb_typeof(v_line -> 'batch_id') <> 'string' then raise exception 'x'; end if;
            select b.id into v_batch from public.batches b
             where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
            if v_batch is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
            end if;
          exception when others then
            v_batch := null;
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
          end;
        end if;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      -- one (item, batch) once
      if v_itemf and jsonb_array_length(v_errors) = v_n0 then
        v_key := v_item.id::text || ':' || coalesce(v_batch::text, '');
        if v_key = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'duplicate');
        end if;
        v_seen := v_seen || v_key;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', v_factor,
                                               'qty', v_qty, 'base_qty', v_base, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- write
    v_auto := v_sw.branch_id = v_dw.branch_id and not v_staged;
    if v_id is null then
      v_created := true;
      v_id := gen_random_uuid();
      v_number := private.next_number(p_company_id, v_sw.branch_id, 'trf');
      insert into public.stock_transfers (id, company_id, number, status, source_warehouse_id, dest_warehouse_id, source_branch_id, dest_branch_id,
                                          note, doc_date, auto_receive, client_request_id, request_hash, created_by, updated_by)
      values (v_id, p_company_id, v_number, 'draft', v_sw.id, v_dw.id, v_sw.branch_id, v_dw.branch_id, v_note, v_dd, v_auto, v_req, v_hash,
              auth.uid(), auth.uid());
    else
      v_number := v_cur.number;
      update public.stock_transfers t
         set source_warehouse_id = v_sw.id, dest_warehouse_id = v_dw.id, source_branch_id = v_sw.branch_id, dest_branch_id = v_dw.branch_id,
             note = v_note, doc_date = v_dd, auto_receive = v_auto, request_hash = v_hash, updated_at = now(), updated_by = auth.uid()
       where t.company_id = p_company_id and t.id = v_id;
      delete from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_id;
    end if;
    insert into public.stock_transfer_lines (company_id, transfer_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, note)
    select p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
           (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'note'
      from jsonb_array_elements(v_rows) x;
    perform private.audit_event(p_company_id, 'stock_transfer_save_draft', 'stock_transfers', v_id, v_number,
      jsonb_build_object('created', v_created, 'lines', jsonb_array_length(v_rows), 'auto_receive', v_auto, 'doc_date', v_dd));
  else
    v_number := v_cur.number;
    v_auto := v_cur.auto_receive;
    v_dd := v_cur.doc_date;
  end if;

  return jsonb_build_object('id', v_id, 'number', v_number, 'status', 'draft', 'auto_receive', v_auto, 'doc_date', v_dd, 'created', v_created,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'qty', l.qty) order by l.line_no), '[]'::jsonb)
                from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_transfer_save$;

-- ================================================================ stock_transfer_send (O32; latest earlier body: 20261218000007)
-- Added: the draft's doc_date (absent = today) is the send date: it dates the moves and the entry (VALIDATION_FAILED doc_date/future; PERIOD_CLOSED when its
-- period is closed, now also for a transfer with no value), and the row keeps it; an automatic same-branch receipt takes the same date as its receive_date.
create or replace function public.stock_transfer_send(p_company_id uuid, p_transfer_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_pre public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_errors jsonb;
  v_tz text;
  v_date date;
  v_today date;
  v_mat timestamptz;                -- the moves' timestamp (O32)
  v_derr jsonb;                     -- the per-line refusals of a back-dated document (O33)
  v_at timestamptz := now();
  v_transit uuid;
  v_items uuid[];
  r record;
  v_out jsonb;
  v_in jsonb;
  v_x numeric;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_costs jsonb := '{}'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');
  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.source_branch_id);
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_tz := coalesce(v_tz, 'Africa/Khartoum');
  v_today := (v_at at time zone v_tz)::date;

  -- the one atomic transition (the update takes the document lock first)
  update public.stock_transfers t
     set status = case when t.auto_receive then 'received' else 'sent' end,
         sent_at = now(), sent_by = auth.uid(), doc_date = coalesce(t.doc_date, v_today),
         received_at = case when t.auto_receive then now() end, received_by = case when t.auto_receive then auth.uid() end,
         receive_date = case when t.auto_receive then coalesce(t.doc_date, v_today) end,
         updated_at = now(), updated_by = auth.uid()
   where t.company_id = p_company_id and t.id = p_transfer_id and t.status = 'draft'
  returning * into v_doc;
  if not found then
    select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  if v_doc.source_branch_id <> v_pre.source_branch_id then
    perform private.authorize(p_company_id, 'inventory.transfer', v_doc.source_branch_id);
  end if;

  -- what the draft named must still be usable
  select coalesce(jsonb_agg(e order by (e ->> 'line')::int nulls first), '[]'::jsonb) into v_errors from (
    select jsonb_build_object('line', l.line_no, 'field', 'item_id', 'code', case when i.kind <> 'stock' then 'not_stock' else 'inactive' end) e
      from public.stock_transfer_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
     where l.company_id = p_company_id and l.transfer_id = v_doc.id and (i.kind <> 'stock' or not i.is_active)
    union all
    select jsonb_build_object('field', 'source_warehouse_id', 'code', 'inactive') from public.warehouses w
     where w.company_id = p_company_id and w.id = v_doc.source_warehouse_id and not w.is_active
    union all
    select jsonb_build_object('field', 'dest_warehouse_id', 'code', 'inactive') from public.warehouses w
     where w.company_id = p_company_id and w.id = v_doc.dest_warehouse_id and not w.is_active) q;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
  perform private.lock_items(v_items);
  -- O32: the send date (a draft without one = today) dates the moves and the entry; an automatic receipt carries the same date
  v_date := v_doc.doc_date;
  if v_date > v_today then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'future')))::text;
  end if;
  -- O33: a back-dated document is refused, per line, on or before the day of the latest posted count that covered the item in the warehouse
  -- (before_count) and before its opening-stock date (before_opening); a date with no fiscal period is doc_date/no_fiscal_period
  v_derr := private.stock_doc_date_errors(p_company_id, v_doc.source_warehouse_id, v_date,
              (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                 from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id));
  if v_doc.auto_receive then
    -- a same-branch send also receives: the destination warehouse takes the same back-dated transfer_in, so it is judged too. One error per (line, code):
    -- when both warehouses refuse the same line for the same reason the one with the LATER day (count_date / opening_date) is kept (the source's on a tie);
    -- a destination error carries warehouse_id (the destination), a source error has none (the shape of a send that is not auto-received is unchanged).
    v_derr := (select coalesce(jsonb_agg(q.e order by (q.e ->> 'line')::int nulls first, q.e ->> 'code'), '[]'::jsonb)
                 from (select distinct on (u.e ->> 'line', u.e ->> 'code') u.e
                         from (select e, 0 as src from jsonb_array_elements(v_derr) e
                               union all
                               select e || jsonb_build_object('warehouse_id', v_doc.dest_warehouse_id), 1
                                 from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_doc.dest_warehouse_id, v_date,
                                        (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                                           from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id))) e) u
                        order by u.e ->> 'line', u.e ->> 'code', coalesce(u.e ->> 'count_date', u.e ->> 'opening_date') desc nulls last, u.src) q);
  end if;
  if jsonb_array_length(v_derr) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_derr)::text;
  end if;
  perform private.assert_period_open(p_company_id, v_date);
  v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
  select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
  if v_transit is null and not v_doc.auto_receive then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'transit_warehouse', 'code', 'not_found')))::text;
  end if;

  for r in select l.* from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id
            order by l.item_id, l.batch_id nulls first, l.line_no loop
    v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_doc.source_warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
               'transfer_out', 'stock_transfer', v_doc.id, r.id, v_mat);
    v_x := - (v_out ->> 'cost_amount')::numeric;
    for v_w in select w from jsonb_array_elements(v_out -> 'warnings') w loop
      v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
    end loop;
    if v_doc.auto_receive then
      -- out and in in one transaction: the destination takes exactly what left the source; nothing is posted
      v_in := private.apply_stock_move(p_company_id, v_doc.dest_branch_id, v_doc.dest_warehouse_id, r.item_id, r.batch_id, r.base_qty, null,
                'transfer_in', 'stock_transfer', v_doc.id, r.id, v_mat, v_x);
      for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
    else
      v_in := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, r.base_qty, null,
                'transfer_in', 'stock_transfer', v_doc.id, r.id, v_mat);
      insert into public.stock_transfer_line_costs (company_id, transfer_id, line_id, cost_amount) values (p_company_id, v_doc.id, r.id, v_x);
      v_costs := v_costs || jsonb_build_object(r.line_no::text, v_x);
    end if;
  end loop;

  if v_doc.auto_receive then
    update public.stock_transfer_lines l set qty_received = l.qty, received_base_qty = l.base_qty
     where l.company_id = p_company_id and l.transfer_id = v_doc.id;
  else
    -- one pair per line, in line order
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_x := (v_costs ->> r.line_no::text)::numeric;
      if v_x > 0 then
        v_lines := v_lines || jsonb_build_array(
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'debit', v_x, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.source_branch_id, 'credit', v_x, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_lines) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_send', v_doc.id,
                   'تحويل مخزني — إرسال ' || v_doc.number, v_lines);
    end if;
  end if;

  perform private.audit_event(p_company_id, 'stock_transfer_send', 'stock_transfers', v_doc.id, v_doc.number,
    jsonb_build_object('lines', (select count(*) from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id),
                       'auto_received', v_doc.auto_receive, 'doc_date', v_doc.doc_date, 'entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'auto_received', v_doc.auto_receive, 'doc_date', v_doc.doc_date,
                            'entry_id', v_entry, 'warnings', v_warn);
end $$;

-- ================================================================ stock_transfer_receive (O32; latest earlier body: 20261218000012)
-- Added: p_lines in its object form {request_id?, doc_date?, lines} takes the receive date (absent, or the array form = today). Not in the future
-- (VALIDATION_FAILED doc_date/future), not before the send date (doc_date/before_send), its period open (PERIOD_CLOSED, now also for a receipt with no value);
-- it dates the moves and the entries and is kept as receive_date. The receive hash does not include the date: a replay of a received transfer answers the original result. Everything else is the earlier body.
create or replace function public.stock_transfer_receive(p_company_id uuid, p_transfer_id uuid, p_lines jsonb, p_approval jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_transfer_receive$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_arr jsonb;
  v_el jsonb;
  v_i int := 0;
  v_txt text;
  v_md5 text;
  v_pre public.stock_transfers%rowtype;
  v_prev public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_pass int;
  v_replay boolean := false;
  v_seen uuid[] := '{}';
  v_lid uuid;
  v_ln public.stock_transfer_lines%rowtype;
  v_q numeric;
  v_qbase numeric;
  v_note text;
  v_short boolean := false;
  v_plan jsonb := '[]'::jsonb;        -- {line_id, q, base, note} per payload element
  v_covered int := 0;
  v_approver uuid;
  v_role text;                        -- the receiver's company role (the owner exception)
  v_self boolean := false;            -- an owner receiving a shortage approves it himself
  v_items uuid[];
  v_transit uuid;
  v_tz text;
  v_date date;
  v_today date;
  v_dd date;                        -- the receive date asked for (O32)
  v_mat timestamptz;                -- the moves' timestamp (O32)
  v_derr jsonb;                     -- the per-line refusals of a back-dated document (O33)
  v_at timestamptz := now();
  r record;
  v_x numeric;
  v_part numeric;
  v_loss numeric;
  v_out jsonb;
  v_in jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_res jsonb := '{}'::jsonb;         -- line_no -> {part, loss}
  v_rl jsonb := '[]'::jsonb;
  v_sl jsonb := '[]'::jsonb;
  v_entry uuid;
  v_sentry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_lines) = 'array' then
    v_arr := p_lines;
  elsif jsonb_typeof(p_lines) = 'object' and (p_lines ? 'lines' or p_lines ? 'request_id') then
    for v_k in select k from jsonb_object_keys(p_lines) k loop
      if v_k not in ('lines', 'request_id', 'doc_date') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_lines -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_lines -> 'request_id') <> 'string' then raise exception 'x'; end if;
        v_req := (p_lines ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    -- O32: the document date. Optional ('YYYY-MM-DD', the company's calendar); absent = the day the document is posted. A past date is allowed
    -- (the period of that date must be open when the document posts); a date after today in the company's time zone is not.
    if coalesce(jsonb_typeof(p_lines -> 'doc_date'), 'null') <> 'null' then
      if jsonb_typeof(p_lines -> 'doc_date') = 'string' and (p_lines ->> 'doc_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_dd := (p_lines ->> 'doc_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'invalid');
      end if;
      if v_dd is not null and v_dd > (now() at time zone coalesce((select c.timezone from public.companies c where c.id = p_company_id), 'Africa/Khartoum'))::date then
        v_errors := v_errors || jsonb_build_object('field', 'doc_date', 'code', 'future');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_arr := p_lines -> 'lines';
  end if;
  if jsonb_typeof(v_arr) is distinct from 'array' or jsonb_array_length(v_arr) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_arr) > 200 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200)))::text;
  end if;
  for v_el in select e from jsonb_array_elements(v_arr) e loop
    v_i := v_i + 1;
    v_lid := null;
    if jsonb_typeof(v_el) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_el) k loop
      if v_k not in ('line_id', 'qty_received', 'note') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_el -> 'line_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(v_el -> 'line_id') <> 'string' then raise exception 'x'; end if;
        v_lid := (v_el ->> 'line_id')::uuid;
        if v_lid = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'duplicate');
        end if;
        v_seen := v_seen || v_lid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'invalid');
      end;
    end if;
    v_txt := case when jsonb_typeof(v_el -> 'qty_received') in ('number', 'string') then v_el ->> 'qty_received' end;
    if coalesce(jsonb_typeof(v_el -> 'qty_received'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'required');
    elsif v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'invalid');
    end if;
    if coalesce(jsonb_typeof(v_el -> 'note'), 'null') <> 'null'
       and (jsonb_typeof(v_el -> 'note') <> 'string' or char_length(btrim(v_el ->> 'note')) > 400) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_md5 := md5(v_arr::text);   -- the date is not part of the hash: a replay of a received transfer answers the original result whatever date it carries

  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.dest_branch_id);
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_tz := coalesce(v_tz, 'Africa/Khartoum');
  v_today := (v_at at time zone v_tz)::date;
  -- O32: the receive date (absent = today) is never before the send date (judged before the transition: the table check would refuse the row)
  if v_pre.doc_date is not null and coalesce(v_dd, v_today) < v_pre.doc_date then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'before_send')))::text;
  end if;

  -- ---------------------------------------------------------------- the replay, then the one atomic transition (a second pass finds the
  -- winner of a race that carried the same request_id)
  -- one request_id is serialised per company: a second transfer using it waits, then finds the first and answers request_id/conflict
  -- (never a raw unique violation of stock_transfers_receive_request_uq)
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_transfer_receive:' || p_company_id::text || ':' || v_req::text, 0));
  end if;
  for v_pass in 1..2 loop
    if v_req is not null then
      select * into v_prev from public.stock_transfers t where t.company_id = p_company_id and t.receive_request_id = v_req;
      if found then
        perform private.authorize(p_company_id, 'inventory.transfer', v_prev.dest_branch_id);
        if v_prev.received_by is distinct from auth.uid() then
          raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
        end if;
        if v_prev.id <> p_transfer_id or v_prev.receive_hash is distinct from v_md5 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
        end if;
        v_replay := true;
        v_doc := v_prev;
        exit;
      end if;
    end if;
    if v_pass = 2 then
      select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
    end if;
    update public.stock_transfers t
       set status = 'received', received_at = now(), received_by = auth.uid(), receive_date = coalesce(v_dd, v_today), receive_request_id = v_req, receive_hash = v_md5,
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = p_transfer_id and t.status = 'sent'
    returning * into v_doc;
    exit when found;
  end loop;

  if not v_replay then
    if v_doc.dest_branch_id <> v_pre.dest_branch_id then
      perform private.authorize(p_company_id, 'inventory.transfer', v_doc.dest_branch_id);
    end if;

    -- -------------------------------------------------------------- the lines against the stored ones
    v_i := 0;
    for v_el in select e from jsonb_array_elements(v_arr) e loop
      v_i := v_i + 1;
      select * into v_ln from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (v_el ->> 'line_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'not_found');
        continue;
      end if;
      v_covered := v_covered + 1;
      v_q := (v_el ->> 'qty_received')::numeric;
      v_note := nullif(btrim(v_el ->> 'note'), '');
      v_qbase := v_q * v_ln.factor;
      if v_q > v_ln.qty then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'exceeds_sent');
        continue;
      elsif v_qbase <> round(v_qbase, 6) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'invalid');
        continue;
      end if;
      -- T003 9c (O22) / R54: the received quantity in the line's unit, and on a whole-only base unit qty_received x the line's stored factor
      v_fx := private.qty_fraction_check(p_company_id, v_ln.item_id, v_ln.unit_id, v_q, v_ln.factor);
      if v_fx is not null then
        v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty_received') || v_fx);
        continue;
      end if;
      if v_q < v_ln.qty then
        v_short := true;
        if v_note is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'required');
        end if;
      end if;
      v_plan := v_plan || jsonb_build_object('line_id', v_ln.id, 'q', v_q, 'base', v_qbase, 'note', v_note);
    end loop;
    if v_covered < (select count(*) from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id)
       and not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'line_id') then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'incomplete');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the approval of a shortage (O6): another member holding inventory.adjust
    perform set_config('mizan.approver_id', '', true);
    if v_short then
      select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.user_id = auth.uid() and m.status = 'active';
      if v_role = 'owner' and (p_approval is null or jsonb_typeof(p_approval) <> 'object' or coalesce(p_approval ->> 'token', '') = '') then
        v_self := true;                                  -- O16: the owner approves his own shortage; no approver is recorded (only when NO token is supplied: R37 m-3,
                                                         -- a supplied token is always verified, consumed and recorded, by the branch below)
      else
        if p_approval is null or jsonb_typeof(p_approval) <> 'object' or coalesce(p_approval ->> 'token', '') = '' then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'transfer_shortage')::text;
        end if;
        v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                        jsonb_build_object('type', 'stock_transfer', 'id', v_doc.id, 'reason', 'transfer_shortage'));
        if exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_approver and m.user_id = auth.uid()) then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'transfer_shortage')::text;
        end if;
        -- R32: the loss is charged to the SOURCE branch, so the approver must cover it (all_branches or a member_branches row)
        if not exists (select 1 from public.company_members m
                        where m.company_id = p_company_id and m.id = v_approver
                          and (m.all_branches or exists (select 1 from public.member_branches mb
                                                          where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_doc.source_branch_id))) then
          raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
        end if;
        update public.stock_transfers t set shortage_approved_by = v_approver where t.company_id = p_company_id and t.id = v_doc.id;
      end if;
    end if;

    -- -------------------------------------------------------------- the moves (items locked ascending first)
    select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
    perform private.lock_items(v_items);
    select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
    -- O32: the receive date dates the moves and the entries; cost (the cost carried from the send) and the transit balance are the stored / CURRENT ones
    v_date := v_doc.receive_date;
    -- O33: a back-dated document is refused, per line, on or before the day of the latest posted count that covered the item in the warehouse
    -- (before_count) and before its opening-stock date (before_opening); a date with no fiscal period is doc_date/no_fiscal_period
    -- the line of an error is the 1-based position in the p_lines array, like every other error of this function
    v_derr := private.stock_doc_date_errors(p_company_id, v_doc.dest_warehouse_id, v_date,
                (select coalesce(jsonb_agg(jsonb_build_object('line', e.i, 'item_id', l.item_id) order by e.i), '[]'::jsonb)
                   from jsonb_array_elements(v_arr) with ordinality e(v, i)
                   join public.stock_transfer_lines l on l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (e.v ->> 'line_id')::uuid));
    if jsonb_array_length(v_derr) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_derr)::text;
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;

    for r in select l.*, k.cost_amount as x from public.stock_transfer_lines l
               left join public.stock_transfer_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.transfer_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_x := coalesce(r.x, 0);
      select (e ->> 'base')::numeric, e ->> 'note' into v_qbase, v_note from jsonb_array_elements(v_plan) e where (e ->> 'line_id')::uuid = r.id;
      v_part := case when v_qbase = r.base_qty then v_x when v_qbase = 0 then 0 else round(v_x * v_qbase / r.base_qty, 2) end;
      if v_qbase > 0 then
        v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - v_qbase, null,
                   'transfer_out', 'stock_transfer', v_doc.id, r.id, v_mat);
        v_in := private.apply_stock_move(p_company_id, v_doc.dest_branch_id, v_doc.dest_warehouse_id, r.item_id, r.batch_id, v_qbase, null,
                  'transfer_in', 'stock_transfer', v_doc.id, r.id, v_mat, v_part);
        v_part := (v_in ->> 'cost_amount')::numeric;           -- exactly what the engine returned
        for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
      end if;
      if r.base_qty - v_qbase > 0 then
        v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - (r.base_qty - v_qbase), null,
                   'write_off', 'stock_transfer', v_doc.id, r.id, v_mat);
      end if;
      v_res := v_res || jsonb_build_object(r.line_no::text, jsonb_build_object('part', v_part, 'loss', v_x - v_part));
    end loop;

    -- -------------------------------------------------------------- the entries, one pair per line in line order
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_part := (v_res -> r.line_no::text ->> 'part')::numeric;
      v_loss := (v_res -> r.line_no::text ->> 'loss')::numeric;
      if v_part > 0 then
        v_rl := v_rl || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.dest_branch_id, 'debit', v_part, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_part, 'memo', 'سطر ' || r.line_no));
      end if;
      if v_loss > 0 then
        v_sl := v_sl || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.source_branch_id, 'debit', v_loss, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_loss, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_rl) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.dest_branch_id, v_date, 'stock_transfer_receive', v_doc.id,
                   'تحويل مخزني — استلام ' || v_doc.number, v_rl);
    end if;
    if jsonb_array_length(v_sl) > 0 then
      v_sentry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_shortage', v_doc.id,
                    'تحويل مخزني — نقص عند الاستلام ' || v_doc.number, v_sl);
    end if;

    update public.stock_transfer_lines l
       set qty_received = (p ->> 'q')::numeric, received_base_qty = (p ->> 'base')::numeric, receive_note = p ->> 'note'
      from jsonb_array_elements(v_plan) p
     where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (p ->> 'line_id')::uuid;

    perform private.audit_event(p_company_id, 'stock_transfer_receive', 'stock_transfers', v_doc.id, v_doc.number,
      jsonb_build_object('lines', jsonb_array_length(v_plan), 'shortage', v_short, 'doc_date', v_doc.receive_date, 'entry_id', v_entry, 'shortage_entry_id', v_sentry,
                         'self_approved', v_self));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_transfer_receive' and e.source_id = v_doc.id;
    select e.id into v_sentry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_transfer_shortage' and e.source_id = v_doc.id;
    v_short := exists (select 1 from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.qty_received < l.qty);
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'received', 'shortage', v_short, 'doc_date', v_doc.doc_date, 'receive_date', v_doc.receive_date,
    'entry_id', v_entry, 'shortage_entry_id', v_sentry,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'qty_sent', l.qty, 'qty_received', l.qty_received,
                                                           'qty_short', l.qty - l.qty_received) order by l.line_no), '[]'::jsonb)
                from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id),
    'warnings', case when v_replay then '[]'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_transfer_receive$;

-- ================================================================ stock_transfer_cancel (O32; latest earlier body: 20261218000007)
-- Added: cancelling a SENT transfer (it brings the goods back, dated today) is refused when today is before the send date (doc_date/before_send, only
-- reachable through a clock or time-zone change) and when today's period is closed (PERIOD_CLOSED, now also for a transfer with no value).
create or replace function public.stock_transfer_cancel(p_company_id uuid, p_transfer_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text;
  v_pre public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_was_sent boolean;
  v_items uuid[];
  v_transit uuid;
  v_tz text;
  v_date date;
  v_at timestamptz := now();
  r record;
  v_in jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_back jsonb := '{}'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_amt numeric;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');
  v_reason := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:] ]+|[[:space:] ]+$', '', 'g'), '');
  if char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.source_branch_id);

  update public.stock_transfers t
     set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = v_reason, updated_at = now(), updated_by = auth.uid()
   where t.company_id = p_company_id and t.id = p_transfer_id and t.status in ('draft', 'sent')
  returning * into v_doc;
  if not found then
    select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  -- final fix wave (I-2): the scope is judged again on the row as updated (locked): a concurrent save may have moved the draft's source
  -- to another branch; a refusal rolls the update back
  if v_doc.source_branch_id <> v_pre.source_branch_id then
    perform private.authorize(p_company_id, 'inventory.transfer', v_doc.source_branch_id);
  end if;
  v_was_sent := v_doc.sent_at is not null;

  if v_was_sent then
    select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
    perform private.lock_items(v_items);
    select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone v_tz)::date;
    -- O32: a cancel is dated today and never before the send date; its period must be open
    if v_date < v_doc.doc_date then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'before_send')))::text;
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    for r in select l.*, k.cost_amount as x from public.stock_transfer_lines l
               left join public.stock_transfer_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.transfer_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      perform private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - r.base_qty, null,
                'transfer_out', 'stock_transfer_cancel', v_doc.id, r.id, v_at);
      v_in := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_doc.source_warehouse_id, r.item_id, r.batch_id, r.base_qty, null,
                'transfer_in', 'stock_transfer_cancel', v_doc.id, r.id, v_at, coalesce(r.x, 0));
      for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_back := v_back || jsonb_build_object(r.line_no::text, (v_in ->> 'cost_amount')::numeric);
    end loop;
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_amt := (v_back ->> r.line_no::text)::numeric;
      if v_amt > 0 then
        v_lines := v_lines || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.source_branch_id, 'debit', v_amt, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_amt, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_lines) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_cancel', v_doc.id,
                   'تحويل مخزني — إلغاء ' || v_doc.number, v_lines);
    end if;
  end if;

  perform private.audit_event(p_company_id, 'stock_transfer_cancel', 'stock_transfers', v_doc.id, v_doc.number,
    jsonb_build_object('was_sent', v_was_sent, 'reason', v_reason, 'entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'cancelled', 'was_sent', v_was_sent, 'entry_id', v_entry,
                            'warnings', v_warn);
end $$;

-- ================================================================ report_goods_in_transit (O32; latest earlier body: 20261218000011)
-- Added: the business date: days_in_transit = today - the send date (doc_date), rows ordered by (doc_date, sent_at, id), and each row carries doc_date next to
-- sent_at (the real timestamp). Everything else is the earlier body.
create or replace function public.report_goods_in_transit(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_tr jsonb;
  v_trunc boolean;
  v_items jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.inv_report_args(p_company_id, v_member, p_filters, 'tr');

  select coalesce(jsonb_agg(x.j order by x.ord) filter (where x.ord <= v_a.o_limit), '[]'::jsonb), count(*) > v_a.o_limit
    into v_tr, v_trunc
    from (
      select t.id, row_number() over (order by t.doc_date, t.sent_at, t.id) as ord,
             jsonb_build_object('id', t.id, 'number', t.number, 'source_warehouse_code', sw.code, 'dest_warehouse_code', dw.code,
               'doc_date', t.doc_date, 'sent_at', t.sent_at, 'days_in_transit', v_a.o_today - t.doc_date,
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
       order by t.doc_date, t.sent_at, t.id
       limit v_a.o_limit + 1) x;

  select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'name_ar', s.name_ar, 'qty', s.q::numeric(20, 6)) order by s.code), '[]'::jsonb)
    into v_items
    from (select i.code, i.name_ar, sum(l.base_qty) as q
            from public.stock_transfers t
            join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
            join public.items i on i.company_id = l.company_id and i.id = l.item_id
           where t.company_id = p_company_id and t.status = 'sent'
             and (t.source_branch_id = any (v_a.o_branches) or t.dest_branch_id = any (v_a.o_branches))
             and (v_a.o_req_wh is null or cardinality(v_a.o_req_wh) = 0
                  or t.source_warehouse_id = any (v_a.o_req_wh) or t.dest_warehouse_id = any (v_a.o_req_wh))
           group by i.id) s;

  return jsonb_build_object('transfers', v_tr, 'items', v_items, 'truncated', v_trunc);
end $$;

-- ================================================================ stock_adjustment_reverse (S13; latest earlier body: 20261218000010)
-- Same signature and grants. Added: a reversal into a stopped warehouse is refused early with VALIDATION_FAILED {field:'warehouse_id', code:'inactive', warehouse_id};
-- (O32) the reversal document is dated today (doc_date, returned) and is refused when today is before the original's date (doc_date/before_original).
create or replace function public.stock_adjustment_reverse(p_company_id uuid, p_adjustment_id uuid, p_reason text, p_approval jsonb default null, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_role text;
  v_reason text := btrim(p_reason);
  v_pre public.stock_adjustments%rowtype;
  v_prev public.stock_adjustments%rowtype;
  v_orig public.stock_adjustments%rowtype;
  v_inv uuid[];
  v_n int := 0;
  v_doc public.stock_adjustments%rowtype;
  v_replay boolean := false;
  v_approver uuid;
  v_self boolean := false;
  v_au uuid;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_amt numeric := 0;
  v_entry uuid;
  v_jl jsonb;
begin
  v_member := private.authorize(p_company_id, 'inventory.transfer');
  if v_reason is null or v_reason = '' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
  elsif char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_reverse:' || p_company_id::text || ':' || p_request_id::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.reverse_request_id = p_request_id;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.posted_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.reverses_id <> p_adjustment_id or v_prev.note is distinct from v_reason then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the original's row lock, then the state
    select * into v_orig from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id for update;
    if v_orig.kind <> 'write_off' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment_id', 'code', 'not_reversible')))::text;
    end if;
    if v_orig.status <> 'posted' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_orig.status)::text;
    end if;
    -- S13: stock never enters a stopped warehouse. A reversal puts the written-off stock back, so it is refused early, before the approval and any write
    -- (the engine refuses it too): reactivate the warehouse first.
    if exists (select 1 from public.warehouses w where w.company_id = p_company_id and w.id = v_orig.warehouse_id and not w.is_active) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_orig.warehouse_id)))::text;
    end if;

    -- -------------------------------------------------------------- the approval (E3): nobody involved in the original (the owner from his own session excepted)
    -- everyone involved in the original, in any role (E3): its makers, who posted it and its approver (a user id each)
    v_inv := v_orig.makers || array[v_orig.posted_by]
             || coalesce((select array_agg(m.user_id) from public.company_members m where m.company_id = p_company_id and m.id = v_orig.approved_by), '{}');
    select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
    if p_approval is not null and jsonb_typeof(p_approval) = 'object' and coalesce(p_approval ->> 'token', '') <> '' then
      v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                      jsonb_build_object('type', 'stock_write_off', 'id', v_orig.id, 'reason', 'reverse'));
      select m.user_id into v_au from public.company_members m where m.company_id = p_company_id and m.id = v_approver;
      if v_au = any (v_inv) then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off_reversal')::text;
      end if;
      if not exists (select 1 from public.company_members m
                      where m.company_id = p_company_id and m.id = v_approver
                        and (m.all_branches or exists (select 1 from public.member_branches mb
                                                        where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_orig.branch_id))) then
        raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
      end if;
    else
      if v_role = 'owner' then
        v_self := v_uid = any (v_inv);                     -- O16 / R37 1b: the owner approves whatever his involvement; self_approved only if he was involved
      elsif v_uid = any (v_inv) or not private.has_permission(p_company_id, 'inventory.adjust') then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off_reversal')::text;
      end if;
      v_approver := v_member;
    end if;
    perform set_config('mizan.approver_id', v_approver::text, true);

    -- -------------------------------------------------------------- the reversal document (the number's sequence row), its lines, the items ascending
    -- O32: a reversal is dated today and never before the original's date
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
    if v_date < v_orig.doc_date then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'before_original')))::text;
    end if;
    insert into public.stock_adjustments (company_id, number, kind, status, warehouse_id, branch_id, reason, note, doc_date, makers, reverse_request_id, reverses_id,
                                          posted_at, posted_by, approved_by, self_approved, created_by, updated_by)
    values (p_company_id, private.next_number(p_company_id, v_orig.branch_id, 'adr'), 'reversal', 'posted', v_orig.warehouse_id, v_orig.branch_id, v_orig.reason,
            v_reason, v_date, array[v_uid], p_request_id, v_orig.id, v_at, v_uid, v_approver, v_self, v_uid, v_uid)
    returning * into v_doc;
    insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason, note)
    select l.company_id, v_doc.id, l.line_no, l.item_id, l.batch_id, l.unit_id, l.factor, l.qty, l.base_qty, l.reason, l.note
      from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_orig.id;

    select array_agg(distinct l.item_id) into v_items from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
    perform private.lock_items(v_items);
    perform private.assert_period_open(p_company_id, v_date);

    for r in select l.*, k.cost_amount as x
               from public.stock_adjustment_lines l
               join public.stock_adjustment_lines ol on ol.company_id = l.company_id and ol.adjustment_id = v_orig.id and ol.line_no = l.line_no
               left join public.stock_adjustment_line_costs k on k.company_id = ol.company_id and k.line_id = ol.id
              where l.company_id = p_company_id and l.adjustment_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      if r.x is null then                                  -- R37 m-1: a line without its cost row cannot be reversed at an exact amount
        raise exception using errcode = 'P0001', message = 'INTERNAL_ERROR', detail = jsonb_build_object('where', 'stock_adjustment_reverse', 'what', 'cost_row')::text;
      end if;
      v_n := v_n + 1;
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, r.base_qty, null,
                'write_off_reversal', 'stock_adjustment_reversal', v_doc.id, r.id, v_at, r.x);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_amt := v_amt + (v_mv ->> 'cost_amount')::numeric;
    end loop;
    if v_n <> (select count(*) from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_orig.id) then
      raise exception using errcode = 'P0001', message = 'INTERNAL_ERROR', detail = jsonb_build_object('where', 'stock_adjustment_reverse', 'what', 'move_count')::text;
    end if;

    if v_amt > 0 then
      v_jl := jsonb_build_array(
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'debit', v_amt, 'memo', 'عكس إتلاف مخزون'),
        jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.branch_id, 'credit', v_amt, 'memo', 'عكس إتلاف مخزون'));
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_adjustment_reversal', v_doc.id,
                   'عكس إتلاف مخزون ' || v_orig.number, v_jl);
    end if;

    update public.stock_adjustments a
       set status = 'reversed', reversed_by_id = v_doc.id, updated_at = now()
     where a.company_id = p_company_id and a.id = v_orig.id and a.status = 'posted';
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'reversed')::text;
    end if;
    perform private.audit_event(p_company_id, 'stock_adjustment_reverse', 'stock_adjustments', v_doc.id, v_doc.number,
      jsonb_build_object('reverses_id', v_orig.id, 'doc_date', v_doc.doc_date, 'lines', (select count(*) from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
                         'entry_id', v_entry, 'approved_by_member', v_approver, 'self_approved', v_self, 'posted_by_user', v_orig.posted_by));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_adjustment_reversal' and e.source_id = v_doc.id;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'reverses_id', v_doc.reverses_id,
    'warehouse_id', v_doc.warehouse_id, 'reason', v_doc.reason, 'doc_date', v_doc.doc_date, 'entry_id', v_entry, 'created', not v_replay,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', case when v_replay then 'null'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_adjustment_reverse(uuid, uuid, text, jsonb, uuid) from public, anon;
grant execute on function public.stock_adjustment_reverse(uuid, uuid, text, jsonb, uuid) to authenticated;

-- ================================================================ warehouse_upsert (O29, O30; latest earlier body: 20261126100921)
-- Same signature, grants kept by create or replace. Added: (O29) a warehouse that holds stock (any balance row, positive or negative, any item or
-- batch) or that an open stock document references (a transfer draft or sent, a write-off draft, a count in progress or submitted, a manual voucher
-- draft) cannot be stopped: IN_USE {field:'is_active', reason:'has_stock'} or {field:'is_active', reason:'open_documents', documents:[numbers]};
-- (O30) un-ticking is_default_sales on the branch's current default is refused: VALIDATION_FAILED {field:'is_default_sales', code:'required'}.
-- Everything else is the earlier body (the default cannot be stopped: is_default_sales/inactive; transit untouched; branch scope; DUPLICATE code).
create or replace function public.warehouse_upsert(p_company_id uuid, p_warehouse jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_cur public.warehouses%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_default boolean;
  v_active boolean;
  v_stopping boolean;
  v_docs jsonb;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_warehouse is null or jsonb_typeof(p_warehouse) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'warehouse', 'code', 'invalid')))::text;
  end if;

  if p_warehouse ? 'id' then
    begin
      if jsonb_typeof(p_warehouse -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_warehouse ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if p_warehouse ? 'branch_id' or v_id is null then
    begin
      if jsonb_typeof(p_warehouse -> 'branch_id') <> 'string' then raise exception 'x'; end if;
      v_branch := (p_warehouse ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  end if;

  if p_warehouse ? 'code' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'code') = 'string'
       and (p_warehouse ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_warehouse ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_warehouse ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_en' then
    if jsonb_typeof(p_warehouse -> 'name_en') = 'string' and char_length(p_warehouse ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_warehouse ->> 'name_en'), '');
    elsif jsonb_typeof(p_warehouse -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_default_sales' then
    if jsonb_typeof(p_warehouse -> 'is_default_sales') = 'boolean' then
      v_default := (p_warehouse ->> 'is_default_sales')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default_sales', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_active' then
    if jsonb_typeof(p_warehouse -> 'is_active') = 'boolean' then
      v_active := (p_warehouse ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_cur from public.warehouses w where w.id = v_id and w.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.kind <> 'normal' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'kind', 'code', 'transit')))::text;
    end if;
    if v_branch is null and not (p_warehouse ? 'branch_id') then
      v_branch := v_cur.branch_id;
    end if;
    if v_branch is distinct from v_cur.branch_id then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'branch_id', 'code', 'immutable')))::text;
    end if;
  end if;

  -- branch scope (BRANCH_OUT_OF_SCOPE also covers a branch of another company)
  perform private.authorize(p_company_id, 'settings.manage', v_branch);

  if v_code is not null
     and exists (select 1 from public.warehouses w
                  where w.company_id = p_company_id and w.code = v_code and w.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if coalesce(v_active, case when v_id is null then true else v_cur.is_active end) is false
     and coalesce(v_default, case when v_id is null then false else v_cur.is_default_sales end) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'inactive')))::text;
  end if;

  -- O30 (owner decision 2026-12-04): a branch never ends up without a default sales warehouse. One call edits one warehouse, so the default
  -- moves only by ticking another active warehouse of the branch (the block below clears the old one); un-ticking the current default is refused.
  if v_id is not null and v_cur.is_default_sales and v_default is false then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'required')))::text;
  end if;

  -- O29 (owner decision 2026-12-04; controller ruling S12 for the documents): a warehouse that still holds stock, or that an open stock document
  -- references, cannot be stopped. The row is locked FOR UPDATE above; a posting that wrote a move before that lock is seen by the checks below
  -- (the checks are separate statements, their snapshots are taken after the lock was granted), and a posting that comes after waits for this
  -- transaction on the move's foreign key to the warehouse and then meets private.apply_stock_move, which locks the row FOR KEY SHARE and refuses
  -- an inbound move into an inactive warehouse (so a stopped warehouse never receives stock).
  v_stopping := v_id is not null and v_cur.is_active and v_active is false;
  if v_stopping then
    if exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_id and sb.qty <> 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'has_stock')::text;
    end if;
    select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
      from (select distinct x.doc from (
              select t.number as doc from public.stock_transfers t
               where t.company_id = p_company_id and t.status in ('draft', 'sent') and (t.source_warehouse_id = v_id or t.dest_warehouse_id = v_id)
              union all
              select a.number from public.stock_adjustments a
               where a.company_id = p_company_id and a.status = 'draft' and a.warehouse_id = v_id
              union all
              select k.number from public.stock_counts k
               where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and k.warehouse_id = v_id
              union all
              select sv.number from public.stock_vouchers sv
               where sv.company_id = p_company_id and sv.status = 'draft' and sv.warehouse_id = v_id) x
            order by x.doc limit 20) d;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', v_docs)::text;
    end if;
  end if;

  if v_default is true then
    update public.warehouses w
       set is_default_sales = false, updated_at = now(), updated_by = auth.uid()
     where w.company_id = p_company_id and w.branch_id = v_branch and w.is_default_sales
       and w.id is distinct from v_id;
  end if;

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.warehouses (id, company_id, branch_id, code, name_ar, name_en, kind,
                                   is_default_sales, is_active, created_by)
    values (v_id, p_company_id, v_branch, v_code, v_name_ar, v_name_en, 'normal',
            coalesce(v_default, false), coalesce(v_active, true), auth.uid());
  else
    update public.warehouses w
       set code = coalesce(v_code, w.code),
           name_ar = coalesce(v_name_ar, w.name_ar),
           name_en = case when p_warehouse ? 'name_en' then v_name_en else w.name_en end,
           is_default_sales = coalesce(v_default, w.is_default_sales),
           is_active = coalesce(v_active, w.is_active),
           updated_at = now(), updated_by = auth.uid()
     where w.id = v_id and w.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;
revoke execute on function public.warehouse_upsert(uuid, jsonb) from public, anon;
grant execute on function public.warehouse_upsert(uuid, jsonb) to authenticated;

-- ==== BEGIN BACKFILL WH-1 ====
do $$
begin
  -- O30: a branch with an active normal warehouse and no default sales warehouse gets its oldest active normal warehouse as the default
  -- (idempotent: a branch that has one is not touched; production holds none in that state). The audit trigger records the change.
  update public.warehouses w
     set is_default_sales = true, updated_at = now()
   where w.id in (select distinct on (x.company_id, x.branch_id) x.id
                    from public.warehouses x
                   where x.kind = 'normal' and x.is_active
                     and not exists (select 1 from public.warehouses d
                                      where d.company_id = x.company_id and d.branch_id = x.branch_id and d.is_default_sales)
                   order by x.company_id, x.branch_id, x.created_at, x.id);
end $$;
-- ==== END BACKFILL WH-1 ====
