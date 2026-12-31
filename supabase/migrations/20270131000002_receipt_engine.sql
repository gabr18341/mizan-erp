-- T013 file 2 of PR 2: the stock engine and the counts know a receipt note.
--  A. The exact undo (a purchase_return with its own amount) is also for the source 'receipt_note', under the same rules: one receipt of the same document line, warehouse,
--     item, batch and quantity, not undone yet.
--  B. A receipt note is priced by its AMOUNT (its share of 1144), not by a unit cost; it sets the last purchase cost all the same, as a purchase does.
--  C. In a count, the reversal of a receipt note takes the clock of the note it reverses, as the cancel of a purchase does.
-- Nothing calls the engine with this source yet: safe alone. Every other source goes through the same statements as before.
set local lock_timeout = '5s';

-- ================================================================ private.apply_stock_move (latest earlier body: 20270126000003_delivery_engine.sql)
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
  v_negq numeric;        -- N-4: an outbound move, the base quantity that went below zero (company quantity Q, normal warehouses)
  v_covq numeric;        -- N-4: an inbound move, the base quantity that filled a company deficit: least(qty, greatest(-Q, 0))
  v_rev uuid;            -- N-4: an inbound move, the earlier outbound move of the same source it reverses
/*T12>*/  v_pool boolean := coalesce(p_move_type in ('reserve', 'release'), false);               -- the average and value alone: the goods stay where they are
  v_phys boolean := coalesce(p_move_type in ('delivery', 'delivery_reversal'), false);    -- the goods alone: they left the average at their invoice
  v_resv numeric := 0;   -- what is reserved of the item: company-wide
  v_here boolean := false;       -- an issue from a warehouse where some of the item is sold and not delivered
  v_left numeric;        -- the available of the warehouse/*<T12*/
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
                                                'manual_issue', 'manual_receipt'/*T12>*/, 'reserve', 'release', 'delivery', 'delivery_reversal'/*<T12*/) then          -- SV-a
    v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'invalid');
  elsif p_base_qty is not null and p_base_qty <> 0
        and ((p_move_type in ('sale', 'purchase_return', 'transfer_out', 'write_off', 'opening_reversal', 'manual_issue'/*T12>*/, 'reserve', 'delivery'/*<T12*/) and p_base_qty > 0)          -- SV-a
             or (p_move_type in ('purchase_receipt', 'sale_return', 'transfer_in', 'opening', 'write_off_reversal', 'manual_receipt'/*T12>*/, 'release', 'delivery_reversal'/*<T12*/) and p_base_qty < 0)) then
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
    elsif p_base_qty < 0 and p_move_type is distinct from 'opening_reversal'
          /*T13-2 was "and not (p_move_type = 'purchase_return' and p_source_type = 'purchase_invoice')"*/and not (p_move_type = 'purchase_return' and p_source_type in ('purchase_invoice', 'receipt_note'))/*<T13-2*//*T12>*/ and p_move_type <> 'delivery'/*<T12*/ then   -- T5-4: the exact undo of a purchase invoice receipt
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'not_inbound');
    end if;
  end if;
  if p_move_type = 'write_off_reversal' and p_cost_amount is null then
    -- the exact original cost is the contract (like opening_reversal): a reversal without it would be priced at the current average
    v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'required');
  end if;
