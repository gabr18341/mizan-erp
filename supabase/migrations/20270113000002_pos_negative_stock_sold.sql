-- N5 item 2 (ruling 2026-12-10, owner informed): a sale COMPLETED on a POS device is not refused for stock when the company does not allow negative
-- stock. The goods left the shop and the money was taken (TRD 04 §4), so the device invoice posts, goes below zero, and opens ONE review issue with
-- the code NEGATIVE_STOCK_SOLD for someone who may adjust stock to look at (count, receipt, transfer, or accept). Back-office sales stay strict.
-- What the released code did (20270112000006, tested by pos/sync.test.sql test_pos_04 before this change): the engine raised INSUFFICIENT_STOCK,
-- pos_doc_sync rolled the document back and opened a REJECTED sync_issue holding the payload; no invoice, no stock move, no money in the books
-- until someone retried it after fixing the stock. That test now asserts the new behaviour.
-- Decisions:
--  A. The strictness comes from the company setting only (apply_stock_move and allocate_fefo read it), so the narrowest override is a
--     transaction-local setting, mizan.pos_sale_override = the id of the device invoice being posted, written ONLY by private.pos_doc_apply around
--     its call of private.pos_invoice_apply and cleared right after (a failure inside rolls it back with the document's subtransaction, or with the
--     whole request on a resolver retry). The engine honours it only for a 'sale' move whose source is THAT invoice, still a draft of origin 'pos';
--     allocate_fefo only for that invoice's warehouse. No public RPC parameter can set it; a back-office invoice is never origin 'pos', and the
--     draft of a device invoice exists only inside pos_invoice_apply. Back-office sales_invoice_post therefore stays strict (tested in the same
--     transaction right after a device sale).
--  B. NEGATIVE_STOCK_SOLD {lines:[{line, item_id, warehouse_id, batch_id?, balance}]} (quantities only, never cost) is added by private.pos_doc_apply
--     when the company is strict and the posted invoice carries the engine's NEGATIVE_STOCK warnings. It is a warning of the result (the device shows
--     it) and the review issue of the document: pos_issue_open creates it, or, when pos_invoice_apply already opened the document's review issue for
--     another code (a discount, a late shift ...), the warning is appended to that issue's error_detail.warnings (one review issue per document).
--  C. Accepting a review that holds NEGATIVE_STOCK_SOLD needs, besides pos.sync.resolve at the issue's branch, inventory.adjust at that branch (the
--     stock-adjustment permission: owner and branch_manager by default), like the approval rights the other review codes need (sync_issue_resolve,
--     round 2 R-3).
--  D. Cost effect: the sale is costed like any sale below zero under D2 (the current average of the item; zero average = ZERO_COST warning); the
--     true cost of the shortage is recorded when a later receipt fills it (stock_cost_diff, S25), and a return of such a sale follows S25-S27.
--     Nothing new is posted for the override itself.
-- Redefined (latest bodies; signatures, security definer, search_path, grants kept; changes marked "N5"): private.apply_stock_move (20261219000001),
-- private.allocate_fefo (20261218000004), private.pos_doc_apply and public.sync_issue_resolve (20270112000006).
set local lock_timeout = '5s';

-- ================================================================ private.apply_stock_move (latest earlier body: 20261219000001)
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
  -- N5 (ruling 2026-12-10): a sale a device COMPLETED (pos_sync, or a resolver's retry of it) is not refused for stock: the goods left the shop. The
  -- POS path (private.pos_doc_apply) names the invoice it is posting in the transaction-local setting mizan.pos_sale_override; only a 'sale' move of
  -- THAT invoice, still a draft of origin 'pos', is judged as allow_negative_stock = true (D2: it goes below zero with the NEGATIVE_STOCK warning).
  -- No RPC parameter reaches this: only private.pos_doc_apply writes the setting, and a POS-origin draft exists only inside that call.
  if v_strict and p_move_type = 'sale' and p_source_type = 'sales_invoice'
     and current_setting('mizan.pos_sale_override', true) = p_source_id::text
     and exists (select 1 from public.sales_invoices i
                  where i.company_id = p_company and i.id = p_source_id and i.origin = 'pos' and i.status = 'draft') then
    v_strict := false;
  end if;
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

-- ================================================================ private.allocate_fefo (latest earlier body: 20261218000004)
create or replace function private.allocate_fefo(
  p_company uuid, p_warehouse uuid, p_item uuid, p_base_qty numeric, p_at date)
returns table (batch_id uuid, base_qty numeric, expired boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_item public.items%rowtype;
  v_wh public.warehouses%rowtype;
  v_strict boolean := false;
  v_ovr text;                  -- N5: mizan.pos_sale_override
  v_avail numeric;
  v_block boolean;
  v_ids uuid[] := '{}';
  v_qty numeric[] := '{}';
  v_exp boolean[] := '{}';
  v_left numeric;
  v_take numeric;
  v_last uuid;
  v_last_exp date;
  v_exp_pos numeric := 0;
  v_is_exp boolean;
  r record;
begin
  if p_base_qty is null or p_base_qty <= 0 or p_base_qty <> round(p_base_qty, 6) or p_base_qty >= 100000000000000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'base_qty', 'code', 'invalid')))::text;
  end if;
  if p_at is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'at', 'code', 'invalid')))::text;
  end if;
  select * into v_item from public.items i where i.company_id = p_company and i.id = p_item;
  if not found or v_item.kind <> 'stock' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'item_id', 'code', 'not_found')))::text;
  end if;
  select * into v_wh from public.warehouses w where w.company_id = p_company and w.id = p_warehouse;
  if not found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'not_found')))::text;
  end if;

  if not v_item.track_batches then
    return query select null::uuid, p_base_qty, false;
    return;
  end if;

  select coalesce((c.settings ->> 'expired_batch_policy') = 'block', false),
         coalesce(c.settings -> 'allow_negative_stock' = 'false'::jsonb, false) and v_wh.kind <> 'transit'
    into v_block, v_strict
    from public.companies c where c.id = p_company;
  -- N5: the device sale of private.pos_doc_apply (see apply_stock_move): D2 stays on for THAT invoice's warehouse, so the shortage goes below zero on
  -- the last batch instead of INSUFFICIENT_STOCK
  v_ovr := current_setting('mizan.pos_sale_override', true);
  if v_strict and v_ovr ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and exists (select 1 from public.sales_invoices i
                  where i.company_id = p_company and i.id = v_ovr::uuid and i.origin = 'pos' and i.status = 'draft' and i.warehouse_id = p_warehouse) then
    v_strict := false;
  end if;

  v_left := p_base_qty;
  for r in
    select b.id, b.expiry_date, sb.qty
      from public.batches b
      join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
                                   and sb.warehouse_id = p_warehouse
     where b.company_id = p_company and b.item_id = p_item and sb.qty > 0
     order by b.expiry_date asc nulls last, b.created_at, b.id
  loop
    v_is_exp := r.expiry_date is not null and r.expiry_date < p_at;
    if v_block and v_is_exp then
      v_exp_pos := v_exp_pos + r.qty;
      continue;
    end if;
    v_take := least(v_left, r.qty);
    v_ids := v_ids || r.id;
    v_qty := v_qty || v_take;
    v_exp := v_exp || v_is_exp;
    v_last := r.id;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;

  if v_left > 0 then
    if v_strict then
      select coalesce(sum(sb.qty), 0) into v_avail from public.stock_balances sb
       where sb.company_id = p_company and sb.item_id = p_item and sb.warehouse_id = p_warehouse and sb.qty > 0;
      if v_avail < p_base_qty then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_STOCK',
          detail = jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse,
                                      'available', trim_scale(v_avail), 'requested', trim_scale(p_base_qty))::text;
      end if;
    end if;
    if v_block and v_exp_pos > 0 then
      raise exception using errcode = 'P0001', message = 'EXPIRED_BATCH',
        detail = jsonb_build_object('item_id', p_item, 'requested', p_base_qty, 'fresh', p_base_qty - v_left,
                                    'expired', v_exp_pos)::text;
    end if;
    if v_last is null then
      select b.id, b.expiry_date into v_last, v_last_exp
        from public.batches b
       where b.company_id = p_company and b.item_id = p_item
       order by (v_block and b.expiry_date is not null and b.expiry_date < p_at) asc,
                exists (select 1 from public.stock_balances sb
                         where sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
                           and sb.warehouse_id = p_warehouse) desc,
                b.expiry_date desc nulls first, b.created_at desc, b.id desc
       limit 1;
      if v_last is null then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'batch', 'code', 'no_batch')))::text;
      end if;
      v_ids := array[v_last];
      v_qty := array[v_left];
      v_exp := array[v_last_exp is not null and v_last_exp < p_at];
    else
      v_qty[cardinality(v_qty)] := v_qty[cardinality(v_qty)] + v_left;
    end if;
  end if;

  return query select x.b, x.q, x.e from unnest(v_ids, v_qty, v_exp) with ordinality as x(b, q, e, n) order by x.n;