/*T12>*/  if (v_phys or p_move_type = 'release') and p_cost_amount is null then
    v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'required');
  end if;/*<T12*/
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
    if not v_wh.is_active and p_base_qty > 0 and p_move_type <> 'transfer_in'/*T12>*/ and not v_pool/*<T12*/ then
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
/*T12>*/    if v_transit and (v_pool or v_phys) then
      v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'transit');
    end if;/*<T12*/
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
    if v_item.track_batches and p_batch is null/*T12>*/ and not v_pool/*<T12*/ then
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
  -- T5-4 (decision J): an exact purchase_return undoes a receipt of the SAME purchase invoice line (item, batch, warehouse, quantity) that no
  -- purchase_return of that line has undone yet; anything else is refused (source_line_id/not_found | conflict)
  if p_move_type = 'purchase_return' and p_cost_amount is not null then
    if not exists (select 1 from public.stock_moves m
                    where m.company_id = p_company and m.move_type = 'purchase_receipt' and m.source_type = p_source_type and m.source_id = p_source_id
                      and m.source_line_id is not distinct from p_source_line_id and m.item_id = p_item and m.warehouse_id = p_warehouse
                      and m.batch_id is not distinct from p_batch and m.qty = - p_base_qty) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'not_found')))::text;
    end if;
    if exists (select 1 from public.stock_moves m
                where m.company_id = p_company and m.move_type = 'purchase_return' and m.source_type = p_source_type and m.source_id = p_source_id
                  and m.source_line_id is not distinct from p_source_line_id and m.item_id = p_item and m.batch_id is not distinct from p_batch) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'conflict')))::text;
    end if;
  end if;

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
  if v_strict and not v_in and not v_transit and p_move_type not in ('count_adjust', 'opening_reversal'/*T12>*/, 'reserve'/*<T12*/) then
    select sb.qty into v_bal from public.stock_balances sb
     where sb.company_id = p_company and sb.warehouse_id = p_warehouse and sb.item_id = p_item and sb.batch_id is not distinct from p_batch;
    v_bal := coalesce(v_bal, 0);
    if v_bal - v_n < 0 then
      raise exception using errcode = 'P0001', message = 'INSUFFICIENT_STOCK',
        detail = jsonb_strip_nulls(jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch,
                                                      'available', trim_scale(greatest(v_bal, 0)), 'requested', trim_scale(v_n)))::text;
    end if;
  end if;

/*T12>*/  -- what is sold and still here is not for sale: the warehouse's available must cover the issue too. Asked only where something of the item is reserved (or is
  -- being reserved): elsewhere an issue is judged on its own balance alone, as before T012, whatever the item's other batches hold (one may be below zero)
  v_here := not v_in and not v_transit and exists (select 1 from public.stock_reserved sr where sr.warehouse_id = p_warehouse and sr.item_id = p_item and sr.company_id = p_company and sr.qty > 0);
  if v_strict and (v_here or p_move_type = 'reserve') and p_move_type not in ('count_adjust', 'opening_reversal', 'delivery') then
    v_left := private.stock_available(p_company, p_warehouse, p_item);
    if v_left - v_n < 0 then
      raise exception using errcode = 'P0001', message = 'INSUFFICIENT_STOCK',
        detail = jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'available', trim_scale(greatest(v_left, 0)), 'requested', trim_scale(v_n))::text;
    end if;
  end if;/*<T12*/
  -- ---------------------------------------------------------------- expired batch (issues for sale or transfer only)
  if not v_in and not v_transit and p_move_type in ('sale', 'transfer_out'/*T12>*/, 'delivery'/*<T12*/) and v_batch.id is not null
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
    -- N-4: a transit move does not change Q, so it neither goes below zero nor covers a deficit
    if v_in then v_covq := 0; else v_negq := 0; end if;