end $$;

revoke execute on function private.apply_stock_move(uuid, uuid, uuid, uuid, uuid, numeric, numeric, text, text, uuid, uuid, timestamptz, numeric),
  private.allocate_fefo(uuid, uuid, uuid, numeric, date) from public, anon, authenticated;

-- ================================================================ private.pos_doc_apply (latest earlier body: 20270112000006)
-- Same dispatch. N5: a device invoice is posted under mizan.pos_sale_override (decision A), then NEGATIVE_STOCK_SOLD is added (decision B).
create or replace function private.pos_doc_apply(p_company uuid, p_term public.pos_terminals, p_type text, p_doc jsonb, p_batch uuid, p_uploader uuid,
                                                 p_resolver uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_r jsonb;
  v_neg jsonb;
  v_w jsonb;
  v_id uuid;
  v_issue uuid;
begin
  if p_type = 'invoice' then
    perform set_config('mizan.pos_sale_override', coalesce(private.pos_uuid(p_doc -> 'client_uuid')::text, ''), true);
    v_r := private.pos_invoice_apply(p_company, p_term, p_doc, p_batch, p_uploader, p_resolver);
    perform set_config('mizan.pos_sale_override', '', true);
    if exists (select 1 from public.companies c where c.id = p_company and c.settings -> 'allow_negative_stock' = 'false'::jsonb) then
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('line', w -> 'line', 'item_id', w -> 'detail' -> 'item_id',
                                                            'warehouse_id', w -> 'detail' -> 'warehouse_id', 'batch_id', w -> 'detail' -> 'batch_id',
                                                            'balance', w -> 'detail' -> 'balance')) order by n)
        into v_neg
        from jsonb_array_elements(coalesce(v_r -> 'warnings', '[]'::jsonb)) with ordinality x(w, n)
       where w ->> 'code' = 'NEGATIVE_STOCK';
      if v_neg is not null then
        v_w := jsonb_build_object('code', 'NEGATIVE_STOCK_SOLD', 'detail', jsonb_build_object('lines', v_neg));
        v_id := (v_r ->> 'id')::uuid;
        v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, 'invoice', v_id, 'review', 'NEGATIVE_STOCK_SOLD',
                                          jsonb_build_object('warnings', jsonb_build_array(v_w)), p_doc, v_id, p_uploader);
        -- the document's review issue already opened for another code: the warning joins it
        update public.sync_issues i
           set error_detail = jsonb_set(coalesce(i.error_detail, '{}'::jsonb), '{warnings}',
                                        coalesce(i.error_detail -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w))
         where i.company_id = p_company and i.id = v_issue
           and not (coalesce(i.error_detail -> 'warnings', '[]'::jsonb) @> '[{"code": "NEGATIVE_STOCK_SOLD"}]'::jsonb);
        v_r := v_r || jsonb_build_object('warnings', coalesce(v_r -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w), 'issue_id', v_issue);
      end if;
    end if;
    return v_r;
  elsif p_type = 'shift' then
    return private.pos_shift_apply(p_company, p_term, p_doc, p_uploader, p_resolver);
  elsif p_type = 'cash_movement' then
    return private.pos_cash_move_apply(p_company, p_term, p_doc, p_uploader, p_batch, p_resolver);
  elsif p_type = 'shift_close' then
    return private.pos_shift_close_sync(p_company, p_term, p_doc, p_uploader, p_resolver);
  end if;
  raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED';