/*T12>*/  elsif v_phys then
    -- a delivery or its reversal: what the caller says it cost, and nothing of the average
    v_c := round(p_cost_amount / v_n, 10);
    v_amt := case when v_in then p_cost_amount else - p_cost_amount end;
    if v_in then v_covq := 0; else v_negq := 0; end if;/*<T12*/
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
/*T12>*/    -- less what is reserved: those goods left the average when their invoice was posted
    select coalesce(sum(sr.qty), 0) into v_resv from public.stock_reserved sr where sr.company_id = p_company and sr.item_id = p_item;
    v_q := v_q - v_resv;/*<T12*/
    -- N-4 (ruling S27): what this move did to the company deficit, recorded on its cost row. An outbound move: the part that went below zero
    -- (neg_qty); an inbound move: the part that filled the deficit open before it (covered_qty), 0 when it does not cross
    if v_in then
      v_covq := least(p_base_qty, greatest(- v_q, 0));
    else
      v_negq := least(v_n, greatest(v_n - greatest(v_q, 0), 0));
    end if;
    -- N-4: the outbound move this inbound move reverses: the latest earlier outbound move (created_at, id) of the same item, batch and source
    -- (source_type, source_id, source_line_id) in a normal warehouse that no other move reverses yet. Read under the item lock taken above, so
    -- "not reversed yet" cannot change until this transaction ends. Transit moves are quantity only and outside Q: they neither reverse nor are
    -- reversed (a transfer through transit links the destination's transfer_in to the source's transfer_out, the two moves that change Q).
    if v_in then
      select m.id into v_rev
        from public.stock_moves m
        join public.warehouses w on w.company_id = m.company_id and w.id = m.warehouse_id and w.kind <> 'transit'
       where m.company_id = p_company and m.source_type = p_source_type and m.source_id = p_source_id
         and m.source_line_id is not distinct from p_source_line_id and m.item_id = p_item and m.batch_id is not distinct from p_batch and m.qty < 0
         and not exists (select 1 from public.stock_move_costs z where z.company_id = p_company and z.reverses_move_id = m.id)
       order by m.created_at desc, m.id desc
       limit 1;
    end if;

    -- -------------------------------------------------------------- cost, amount and the new average and value (decision C)
    if not v_in then
      v_c := v_a;
      if p_cost_amount is not null then
        -- an EXACT issue (undoing a receipt, Task 4): the amount is the caller's. It must leave a consistent state: the value
        -- stays >= 0, the quantity stays >= 0 and reaching exactly 0 leaves exactly 0 value; otherwise cost_amount/invalid
        v_c := round(p_cost_amount / v_n, 10);
        v_amt := p_cost_amount;
        v_val_new := v_val - v_amt;
        -- T5-4 (decision J): the exact purchase_return (the cancel of a purchase invoice). THE CALLER OWNS THE AMOUNT: it passes the receipt's own
        -- cost_amount and posts exactly that to inventory (it reverses the invoice entry); the engine checks only that the move undoes a receipt of
        -- the same invoice line (above). When the item's value cannot carry that amount (the last units out, or a value below it after sales at a
        -- lower average) the stock gives up what it holds and the shortfall is the engine's cost difference (Dr inventory / Cr cogs), posted and
        -- recorded on this move's cost row like the difference of a receipt on a negative balance. Task 5's purchase returns pass no amount.
        if p_move_type = 'purchase_return' and v_q - v_n >= 0 and v_val >= 0 and (v_val_new < 0 or (v_q - v_n = 0 and v_val_new <> 0)) then
          v_val_new := 0;
          v_diff := p_cost_amount - v_val;
        end if;
        if v_val_new < 0 or v_q - v_n < 0 or (v_q - v_n = 0 and v_val_new <> 0) then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'cost_amount', 'code', 'invalid')))::text;
        end if;
        -- restored, not recomputed (R29) for opening_reversal; T5-4: an exact purchase_return recomputes the average from what is left
        v_avg := case when v_restore then coalesce(v_line_costs.avg_cost_before, v_a)
                      when v_q - v_n > 0 then greatest(round(v_val_new / (v_q - v_n), 10), 0)
                      else v_a end;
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
/*T12>*/  if not v_pool then                    -- a reservation moves no goods: private.reservation_move records it/*<T12*/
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
/*T12>*/  end if;/*<T12*/

/*T12 was "  if not v_transit then
    update public.item_costs ic"*/  if not v_transit and not v_phys then
    update public.item_costs ic/*<T12*/
       set avg_cost_base = v_avg,
           stock_value_base = v_val_new,