end $$;
revoke execute on function private.pos_doc_apply(uuid, public.pos_terminals, text, jsonb, uuid, uuid, uuid) from public, anon, authenticated;

-- ================================================================ sync_issue_resolve (latest earlier body: 20270112000006)
-- Same signature, rules and result. N5: 'accept' of a review holding NEGATIVE_STOCK_SOLD also needs inventory.adjust at the issue's branch (decision C).
create or replace function public.sync_issue_resolve(p_company_id uuid, p_issue_id uuid, p_action text, p_payload jsonb default null, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_i public.sync_issues%rowtype;
  v_t public.pos_terminals%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_doc jsonb;
  v_r jsonb;
  v_inv uuid;
  v_reason text := nullif(btrim(p_reason), '');
  v_upl uuid;
  v_items uuid[];
begin
  v_member := private.authorize(p_company_id, 'pos.sync.resolve');
  select * into v_i from public.sync_issues i where i.company_id = p_company_id and i.id = p_issue_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.sync.resolve', v_i.branch_id);
  if p_action is null or p_action not in ('retry', 'discard', 'accept') then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_discardable');
  elsif p_action = 'accept' and v_i.kind <> 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_applicable');
  end if;
  if v_i.status <> 'open' then
    v_errors := v_errors || jsonb_build_object('field', 'issue_id', 'code', 'not_open');
  end if;
  if p_action = 'retry' and (v_i.kind = 'review' or v_i.error_code = 'CLIENT_UUID_CONFLICT') then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_retryable');
  end if;
  if v_reason is not null and char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'rejected' and v_i.doc_type = 'invoice' and v_reason is null then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
  end if;
  if p_payload is not null then
    if p_action is distinct from 'retry' or jsonb_typeof(p_payload) <> 'object'
       or private.pos_uuid(case when v_i.doc_type = 'shift_close' then p_payload -> 'shift_client_uuid' else p_payload -> 'client_uuid' end) is distinct from v_i.client_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'invalid');
    elsif v_i.doc_type <> 'invoice'
       or (p_payload - array['customer_id', 'number', 'lines']) is distinct from (v_i.device_payload - array['customer_id', 'number', 'lines'])
       or jsonb_typeof(p_payload -> 'lines') is distinct from jsonb_typeof(v_i.device_payload -> 'lines')
       or (jsonb_typeof(p_payload -> 'lines') = 'array'
           and exists (select 1
                         from jsonb_array_elements(v_i.device_payload -> 'lines') with ordinality o(e, n)
                         full join jsonb_array_elements(p_payload -> 'lines') with ordinality q(e, n) on q.n = o.n
                        where case when jsonb_typeof(o.e) = 'object' then o.e - array['item_id', 'item_unit_id', 'batch_id'] else o.e end
                              is distinct from case when jsonb_typeof(q.e) = 'object' then q.e - array['item_id', 'item_unit_id', 'batch_id'] else q.e end))
       or (jsonb_typeof(p_payload -> 'lines') is distinct from 'array' and p_payload -> 'lines' is distinct from v_i.device_payload -> 'lines') then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'edit_not_allowed');
    end if;
  end if;
  perform private.pos_fail(v_errors);

  if p_action = 'retry' then
    v_doc := coalesce(p_payload, v_i.payload);
    -- the locks in pos_sync's order (round 1, m5): the credit customer, then the items, then the document's advisory lock
    if v_i.doc_type = 'invoice' then
      perform 1 from public.customers c
       where c.company_id = p_company_id
         and c.id = case when (v_doc ->> 'customer_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (v_doc ->> 'customer_id')::uuid end
         and jsonb_typeof(v_doc -> 'payments') = 'array'
         and exists (select 1 from jsonb_array_elements(v_doc -> 'payments') p where jsonb_typeof(p) = 'object' and p ->> 'method' = 'credit')
       for no key update;
      select array_agg(i.id order by i.id) into v_items from public.items i
       where i.company_id = p_company_id
         and i.id in (select case when jsonb_typeof(l) = 'object' and (l ->> 'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                  then (l ->> 'item_id')::uuid end
                        from jsonb_array_elements(case when jsonb_typeof(v_doc -> 'lines') = 'array' then v_doc -> 'lines' else '[]'::jsonb end) l);
      perform private.lock_items(v_items);
    end if;
    perform pg_advisory_xact_lock(hashtextextended('pos:' || p_company_id::text || ':' || v_i.client_uuid::text, 0));   -- as pos_doc_sync (E2-I1)
    select * into v_t from public.pos_terminals t where t.company_id = p_company_id and t.id = v_i.terminal_id;
    v_upl := v_i.uploader_member_id;                                            -- not null (round 2, r-m3)
    v_r := private.pos_doc_apply(p_company_id, v_t, v_i.doc_type, v_doc, v_i.batch_id, v_upl, v_member);
    v_inv := case when v_i.doc_type = 'invoice' then (v_r ->> 'id')::uuid end;
    update public.sync_issues i
       set status = 'resolved', resolution = 'retry', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, invoice_id = v_inv,
           payload = v_doc, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'retry', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'uploader_member_id', v_upl,
                         'resolver_member_id', v_member, 'review_issue_id', v_r -> 'issue_id', 'review', v_r -> 'warnings', 'reason', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'retry', 'invoice_id', v_inv, 'invoice_number', v_r ->> 'number',
                              'warnings', coalesce(v_r -> 'warnings', '[]'::jsonb))
           || case when v_r ? 'issue_id' then jsonb_build_object('review_issue_id', v_r -> 'issue_id') else '{}'::jsonb end;
  end if;
  -- round 2 (R-3): accepting a review of a discount / credit / price needs the matching approval right at the branch, besides pos.sync.resolve
  if p_action = 'accept' then
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'DISCOUNT\_%') then
      perform private.authorize(p_company_id, 'sales.discount.approve', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'CREDIT\_%') then
      perform private.authorize(p_company_id, 'sales.credit.override', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'PRICE_OVERRIDE_UNAPPROVED') then
      perform private.authorize(p_company_id, 'pos.price.override', v_i.branch_id);
    end if;
    -- N5: a device sale that took the stock below zero in a company that does not allow it is accepted by who may adjust stock at the branch
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'NEGATIVE_STOCK_SOLD') then
      perform private.authorize(p_company_id, 'inventory.adjust', v_i.branch_id);
    end if;
  end if;
  if p_action = 'accept' then
    update public.sync_issues i
       set status = 'resolved', resolution = 'reviewed', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'accept', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                         'warnings', v_i.error_detail -> 'warnings', 'resolver_member_id', v_member, 'note', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'reviewed', 'invoice_id', v_i.invoice_id);
  end if;
  update public.sync_issues i
     set status = 'discarded', resolution = 'discard', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
   where i.company_id = p_company_id and i.id = v_i.id;
  perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
    jsonb_build_object('action', 'discard', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                       'resolver_member_id', v_member, 'reason', v_reason));
  return jsonb_build_object('id', v_i.id, 'status', 'discarded', 'resolution', 'discard');
end $$;
revoke execute on function public.sync_issue_resolve(uuid, uuid, text, jsonb, text) from public, anon;
grant execute on function public.sync_issue_resolve(uuid, uuid, text, jsonb, text) to authenticated;