/*T13-2 was "           last_cost_base = case when v_in and not v_cost_null then v_c
"*/           last_cost_base = case when v_in and (not v_cost_null or (p_move_type = 'purchase_receipt' and p_source_type = 'receipt_note')) then v_c
/*<T13-2*/                                 when v_restore then v_line_costs.last_cost_before
                                 else ic.last_cost_base end,
           updated_at = now()
     where ic.item_id = p_item and ic.company_id = p_company;
  end if;

  -- ---------------------------------------------------------------- balancing cost-difference entry (receipt after a negative balance)
  if v_diff <> 0 then
    v_entry := private.post_journal(p_company, p_branch, v_date, 'stock_cost_diff', v_move,
      -- final fix wave A2: the memo names what happened; the exact purchase_return (the cancel of a purchase invoice, T5-4) has its own
      case when p_move_type = 'purchase_return' then 'فرق تكلفة إلغاء فاتورة شراء: قيمة المخزون أقل من تكلفة الاستلام'
           else 'فرق تكلفة استلام بعد رصيد سالب' end,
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

/*T12>*/  -- below the available (a delivery and a count are judged on the goods themselves)
  if (v_here or p_move_type = 'reserve') and p_move_type not in ('count_adjust', 'delivery') then
    v_left := private.stock_available(p_company, p_warehouse, p_item) - case when v_pool then v_n else 0 end;
    if v_left < 0 then
      v_warnings := v_warnings || jsonb_build_object('code', 'NEGATIVE_STOCK',
        'detail', jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch, 'balance', v_left));
      v_bal := 0;                       -- said once
    end if;
  end if;
  if v_pool then
    return jsonb_build_object('move_id', v_move, 'cost_base', v_c, 'cost_amount', v_amt, 'rounding_amount', v_rnd, 'warnings', v_warnings,
      'cost_diff_amount', - v_diff, 'entry_id', v_entry, 'avg_cost_before', v_a, 'last_cost_before', v_cost.last_cost_base, 'neg_qty', v_negq, 'covered_qty', v_covq);
  end if;/*<T12*/
  insert into public.stock_move_costs (move_id, company_id, unit_cost_base, cost_amount, cost_diff_amount, rounding_amount, journal_entry_id,
                                       avg_cost_before, last_cost_before, neg_qty, covered_qty, reverses_move_id)          -- N-4
  values (v_move, p_company, v_c, v_amt, - v_diff, v_rnd, v_entry,
          case when v_transit then null else v_a end, case when v_transit then null else v_cost.last_cost_base end, v_negq, v_covq, v_rev);

  if not v_in and v_bal < 0 then
    v_warnings := v_warnings || jsonb_build_object('code', 'NEGATIVE_STOCK',
      'detail', jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch, 'balance', v_bal));
  end if;

  return jsonb_build_object('move_id', v_move, 'cost_base', v_c, 'cost_amount', v_amt, 'rounding_amount', v_rnd, 'warnings', v_warnings);
end $$;

-- ================================================================ private.stock_count_figures (latest earlier body: 20270127000001_count_at_counting.sql)
create or replace function private.stock_count_figures(p_company uuid, p_count uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_k public.stock_counts%rowtype;
  v_tz text;
  v_last timestamptz;       -- the moment of the last counted line
  v_lines jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_x jsonb;
begin
  select * into v_k from public.stock_counts k where k.company_id = p_company and k.id = p_count;
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company;
  select max(l.counted_at) into v_last from public.stock_count_lines l where l.company_id = p_company and l.count_id = p_count and l.counted_qty is not null;

  -- the clock of a move (decision A); a cancellation or a reversal takes the clock of the move it reverses (decision A2), found by the link of its document: k is
  -- that link, o the move. Every move of a document has the document's clock, so its item, batch and warehouse are enough. A reversal is never reversed itself.
  -- "Not in the book at the start" is decided by the arrival alone (created_at > started_at)
  select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'seen_qty', x.seen, 'after_qty', x.aft, 'corrected_qty', x.cor, 'corrected_moves', x.n_cor, 'diff_qty', l.counted_qty - (l.book_qty_at_start + x.seen),
           'balance_qty', coalesce((select sum(sb.qty) from public.stock_balances sb where sb.company_id = p_company and sb.warehouse_id = v_k.warehouse_id and sb.item_id = l.item_id
                                                                                 and sb.batch_id is not distinct from l.batch_id), 0)) order by l.line_no), '[]'::jsonb)
    into v_lines
    from public.stock_count_lines l
    cross join lateral (
      select coalesce(sum(y.qty) filter (where y.at <= l.counted_at), 0) as seen, coalesce(sum(y.qty) filter (where y.at > l.counted_at), 0) as aft,
             coalesce(sum(y.qty) filter (where y.reverses and y.at <= l.counted_at and y.created_at > l.counted_at), 0) as cor,
             count(*) filter (where y.reverses and y.at <= l.counted_at and y.created_at > l.counted_at) as n_cor
        from (select m.qty, m.created_at, o.id is not null as reverses,
                     case when i.id is not null then least(i.client_created_at, e.created_at)                                   -- a till sale
                          when (e.move_date at time zone v_tz)::date < (e.created_at at time zone v_tz)::date then e.move_date    -- a document dated before the day it was entered
                          else e.created_at end as at
                from public.stock_moves m
                left join public.stock_adjustments v on m.move_type = 'write_off_reversal' and m.source_type = 'stock_adjustment_reversal' and v.company_id = m.company_id and v.id = m.source_id
                left join (values ('sale_return', 'sales_invoice', 'sale', 'sales_invoice'),                                  -- sales_invoice_cancel (a RETURN has the source sales_return)
                                  ('purchase_return', 'purchase_invoice', 'purchase_receipt', 'purchase_invoice'),            -- purchase_invoice_cancel (likewise)
/*T13-2>*/                                  ('purchase_return', 'receipt_note', 'purchase_receipt', 'receipt_note'),                    -- receipt_note_reverse/*<T13-2*/
                                  ('delivery_reversal', 'delivery_note', 'delivery', 'delivery_note'),                        -- delivery_note_reverse
                                  ('transfer_in', 'stock_transfer_cancel', 'transfer_out', 'stock_transfer'),                 -- stock_transfer_cancel, back in the warehouse it left
                                  ('write_off_reversal', 'stock_adjustment_reversal', 'write_off', 'stock_adjustment')        -- stock_adjustment_reverse
                          ) k(move_type, source_type, o_type, o_source) on k.move_type = m.move_type and k.source_type = m.source_type
                left join lateral (select p.id, p.move_type, p.source_type, p.source_id, p.move_date, p.created_at from public.stock_moves p
                                    where p.company_id = m.company_id and p.source_type = k.o_source and p.source_id = coalesce(v.reverses_id, m.source_id) and p.move_type = k.o_type
                                      and p.item_id = m.item_id and p.warehouse_id = m.warehouse_id and p.batch_id is not distinct from m.batch_id
                                   union all                                                                                    -- opening_stock_undo: the line of the reversal is the move
                                   select p.id, p.move_type, p.source_type, p.source_id, p.move_date, p.created_at from public.stock_moves p
                                    where m.move_type = 'opening_reversal' and p.company_id = m.company_id and p.id = m.source_line_id
                                   limit 1) o on true
                cross join lateral (select coalesce(o.move_type, m.move_type) as move_type, coalesce(o.source_type, m.source_type) as source_type, coalesce(o.source_id, m.source_id) as source_id,
                                           coalesce(o.move_date, m.move_date) as move_date, coalesce(o.created_at, m.created_at) as created_at) e
                left join public.sales_invoices i on e.move_type = 'sale' and e.source_type = 'sales_invoice' and i.company_id = m.company_id and i.id = e.source_id and i.origin = 'pos'
               where m.company_id = p_company and m.item_id = l.item_id and m.warehouse_id = v_k.warehouse_id
                 and m.batch_id is not distinct from l.batch_id and m.created_at > v_k.started_at) y) x
   where l.company_id = p_company and l.count_id = p_count and l.counted_qty is not null;

  -- the tills that sell from this warehouse (a till sells from its branch's sales warehouse only)
  if v_last is not null and exists (select 1 from public.warehouses w where w.company_id = p_company and w.id = v_k.warehouse_id and w.kind = 'normal' and w.is_default_sales and w.is_active) then
    select jsonb_agg(jsonb_build_object('id', t.id, 'code', t.code, 'name', t.name, 'last_sync_at', t.last_sync_at) order by t.code) into v_x
      from public.pos_terminals t
     where t.company_id = p_company and t.branch_id = v_k.branch_id and t.status = 'active'
       and (t.last_sync_at is null or t.last_sync_at < v_last)
       and exists (select 1 from public.pos_shifts s where s.company_id = p_company and s.terminal_id = t.id and s.status = 'open');
    if v_x is not null then
      v_warn := v_warn || jsonb_build_object('code', 'TILL_NOT_SYNCED', 'line', null, 'detail', jsonb_build_object('terminals', v_x));
    end if;
    -- sales a till uploaded and the server refused: when they are put right they leave the stock, though they were made before the counting
    select jsonb_build_object('count', count(*), 'numbers', coalesce(jsonb_agg(q.number order by q.number) filter (where q.n <= 10 and q.number is not null), '[]'::jsonb)) into v_x
      from (select s.payload ->> 'number' as number, row_number() over (order by s.created_at, s.id) as n
              from public.sync_issues s
             where s.company_id = p_company and s.branch_id = v_k.branch_id and s.status = 'open' and s.kind = 'rejected' and s.doc_type = 'invoice'
               and coalesce(least(private.pos_ts(s.payload -> 'client_created_at'), s.created_at) <= v_last, true)) q;
    if (v_x ->> 'count')::int > 0 then
      v_warn := v_warn || jsonb_build_object('code', 'TILL_SALES_WAITING', 'line', null, 'detail', v_x);
    end if;
  end if;
  return jsonb_build_object('lines', v_lines, 'warnings', v_warn);
end $$;
