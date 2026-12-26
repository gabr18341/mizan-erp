-- T012 file 7 of 7: a sales invoice has a warehouse for each line and a choice between delivering now and later. From this file on a 'later' invoice is possible.
-- Decisions:
--  A. New JSON keys, no new argument: sales_invoice_save_draft {delivery_mode, lines[].warehouse_id}, sales_quote_save {lines[].warehouse_id}, sales_return_post
--     {undelivered, lines[].warehouse_id}. A caller that sends none of them gets what it got before.
--  B. A line's warehouse is a normal, active warehouse of the document's branch (branch_mismatch): checked at the save and again, locked, at the posting. All the lines
--     of the entries carry that branch, so no inter-branch line (1155) appears.
--  C. An IMMEDIATE invoice posts what it posted: the same moves in the same order, the same amounts and entries; each move is of its line's warehouse. A back-office
--     invoice also gets a numbered delivery note for each warehouse (a paper: private.delivery_note_issue); a till sale gets none.
--  D. A LATER invoice posts revenue and cost of sales at once: Dr cogs / Cr inventory_undelivered (1143) at the average of that moment. Its goods stay and are reserved;
--     no batch is named (batch_id/later_delivery): it is chosen at the delivery.
--  E. CANCEL of a later invoice: only with nothing delivered (IN_USE {has_deliveries}: reverse its notes first); everything is released at the frozen cost.
--  F. A RETURN of a later invoice takes back delivered goods only. {undelivered: true} cancels goods never delivered: the same credit note (proportional money, refund
--     rows, number), no stock move; Dr 1143 / Cr cogs. The parts of a line over both kinds add up to the line to the cent (they share the cumulative arithmetic).
--  G. WHAT A CANCELLED REST GIVES BACK TO COST OF SALES (owner's question Q1): the REAL cost, as a return does under rulings S25 / S27. It differs from the invoice's cost
--     only for goods sold below zero that a receipt has covered since; 1143 closes at the invoice's cost and the difference goes to inventory. The choice is ONE
--     expression, marked «Q1» in private.later_return_alloc: null there = the invoice's cost only.
--  I. The paper and the shared link of such a credit note say what it is: document_view gives document.undelivered = true (the key is absent on every other paper).
--  H. The return replay reads private.item_pool_moves, so reservations between a sale and its return are seen (also for an immediate sale).
set local lock_timeout = '5s';

-- ================================================================ private.line_warehouse_errors
-- The warehouses the stock lines of a draft are sold from, locked FOR KEY SHARE by id (a stop waits, or is seen): one error a line. p_lines [{line, warehouse_id}].
create or replace function private.line_warehouse_errors(p_company uuid, p_branch uuid, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform 1 from public.warehouses w where w.company_id = p_company and w.id in (select x.warehouse_id from jsonb_to_recordset(p_lines) as x(warehouse_id uuid)) order by w.id for key share;
  return (select coalesce(jsonb_agg(jsonb_build_object('line', x.line, 'field', 'warehouse_id', 'warehouse_id', x.warehouse_id,
                   'code', case when w.id is null then 'not_found' when w.kind = 'transit' then 'transit' when w.branch_id is distinct from p_branch then 'branch_mismatch' else 'inactive' end)
                   order by x.line), '[]'::jsonb)
            from jsonb_to_recordset(p_lines) as x(line int, warehouse_id uuid)
            left join public.warehouses w on w.company_id = p_company and w.id = x.warehouse_id
           where w.id is null or w.kind = 'transit' or (p_branch is not null and w.branch_id is distinct from p_branch) or not w.is_active);
end $$;

-- ================================================================ private.later_return_alloc
-- What p_qty (base unit) of a line of a 'later' invoice costs when it comes back (p_undelivered false: delivered goods, to their batches) or is cancelled before its
-- delivery (true: no batch). p_cov is the replay's cover of the line's reservation (see sales_return_post, S25): the units sold below zero that receipts covered
-- since, and what those cost. The cost is the line's, f(r) = booked cost of the uncovered part first, then the receipts' cost, over everything of the line that came back
-- before, of both kinds. Result {alloc: [{batch_id, seg, base_qty, cost}]} or {error: {field, code, ..}} in base units / the line's factor.
create or replace function private.later_return_alloc(p_company uuid, p_line uuid, p_factor numeric, p_qty numeric, p_cov jsonb, p_batch uuid, p_batches jsonb, p_undelivered boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_r public.sales_line_reservations%rowtype;
  v_k numeric;             -- the frozen cost of the line
  v_cq numeric;            -- covered since
  v_cc numeric;            -- what the covers cost
  v_ub numeric;            -- booked cost of the uncovered part
  v_u numeric;             -- uncovered
  v_q0 numeric;            -- came back before: quantity and cost
  v_c0 numeric;
  v_seg numeric;           -- of p_qty, from the uncovered part
  v_cost numeric;
  v_cost1 numeric;
  v_out jsonb := '[]'::jsonb;
  v_left numeric := p_qty;
  v_take numeric;
  v_s numeric;
  v_done numeric[] := array[0, 0];
  v_paid numeric[] := array[0, 0];
  v_segq numeric[];
  v_segc numeric[];
  v_part numeric;
  v_i int;
  a record;
begin
  select * into strict v_r from public.sales_line_reservations r where r.company_id = p_company and r.line_id = p_line;
  select k.cost_amount into strict v_k from public.sales_line_reservation_costs k where k.company_id = p_company and k.line_id = p_line;
  select coalesce(sum((c ->> 'q')::numeric), 0), coalesce(sum((c ->> 'c')::numeric), 0) into v_cq, v_cc from jsonb_array_elements(p_cov) c;
  v_u := v_r.sold_qty - v_cq;
  v_ub := v_k - v_k * v_cq / v_r.sold_qty;
  select coalesce(sum(x.q), 0), coalesce(sum(x.c), 0) into v_q0, v_c0 from (
    select m.qty as q, k.cost_amount as c from public.sales_return_lines l
      join public.stock_moves m on m.company_id = l.company_id and m.source_type = 'sales_return' and m.source_id = l.return_id and m.source_line_id = l.id
      join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
     where l.company_id = p_company and l.original_line_id = p_line
    union all
    select - m.qty, k.cost_amount from public.stock_reservation_moves m join public.stock_reservation_move_costs k on k.company_id = m.company_id and k.move_id = m.id
     where m.company_id = p_company and m.line_id = p_line and m.kind = 'release') x;
  v_seg := least(p_qty, greatest(v_u - v_q0, 0));
  v_cost := greatest(round(case when v_u > 0 then v_ub * least(v_q0 + p_qty, v_u) / v_u else 0 end + case when v_cq > 0 then v_cc * greatest(v_q0 + p_qty - v_u, 0) / v_cq else 0 end, 2) - v_c0, 0);
  v_cost1 := case when v_seg > 0 then least(v_cost, greatest(round(v_ub * (v_q0 + v_seg) / v_u, 2) - v_c0, 0)) else 0 end;
  v_segq := array[v_seg, p_qty - v_seg];
  v_segc := array[v_cost1, v_cost - v_cost1];
  if p_undelivered then
    if v_cq = 0 then             -- nothing sold below zero was covered since: the cost is the frozen part itself, to the cent what 1143 gives up, and 1141 takes no part
      return jsonb_build_object('alloc', jsonb_build_array(jsonb_build_object('batch_id', null, 'seg', 1, 'base_qty', p_qty, 'cost', null)));
    end if;
    for v_i in 1 .. 2 loop
      if v_segq[v_i] > 0 then
        v_out := v_out || jsonb_build_object('batch_id', null, 'seg', v_i, 'base_qty', v_segq[v_i],
          'cost', /* Q1: the real cost, as a return. For the invoice's cost only: null */ v_segc[v_i]);
      end if;
    end loop;
    return jsonb_build_object('alloc', v_out);
  end if;

  -- the batches the goods were delivered from, less what came back to each: the earliest expiry first, or as the caller says
  for a in select d.batch_id, d.q as sold_q, coalesce(b.q, 0) as ret_q
             from (select l.batch_id, sum(l.base_qty) as q from public.delivery_note_lines l join public.delivery_notes n on n.company_id = l.company_id and n.id = l.note_id
                    where l.company_id = p_company and l.invoice_line_id = p_line and n.status = 'posted' group by l.batch_id) d
             left join (select m.batch_id, sum(m.qty) as q from public.sales_return_lines l
                          join public.stock_moves m on m.company_id = l.company_id and m.source_type = 'sales_return' and m.source_id = l.return_id and m.source_line_id = l.id
                         where l.company_id = p_company and l.original_line_id = p_line group by m.batch_id) b on b.batch_id is not distinct from d.batch_id
             left join public.batches bt on bt.company_id = p_company and bt.id = d.batch_id
            order by bt.expiry_date nulls last, bt.batch_no, d.batch_id loop
    if p_batches is not null then
      v_take := coalesce((select sum((x ->> 'base_qty')::numeric) from jsonb_array_elements(p_batches) x where (x ->> 'batch_id')::uuid is not distinct from a.batch_id), 0);
      if v_take > a.sold_q - a.ret_q then
        return jsonb_build_object('error', jsonb_build_object('field', 'batches', 'code', 'exceeds_returnable', 'batch_id', a.batch_id, 'sold', trim_scale(a.sold_q / p_factor),
                                  'returned', trim_scale(a.ret_q / p_factor), 'returnable', trim_scale((a.sold_q - a.ret_q) / p_factor)));
      end if;
    elsif p_batch is not null and a.batch_id is distinct from p_batch then
      continue;
    else
      v_take := least(a.sold_q - a.ret_q, v_left);
    end if;
    v_left := v_left - greatest(v_take, 0);
    for v_i in 1 .. 2 loop
      v_s := least(v_take, v_segq[v_i] - v_done[v_i]);
      continue when v_s <= 0;
      v_done[v_i] := v_done[v_i] + v_s;
      v_part := round(v_segc[v_i] * v_done[v_i] / v_segq[v_i], 2) - v_paid[v_i];
      v_paid[v_i] := v_paid[v_i] + v_part;
      v_out := v_out || jsonb_build_object('batch_id', a.batch_id, 'seg', v_i, 'base_qty', v_s, 'cost', v_part);
      v_take := v_take - v_s;
    end loop;
  end loop;
  if v_left > 0 then
    return jsonb_build_object('error', case
      when p_batches is not null or (p_batch is not null and not exists (select 1 from public.delivery_note_lines l join public.delivery_notes n on n.company_id = l.company_id and n.id = l.note_id
                                        where l.company_id = p_company and l.invoice_line_id = p_line and l.batch_id = p_batch and n.status = 'posted'))
        then jsonb_build_object('field', case when p_batches is not null then 'batches' else 'batch_id' end, 'code', 'not_original')
      else jsonb_build_object('field', 'qty', 'code', 'exceeds_returnable', 'returnable', trim_scale((p_qty - v_left) / p_factor)) end);
  end if;
  return jsonb_build_object('alloc', v_out);
end $$;
revoke execute on function private.line_warehouse_errors(uuid, uuid, jsonb), private.later_return_alloc(uuid, uuid, numeric, numeric, jsonb, uuid, jsonb, boolean) from public, anon, authenticated;

-- ================================================================ private.sales_doc_lines (latest earlier body: 20270112000002_sales_invoices.sql)
create or replace function private.sales_doc_lines(p_company uuid, p_lines jsonb, p_discount numeric, p_invoice boolean,
                                                   p_branch uuid, p_price_list uuid, p_currency text, p_rate numeric, p_override boolean)
returns jsonb
language plpgsql set search_path = ''
as $mzsdl$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_rows jsonb := '[]'::jsonb;
  v_out jsonb := '[]'::jsonb;
  v_line jsonb;
  v_row jsonb;
  v_i int := 0;
  v_k text;
  v_n0 int;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_iu public.item_units%rowtype;
  v_iuf boolean;
  v_txt text;
  v_qty numeric;
  v_base numeric;
  v_price numeric;
  v_listp numeric;
  v_native numeric;
  v_list uuid := p_price_list;
  v_step numeric;
  v_disc numeric;
  v_gross numeric;
  v_fx jsonb;
  v_tax public.taxes%rowtype;
  v_taxf boolean;
  v_taxid uuid;
  v_sent uuid;
  v_taxbad boolean;
  v_rused boolean := false;
  v_batch uuid;
  v_wfb boolean;
  v_h numeric := coalesce(p_discount, 0);
  v_bcents numeric;
  v_shares numeric[];
  v_after numeric;
  v_net numeric;
  v_tx numeric;
  v_sub numeric := 0;
  v_dt numeric := 0;
  v_tt numeric := 0;
  v_tot numeric := 0;
  v_nt numeric := 0;
/*T12>*/  v_lwh uuid;                -- the line's own warehouse/*<T12*/
begin
  if v_list is null then
    select l.id into v_list from public.price_lists l where l.company_id = p_company and l.is_default;
  end if;
  select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number' then (c.settings ->> 'price_rounding_step')::numeric end   -- only a JSON number counts (as item_lookup)
    into v_step from public.companies c where c.id = p_company;
  for v_line in select e from jsonb_array_elements(p_lines) e loop
    v_i := v_i + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_listp := null; v_native := null;
    v_item := null; v_itemf := false; v_iu := null; v_iuf := false; v_qty := null; v_base := null; v_price := null; v_disc := 0; v_gross := null;
    v_tax := null; v_taxf := false; v_taxid := null; v_batch := null; v_wfb := false;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_line) k loop
      if v_k not in ('item_id', 'item_unit_id', 'qty', 'unit_price', 'discount', 'tax_id', 'batch_id', 'weight_from_barcode'/*T12>*/, 'warehouse_id'/*<T12*/) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
/*T12>*/    v_lwh := null;
    if coalesce(jsonb_typeof(v_line -> 'warehouse_id'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'warehouse_id') <> 'string' or (v_line ->> 'warehouse_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'warehouse_id', 'code', 'invalid');
      else
        v_lwh := (v_line ->> 'warehouse_id')::uuid;
        v_errors := v_errors || private.line_warehouse_errors(p_company, p_branch, jsonb_build_array(jsonb_build_object('line', v_i, 'warehouse_id', v_lwh)));
      end if;
    end if;/*<T12*/
    -- item
    if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
    elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
    else
      select * into v_item from public.items i where i.company_id = p_company and i.id = (v_line ->> 'item_id')::uuid for key share;
      v_itemf := found;
      if not v_itemf then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
      elsif not v_item.is_active then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
        v_itemf := false;
      end if;
    end if;
    -- unit
    if v_itemf then
      if coalesce(jsonb_typeof(v_line -> 'item_unit_id'), 'null') = 'null' then
        select * into v_iu from public.item_units u where u.company_id = p_company and u.item_id = v_item.id and u.unit_id = v_item.base_unit_id;
        v_iuf := found;
      elsif jsonb_typeof(v_line -> 'item_unit_id') <> 'string' or (v_line ->> 'item_unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_unit_id', 'code', 'invalid');
      else
        select * into v_iu from public.item_units u where u.company_id = p_company and u.item_id = v_item.id and u.id = (v_line ->> 'item_unit_id')::uuid;
        v_iuf := found;
        if not v_iuf then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_unit_id', 'code', 'not_found');
        end if;
      end if;
    end if;
    -- quantity
    v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
    if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
      v_qty := v_txt::numeric;
      if v_iuf then
        v_base := v_qty * v_iu.factor;
        if v_base <> round(v_base, 6) or v_base >= 100000000000000 or v_base <= 0 then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
          v_base := null;
        end if;
      end if;
    else
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
    end if;
    if v_itemf and v_iuf and v_qty is not null then
      v_fx := private.qty_fraction_check(p_company, v_item.id, v_iu.unit_id, v_qty, v_iu.factor);
      if v_fx is not null then
        v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
      end if;
    end if;
    -- price, discount
    v_txt := case when jsonb_typeof(v_line -> 'unit_price') in ('number', 'string') then v_line ->> 'unit_price' end;
    if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,4})?$' then
      v_price := v_txt::numeric;
    else
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_price', 'code', case when v_txt is null then 'required' else 'invalid' end);
    end if;
    -- the list price (frozen on the line), and the override rule
    if v_itemf and v_iuf then
      select coalesce(bp.price, lp.price) into v_native
        from (select 1) one
        left join public.branch_item_prices bp on bp.company_id = p_company and bp.branch_id = p_branch and bp.price_list_id = v_list and bp.item_unit_id = v_iu.id
        left join public.item_prices lp on lp.company_id = p_company and lp.price_list_id = v_list and lp.item_unit_id = v_iu.id;
      if v_native is not null then
        if v_item.price_currency = p_currency then
          v_listp := case when p_currency = 'SDG' then private.round_money(v_native) else v_native end;
        elsif p_rate is not null then
          v_listp := case when p_currency = 'SDG' then private.round_to_step(v_native * p_rate, v_step) else round(v_native / p_rate, 2) end;
          v_rused := true;
        end if;
      end if;
      if v_price is not null and not p_override and v_price is distinct from v_listp then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_price', 'code', 'not_list_price', 'list_price', v_listp);
      end if;
    end if;
    if v_qty is not null and v_price is not null then
      v_gross := private.round_money(v_qty * v_price);
      if v_gross >= 1000000000000 then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_price', 'code', 'invalid');
        v_gross := null;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'discount'), 'null') <> 'null' then
      v_txt := case when jsonb_typeof(v_line -> 'discount') in ('number', 'string') then v_line ->> 'discount' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
        v_disc := v_txt::numeric;
        if v_gross is not null and v_disc > v_gross then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'discount', 'code', 'exceeds');
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'discount', 'code', 'invalid');
      end if;
    end if;
    -- tax (ruling S22): the line's tax IS the item's tax. A tax_id sent that differs from it (a json null when the item has one, another tax, a tax when the
    -- item has none) is refused for every caller; absent = the item's tax.
    v_sent := null; v_taxbad := false;
    if v_line ? 'tax_id' and jsonb_typeof(v_line -> 'tax_id') <> 'null' then
      if jsonb_typeof(v_line -> 'tax_id') <> 'string' or (v_line ->> 'tax_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'invalid');
        v_taxbad := true;
      else
        v_sent := (v_line ->> 'tax_id')::uuid;
      end if;
    end if;
    if v_itemf then
      v_taxid := v_item.tax_id;
      if v_line ? 'tax_id' and not v_taxbad and v_sent is distinct from v_item.tax_id then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_item_tax', 'tax_id', v_item.tax_id);
      end if;
    end if;
    if v_taxid is not null then
      select * into v_tax from public.taxes t where t.company_id = p_company and t.id = v_taxid for key share;
      v_taxf := found;
      if not v_taxf then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_found');
      elsif not v_tax.is_active then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', v_tax.id);
        v_taxf := false;
      end if;
    end if;
    -- batch (an invoice of a tracked item may name one; absent = FEFO at post)
    if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' then
      if not p_invoice then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_allowed');
      elsif v_itemf and not v_item.track_batches then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
      elsif jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
      elsif v_itemf then
        select b.id into v_batch from public.batches b where b.company_id = p_company and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
        if v_batch is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
        end if;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'weight_from_barcode'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'weight_from_barcode') = 'boolean' then
        v_wfb := (v_line ->> 'weight_from_barcode')::boolean;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'weight_from_barcode', 'code', 'invalid');
      end if;
    end if;
    if jsonb_array_length(v_errors) = v_n0 then
      v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'item_unit_id', v_iu.id, 'unit_id', v_iu.unit_id, 'qty', trim_scale(v_qty),
        'factor', trim_scale(v_iu.factor), 'base_qty', trim_scale(v_base), 'unit_price', v_price, 'list_price', v_listp, 'gross', v_gross, 'discount', v_disc,
        'tax_id', v_tax.id, 'tax_rate', v_tax.rate, 'tax_inclusive', v_tax.is_inclusive, 'tax_account_out', v_tax.account_out,
        'batch_id', v_batch, 'weight_from_barcode', v_wfb, 'kind', v_item.kind, 'track_batches', v_item.track_batches/*T12>*/, 'warehouse_id', v_lwh/*<T12*/);
    end if;
  end loop;

  if jsonb_array_length(v_errors) = 0 then
    -- the invoice discount, spread over (gross - line discount) in cents by the largest-remainder method
    select coalesce(sum((r ->> 'gross')::numeric - (r ->> 'discount')::numeric), 0) * 100 into v_bcents from jsonb_array_elements(v_rows) r;
    if v_h * 100 > v_bcents then
      v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'exceeds');
    elsif v_h > 0 then
      select array_agg(x.share order by x.n) into v_shares from (
        with b as (select n, ((r ->> 'gross')::numeric - (r ->> 'discount')::numeric) * 100 as bc from jsonb_array_elements(v_rows) with ordinality t(r, n)),
             s as (select n, floor(v_h * 100 * bc / v_bcents) as fl, v_h * 100 * bc - floor(v_h * 100 * bc / v_bcents) * v_bcents as fr from b),
             rk as (select n, fl, row_number() over (order by fr desc, n) as rnk from s)
        select rk.n, (rk.fl + case when rk.rnk <= v_h * 100 - (select sum(fl) from rk) then 1 else 0 end) / 100 as share from rk) x;
    end if;
  end if;
  if jsonb_array_length(v_errors) = 0 then
    v_i := 0;
    for v_row in select e from jsonb_array_elements(v_rows) e loop
      v_i := v_i + 1;
      v_after := (v_row ->> 'gross')::numeric - (v_row ->> 'discount')::numeric - coalesce(v_shares[v_i], 0);
      if v_row ->> 'tax_rate' is null then
        v_net := v_after; v_tx := 0;
      else
        select t.net, t.tax into v_net, v_tx from private.compute_tax(v_after, (v_row ->> 'tax_rate')::numeric, (v_row ->> 'tax_inclusive')::boolean) t;
      end if;
      v_out := v_out || (v_row || jsonb_build_object('header_discount', coalesce(v_shares[v_i], 0), 'net', v_net, 'tax_amount', v_tx, 'line_total', v_net + v_tx));
      v_sub := v_sub + (v_row ->> 'gross')::numeric;
      v_dt := v_dt + (v_row ->> 'discount')::numeric + coalesce(v_shares[v_i], 0);
      v_tt := v_tt + v_tx;
      v_nt := v_nt + v_net;
      v_tot := v_tot + v_net + v_tx;
    end loop;
    if v_tot >= 1000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    end if;
  end if;
  return jsonb_build_object('errors', v_errors, 'rate_used', v_rused, 'rows', v_out, 'subtotal', v_sub, 'discount_total', v_dt, 'tax_total', v_tt, 'total', v_tot, 'net_total', v_nt);
end $mzsdl$;

-- ================================================================ public.sales_invoice_save_draft (latest earlier body: 20270123000020_customer_po_number.sql)
create or replace function public.sales_invoice_save_draft(p_company_id uuid, p_invoice jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_save$
declare
/*rq>*/  v_rqv jsonb;   -- expected_updated_at/*<rq*/
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_pre public.sales_invoices%rowtype;
  v_prev public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_wh public.warehouses%rowtype;
/*T12>*/  v_mode text;/*<T12*/
  v_whf boolean := false;
  v_branch uuid;
  v_bid uuid;
  v_cust public.customers%rowtype;
  v_custf boolean := false;
  v_cur text;
  v_pl uuid;
  v_allowed uuid;
  v_plr public.price_lists%rowtype;
  v_inv_date date;
  v_due date;
  v_txt text;
  v_disc numeric := 0;
  v_notes text;
  v_lines jsonb;
  v_calc jsonb;
  v_pay jsonb;
  v_pays jsonb := '[]'::jsonb;
  v_pset boolean := false;
  v_p jsonb;
  v_pi int := 0;
  v_n0 int;
  v_cash uuid;
  v_hash text;
  v_replay boolean := false;
  v_rate numeric;
  v_lr numeric;
  v_prate numeric;
  v_tz text;
  v_warn jsonb := '[]'::jsonb;
/*T9-C>*/  v_po text;     -- the customer's purchase order number/*<T9-C*/
/*T9-B>*/  v_min jsonb;   -- the lines under the items' lowest price/*<T9-B*/
begin
  perform private.authorize(p_company_id, 'sales.invoice.create');

  -- ---------------------------------------------------------------- shape
  if p_invoice is null or jsonb_typeof(p_invoice) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rqv := p_invoice -> 'expected_updated_at';
  p_invoice := p_invoice - 'expected_updated_at';
/*<rq*/
  for v_k in select k from jsonb_object_keys(p_invoice) k loop
    if v_k not in ('id', 'request_id', 'branch_id', 'warehouse_id', 'customer_id', 'invoice_date', 'due_date', 'price_list_id', 'currency', 'discount', 'notes',/*T9-C>*/ 'customer_po_number',/*<T9-C*/
                   'lines', 'payments'/*T12>*/, 'delivery_mode'/*<T12*/) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_invoice -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_invoice -> 'request_id') = 'string' and (p_invoice ->> 'request_id') ~* c_uuid then
      v_req := (p_invoice ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_invoice -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_invoice -> 'id') = 'string' and (p_invoice ->> 'id') ~* c_uuid then
      v_id := (p_invoice ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
/*T12>*/  if coalesce(jsonb_typeof(p_invoice -> 'delivery_mode'), 'null') <> 'null' and coalesce(p_invoice ->> 'delivery_mode', '') not in ('immediate', 'later') then
    v_errors := v_errors || jsonb_build_object('field', 'delivery_mode', 'code', 'invalid');
  end if;/*<T12*/
  v_lines := p_invoice -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the stored draft's branch
  if v_id is not null then
    select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'sales.invoice.create', v_pre.branch_id);
  end if;
  v_hash := md5((p_invoice - 'request_id' - 'id')::text);

  -- ---------------------------------------------------------------- the replay of a creation, after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('sales_invoice_save_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.sales_invoices i where i.company_id = p_company_id and i.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'sales.invoice.create', v_prev.branch_id);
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
    -- S7: only the creator, or a member who may cancel drafts at this branch, replaces a draft
    if v_id is not null and v_pre.created_by is distinct from v_uid
       and not (private.has_permission(p_company_id, 'sales.invoice.cancel') and private.can_access_branch(p_company_id, v_pre.branch_id)) then
      raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
    end if;
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;

    -- -------------------------------------------------------------- warehouse and branch
    if coalesce(jsonb_typeof(p_invoice -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'branch_id') <> 'string' or (p_invoice ->> 'branch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
      elsif not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = (p_invoice ->> 'branch_id')::uuid) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      else
        v_bid := (p_invoice ->> 'branch_id')::uuid;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'warehouse_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'warehouse_id') <> 'string' or (p_invoice ->> 'warehouse_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
      else
        select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_invoice ->> 'warehouse_id')::uuid for key share;   -- O29: a stop waits for this save
        v_whf := found;
        if not v_whf then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
        end if;
      end if;
    elsif v_bid is not null then
      select * into v_wh from public.warehouses w
       where w.company_id = p_company_id and w.branch_id = v_bid and w.kind = 'normal' and w.is_default_sales and w.is_active for key share;
      v_whf := found;
      if not v_whf then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
      end if;
    elsif v_id is not null then
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_pre.warehouse_id for key share;
      v_whf := found;
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    end if;
    if v_whf then
      if v_wh.kind = 'transit' or v_wh.branch_id is null then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
        v_whf := false;
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_wh.id);
      elsif v_bid is not null and v_wh.branch_id <> v_bid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'mismatch');
      end if;
    end if;
    if v_whf then
      v_branch := v_wh.branch_id;
      perform private.authorize(p_company_id, 'sales.invoice.create', v_branch);
    end if;

    -- -------------------------------------------------------------- customer, currency, price list
    if coalesce(jsonb_typeof(p_invoice -> 'customer_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'customer_id') <> 'string' or (p_invoice ->> 'customer_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
      else
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = (p_invoice ->> 'customer_id')::uuid for key share;
        v_custf := found;
        if not v_custf then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
        end if;
      end if;
    elsif v_id is not null and not (p_invoice ? 'customer_id') then
      select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_pre.customer_id for key share;
      v_custf := found;
    else
      select * into v_cust from public.customers c where c.company_id = p_company_id and c.is_cash_customer for key share;
      v_custf := found;
      if not v_custf then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
      end if;
    end if;
    if v_custf then
      if not v_cust.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
      elsif v_branch is not null and not v_cust.all_branches
            and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_branch) then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
      end if;
      v_cur := v_cust.currency;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'currency'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'currency') <> 'string' or (p_invoice ->> 'currency') not in ('SDG', 'USD') then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
      elsif v_cur is not null and (p_invoice ->> 'currency') <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
      end if;
    end if;
    -- the price list (ruling S21): the customer's default list (the company's default list when the customer has none, and for the cash customer). Another
    -- list needs pos.price.override (not_customer_list {price_list_id: the allowed one}); omitted or null = the allowed one, filled here.
    if coalesce(jsonb_typeof(p_invoice -> 'price_list_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'price_list_id') <> 'string' or (p_invoice ->> 'price_list_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
      else
        select * into v_plr from public.price_lists l where l.company_id = p_company_id and l.id = (p_invoice ->> 'price_list_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
        elsif not v_plr.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'inactive');
        else
          v_pl := v_plr.id;
        end if;
      end if;
    end if;
    if v_custf then
      v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.id = v_cust.price_list_id and l.is_active);
      if v_allowed is null then                                           -- no list, or the customer's list is stopped: the company default list
        v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.is_default);
        if v_cust.price_list_id is not null then
          v_warn := v_warn || jsonb_build_object('code', 'CUSTOMER_LIST_INACTIVE', 'detail', jsonb_build_object('price_list_id', v_cust.price_list_id));
        end if;
      end if;
      if v_pl is null then
        v_pl := v_allowed;
      elsif v_pl is distinct from v_allowed and not private.has_permission(p_company_id, 'pos.price.override') then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_allowed);
      end if;
    end if;

    -- -------------------------------------------------------------- dates, discount, notes
    if coalesce(jsonb_typeof(p_invoice -> 'invoice_date'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'invoice_date') = 'string' and (p_invoice ->> 'invoice_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_inv_date := (p_invoice ->> 'invoice_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'invalid');
      end if;
      if v_inv_date is not null and v_inv_date > (now() at time zone v_tz)::date then
        v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'due_date'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'due_date') = 'string' and (p_invoice ->> 'due_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_due := (p_invoice ->> 'due_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'discount'), 'null') <> 'null' then
      v_txt := case when jsonb_typeof(p_invoice -> 'discount') in ('number', 'string') then p_invoice ->> 'discount' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
        v_disc := v_txt::numeric;
      else
        v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'notes') = 'string' and char_length(btrim(p_invoice ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_invoice ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;

/*T9-C>*/    -- the customer's own purchase order number: digits as ASCII, trimmed; blank = none; a key that is not sent keeps what is stored
    if coalesce(jsonb_typeof(p_invoice -> 'customer_po_number'), 'null') <> 'null' then
      v_po := case when jsonb_typeof(p_invoice -> 'customer_po_number') = 'string' then private.trim_ws(private.customer_number_text(p_invoice ->> 'customer_po_number')) end;
      if v_po is null or char_length(v_po) > 60 or v_po ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
        v_errors := v_errors || jsonb_build_object('field', 'customer_po_number', 'code', 'invalid', 'max', 60);
      end if;
      v_po := nullif(v_po, '');
    end if;/*<T9-C*/
    -- -------------------------------------------------------------- lines
    -- the USD rate in force on the invoice date (today's for a draft without a date) converts USD-priced items to the invoice currency and back
    begin
      v_lr := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_inv_date));
    exception when sqlstate 'P0001' then
      v_lr := null;
    end;
    v_calc := private.sales_doc_lines(p_company_id, v_lines, v_disc, true, v_branch, v_pl, v_cur, v_lr, private.has_permission(p_company_id, 'pos.price.override'));
    v_errors := v_errors || (v_calc -> 'errors');
/*T12>*/    v_mode := coalesce(p_invoice ->> 'delivery_mode', v_pre.delivery_mode, 'immediate');
    if v_mode = 'later' then                                    -- the batch is chosen when the goods leave
      v_errors := v_errors || (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'line_no')::int, 'field', 'batch_id', 'code', 'later_delivery') order by (x ->> 'line_no')::int), '[]'::jsonb)
                                 from jsonb_array_elements(v_calc -> 'rows') x where x ->> 'batch_id' is not null);
    end if;/*<T12*/
    v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;      -- the rate the converted prices were resolved at (PRICE_RATE_CHANGED at post)
/*T9-B>*/    -- an item that is not for sale is refused (transfers, counts and returns take it; what is already posted stands)
    v_errors := v_errors || (select coalesce(jsonb_agg(jsonb_build_object('line', e.n, 'field', 'item_id', 'code', 'not_sellable') order by e.n), '[]'::jsonb)
                               from jsonb_array_elements(v_lines) with ordinality e(l, n)
                               join public.items i on i.company_id = p_company_id
                                    and i.id = case when jsonb_typeof(e.l) = 'object' and (e.l ->> 'item_id') ~* c_uuid then (e.l ->> 'item_id')::uuid end
                              where not i.is_sellable);
    if jsonb_array_length(v_errors) = 0 then
      v_min := private.min_price_lines(p_company_id, v_cur, v_lr, v_calc -> 'rows');
      if v_min <> '[]'::jsonb then
        v_warn := v_warn || jsonb_build_object('code', 'BELOW_MIN_PRICE', 'detail', jsonb_build_object('lines', v_min));
      end if;
    end if;/*<T9-B*/

    -- -------------------------------------------------------------- payments (the shape only; the amounts are judged at post)
    if p_invoice ? 'payments' then
      v_pset := true;
      v_pay := p_invoice -> 'payments';
      if jsonb_typeof(v_pay) = 'null' then
        v_pay := '[]'::jsonb;
      end if;
      if jsonb_typeof(v_pay) <> 'array' or jsonb_array_length(v_pay) > 10 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid');
      else
        for v_p in select e from jsonb_array_elements(v_pay) e loop
          v_pi := v_pi + 1;
          v_n0 := jsonb_array_length(v_errors);
          if jsonb_typeof(v_p) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
            continue;
          end if;
          for v_k in select k from jsonb_object_keys(v_p) k loop
            if v_k not in ('method', 'amount', 'currency', 'cash_account_id', 'reference', 'attachment_path') then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'unknown');
            end if;
          end loop;
          if jsonb_typeof(v_p -> 'method') is distinct from 'string' or (v_p ->> 'method') not in ('cash', 'bank', 'credit', 'cash_usd') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_invalid');
          end if;
          v_txt := case when jsonb_typeof(v_p -> 'amount') in ('number', 'string') then v_p ->> 'amount' end;
          if v_txt is null or v_txt !~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' or v_txt::numeric <= 0 then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'amount_invalid');
          end if;
          if jsonb_typeof(v_p -> 'currency') is distinct from 'string' or (v_p ->> 'currency') not in ('SDG', 'USD') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_invalid');
          end if;
          if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
            if jsonb_typeof(v_p -> 'cash_account_id') <> 'string' or (v_p ->> 'cash_account_id') !~* c_uuid then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_invalid');
            elsif not exists (select 1 from public.cash_accounts a where a.company_id = p_company_id and a.id = (v_p ->> 'cash_account_id')::uuid) then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
            end if;
          end if;
          if coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null'
             and (jsonb_typeof(v_p -> 'reference') <> 'string' or char_length(v_p ->> 'reference') > 120) then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'reference_invalid');
          end if;
          if coalesce(jsonb_typeof(v_p -> 'attachment_path'), 'null') <> 'null'
             and (jsonb_typeof(v_p -> 'attachment_path') <> 'string' or char_length(v_p ->> 'attachment_path') > 500
                  or (v_p ->> 'attachment_path') not like p_company_id::text || '/%') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'attachment_invalid');
          end if;
          if jsonb_array_length(v_errors) = v_n0 then
            v_pays := v_pays || (jsonb_build_object('method', v_p ->> 'method', 'amount', (v_p ->> 'amount')::numeric, 'currency', v_p ->> 'currency')
              || case when coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then jsonb_build_object('cash_account_id', lower(v_p ->> 'cash_account_id')) else '{}'::jsonb end
              || case when coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' then jsonb_build_object('reference', v_p ->> 'reference') else '{}'::jsonb end
              || case when coalesce(jsonb_typeof(v_p -> 'attachment_path'), 'null') <> 'null' then jsonb_build_object('attachment_path', v_p ->> 'attachment_path') else '{}'::jsonb end);
          end if;
        end loop;
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the document (its row is the first lock)
    if v_id is null then
      insert into public.sales_invoices (company_id, branch_id, warehouse_id, invoice_date, due_date, customer_id, price_list_id, currency, price_rate, invoice_discount,
                                         subtotal, discount_total, tax_total, total, status, draft_payments, notes, client_request_id, request_hash, created_by, updated_by/*T9-C>*/, customer_po_number/*<T9-C*//*T12>*/, delivery_mode/*<T12*/)
      values (p_company_id, v_branch, v_wh.id, v_inv_date, v_due, v_cust.id, v_pl, v_cur, v_prate, v_disc,
              (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
              'draft', case when v_pset then v_pays else '[]'::jsonb end, v_notes, v_req, v_hash, v_uid, v_uid/*T9-C>*/, v_po/*<T9-C*//*T12>*/, v_mode/*<T12*/)
      returning * into v_doc;
    else
      select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = v_id for update;
      if v_doc.status <> 'draft' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_doc.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'sales.invoice.create', v_doc.branch_id);
      end if;
/*rq>*/      perform private.draft_unchanged(v_rqv, v_doc.updated_at, coalesce(v_doc.updated_by, v_doc.created_by));
/*<rq*/
      update public.sales_invoices i
         set branch_id = v_branch, warehouse_id = v_wh.id,/*T12>*/ delivery_mode = v_mode,/*<T12*/ invoice_date = v_inv_date, due_date = v_due, customer_id = v_cust.id, price_list_id = v_pl,
             currency = v_cur, price_rate = v_prate, invoice_discount = v_disc, subtotal = (v_calc ->> 'subtotal')::numeric, discount_total = (v_calc ->> 'discount_total')::numeric,
             tax_total = (v_calc ->> 'tax_total')::numeric, total = (v_calc ->> 'total')::numeric, notes = v_notes,/*T9-C>*/ customer_po_number = case when p_invoice ? 'customer_po_number' then v_po else i.customer_po_number end,/*<T9-C*/
             draft_payments = case when v_pset then v_pays else i.draft_payments end, updated_at = clock_timestamp(), updated_by = v_uid   -- the draft's VERSION (approvals are bound to it): clock, not transaction time
       where i.company_id = p_company_id and i.id = v_id and i.status = 'draft'
       returning * into v_doc;
      delete from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
    end if;
    insert into public.sales_invoice_lines (company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                            tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total, batch_id, weight_from_barcode/*T12>*/, warehouse_id/*<T12*/)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
           (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric, (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric,
           (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
           (x ->> 'line_total')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'weight_from_barcode')::boolean/*T12>*/, coalesce((x ->> 'warehouse_id')::uuid, v_wh.id)/*<T12*/
      from jsonb_array_elements(v_calc -> 'rows') x;
    perform private.audit_event(p_company_id, 'sales_invoice_save_draft', 'sales_invoices', v_doc.id, null,
      jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'lines', jsonb_array_length(v_calc -> 'rows'), 'created', v_id is null)
        -- S7: a take-over names the creator whose draft was replaced
        || case when v_id is not null and v_pre.created_by is distinct from v_uid then jsonb_build_object('taken_over_from', v_pre.created_by) else '{}'::jsonb end);
  end if;

  if v_doc.currency = 'USD' then
    begin
      v_rate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_doc.invoice_date));
    exception when sqlstate 'P0001' then
      v_rate := null;
      v_warn := v_warn || jsonb_build_object('code', 'RATE_MISSING');
    end;
  else
    v_rate := 1;
  end if;
  return jsonb_build_object('id', v_doc.id,/*rq>*/ 'updated_at', v_doc.updated_at,/*<rq*/ 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'warehouse_id', v_doc.warehouse_id,
    'customer_id', v_doc.customer_id, 'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'price_list_id', v_doc.price_list_id,
    'currency', v_doc.currency, 'exchange_rate', v_rate, 'invoice_discount', v_doc.invoice_discount, 'subtotal', v_doc.subtotal,
    'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', case when v_rate is null then null else private.round_money(v_doc.total * v_rate) end, 'notes', v_doc.notes,/*T9-C>*/ 'customer_po_number', v_doc.customer_po_number,/*<T9-C*/
    'created', (v_id is null and not v_replay),/*T12>*/ 'delivery_mode', v_doc.delivery_mode,/*<T12*/
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_unit_id', l.item_unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_price', l.unit_price, 'list_price', l.list_price, 'discount', l.discount, 'header_discount', l.header_discount,
                       'tax_id', l.tax_id, 'tax_rate', l.tax_rate, 'tax_amount', l.tax_amount, 'net', l.net, 'line_total', l.line_total, 'batch_id', l.batch_id/*T12>*/, 'warehouse_id', coalesce(l.warehouse_id, v_doc.warehouse_id)/*<T12*/)
                     order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'payments', coalesce(v_doc.draft_payments, '[]'::jsonb), 'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsi_save$;

-- ================================================================ public.sales_quote_save (latest earlier body: 20270123000020_customer_po_number.sql)
create or replace function public.sales_quote_save(p_company_id uuid, p_quote jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_qsave$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_pre public.sales_quotes%rowtype;
  v_prev public.sales_quotes%rowtype;
  v_doc public.sales_quotes%rowtype;
  v_branch uuid;
  v_cust public.customers%rowtype;
  v_custf boolean := false;
  v_pl uuid;
  v_allowed uuid;
  v_prate numeric;
  v_warn jsonb := '[]'::jsonb;
/*T9-C>*/  v_po text;     -- the customer's purchase order number/*<T9-C*/
/*T9-B>*/  v_min jsonb;   -- the lines under the items' lowest price/*<T9-B*/
  v_plr public.price_lists%rowtype;
  v_qd date;
  v_vu date;
  v_txt text;
  v_disc numeric := 0;
  v_notes text;
  v_status text;
  v_lines jsonb;
  v_calc jsonb;
  v_lr numeric;
  v_hash text;
  v_replay boolean := false;
  v_tz text;
  v_has_lines boolean;
  v_number text;
begin
  perform private.authorize(p_company_id, 'sales.invoice.create');
  if p_quote is null or jsonb_typeof(p_quote) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'quote', 'code', 'invalid')))::text;
  end if;
  v_has_lines := p_quote ? 'lines';
  for v_k in select k from jsonb_object_keys(p_quote) k loop
    if v_k not in ('id', 'request_id', 'branch_id', 'customer_id', 'quote_date', 'valid_until', 'price_list_id', 'currency', 'discount', 'notes',/*T9-C>*/ 'customer_po_number',/*<T9-C*/ 'status', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif not v_has_lines and v_k not in ('id', 'request_id', 'valid_until', 'notes',/*T9-C>*/ 'customer_po_number',/*<T9-C*/ 'status') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'needs_lines');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_quote -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_quote -> 'request_id') = 'string' and (p_quote ->> 'request_id') ~* c_uuid then
      v_req := (p_quote ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_quote -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_quote -> 'id') = 'string' and (p_quote ->> 'id') ~* c_uuid then
      v_id := (p_quote ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  if v_has_lines then
    v_lines := p_quote -> 'lines';
    if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    elsif jsonb_array_length(v_lines) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
    end if;
  elsif v_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_pre from public.sales_quotes q where q.company_id = p_company_id and q.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'sales.invoice.create', v_pre.branch_id);
  end if;
  v_hash := md5((p_quote - 'request_id' - 'id')::text);
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('sales_quote_save:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.sales_quotes q where q.company_id = p_company_id and q.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'sales.invoice.create', v_prev.branch_id);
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
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    -- status
    if coalesce(jsonb_typeof(p_quote -> 'status'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'status') = 'string' and (p_quote ->> 'status') in ('draft', 'sent', 'accepted', 'rejected') and (v_id is not null or (p_quote ->> 'status') in ('draft', 'sent')) then
        v_status := p_quote ->> 'status';
      else
        v_errors := v_errors || jsonb_build_object('field', 'status', 'code', 'invalid');
      end if;
    end if;
    if v_id is not null then
      if v_pre.status = 'converted' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
      end if;
      if v_has_lines and v_pre.status not in ('draft', 'sent') then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
      end if;
    end if;
    -- branch
    if coalesce(jsonb_typeof(p_quote -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'branch_id') <> 'string' or (p_quote ->> 'branch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
      elsif not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = (p_quote ->> 'branch_id')::uuid) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      else
        v_branch := (p_quote ->> 'branch_id')::uuid;
      end if;
    elsif v_id is not null then
      v_branch := v_pre.branch_id;
    elsif v_has_lines then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    end if;
    if v_branch is not null then
      perform private.authorize(p_company_id, 'sales.invoice.create', v_branch);
    end if;
    if v_has_lines then
      -- customer, price list, dates, discount
      if coalesce(jsonb_typeof(p_quote -> 'customer_id'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'customer_id') <> 'string' or (p_quote ->> 'customer_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
        else
          select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = (p_quote ->> 'customer_id')::uuid for key share;
          v_custf := found;
          if not v_custf then
            v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
          end if;
        end if;
      elsif v_id is not null and not (p_quote ? 'customer_id') then
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_pre.customer_id for key share;
        v_custf := found;
      else
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.is_cash_customer for key share;
        v_custf := found;
        if not v_custf then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
        end if;
      end if;
      if v_custf then
        if not v_cust.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
        elsif v_branch is not null and not v_cust.all_branches
              and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_branch) then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'currency'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'currency') <> 'string' or (p_quote ->> 'currency') not in ('SDG', 'USD') then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
        elsif v_custf and (p_quote ->> 'currency') <> v_cust.currency then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'price_list_id'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'price_list_id') <> 'string' or (p_quote ->> 'price_list_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
        else
          select * into v_plr from public.price_lists l where l.company_id = p_company_id and l.id = (p_quote ->> 'price_list_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
          elsif not v_plr.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'inactive');
          else
            v_pl := v_plr.id;
          end if;
        end if;
      end if;
      if v_custf then                                                              -- ruling S21, as the invoice
        v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.id = v_cust.price_list_id and l.is_active);
        if v_allowed is null then                                           -- no list, or the customer's list is stopped: the company default list
          v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.is_default);
          if v_cust.price_list_id is not null then
            v_warn := v_warn || jsonb_build_object('code', 'CUSTOMER_LIST_INACTIVE', 'detail', jsonb_build_object('price_list_id', v_cust.price_list_id));
          end if;
        end if;
        if v_pl is null then
          v_pl := v_allowed;
        elsif v_pl is distinct from v_allowed and not private.has_permission(p_company_id, 'pos.price.override') then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_allowed);
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'quote_date'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'quote_date') = 'string' and (p_quote ->> 'quote_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          begin
            v_qd := (p_quote ->> 'quote_date')::date;
          exception when others then
            v_errors := v_errors || jsonb_build_object('field', 'quote_date', 'code', 'invalid');
          end;
        else
          v_errors := v_errors || jsonb_build_object('field', 'quote_date', 'code', 'invalid');
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'discount'), 'null') <> 'null' then
        v_txt := case when jsonb_typeof(p_quote -> 'discount') in ('number', 'string') then p_quote ->> 'discount' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
          v_disc := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid');
        end if;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_quote -> 'valid_until'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'valid_until') = 'string' and (p_quote ->> 'valid_until') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_vu := (p_quote ->> 'valid_until')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_quote -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'notes') = 'string' and char_length(btrim(p_quote ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_quote ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
/*T9-C>*/    -- the customer's own purchase order number: digits as ASCII, trimmed; blank = none; a key that is not sent keeps what is stored
    if coalesce(jsonb_typeof(p_quote -> 'customer_po_number'), 'null') <> 'null' then
      v_po := case when jsonb_typeof(p_quote -> 'customer_po_number') = 'string' then private.trim_ws(private.customer_number_text(p_quote ->> 'customer_po_number')) end;
      if v_po is null or char_length(v_po) > 60 or v_po ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
        v_errors := v_errors || jsonb_build_object('field', 'customer_po_number', 'code', 'invalid', 'max', 60);
      end if;
      v_po := nullif(v_po, '');
    end if;/*<T9-C*/
    if v_has_lines then
      begin
        v_lr := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_qd));
      exception when sqlstate 'P0001' then
        v_lr := null;
      end;
      v_calc := private.sales_doc_lines(p_company_id, v_lines, v_disc, false, v_branch, v_pl, v_cust.currency, v_lr, private.has_permission(p_company_id, 'pos.price.override'));
      v_errors := v_errors || (v_calc -> 'errors');
      v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;
/*T9-B>*/      -- an item that is not for sale is refused (transfers, counts and returns take it; what is already posted stands)
      v_errors := v_errors || (select coalesce(jsonb_agg(jsonb_build_object('line', e.n, 'field', 'item_id', 'code', 'not_sellable') order by e.n), '[]'::jsonb)
                                 from jsonb_array_elements(v_lines) with ordinality e(l, n)
                                 join public.items i on i.company_id = p_company_id
                                      and i.id = case when jsonb_typeof(e.l) = 'object' and (e.l ->> 'item_id') ~* c_uuid then (e.l ->> 'item_id')::uuid end
                                where not i.is_sellable);
      if jsonb_array_length(v_errors) = 0 then
        v_min := private.min_price_lines(p_company_id, v_cust.currency, v_lr, v_calc -> 'rows');
        if v_min <> '[]'::jsonb then
          v_warn := v_warn || jsonb_build_object('code', 'BELOW_MIN_PRICE', 'detail', jsonb_build_object('lines', v_min));
        end if;
      end if;/*<T9-B*/
    end if;
    if jsonb_array_length(v_errors) = 0 and v_has_lines then
      if coalesce(v_qd, case when v_id is not null then v_pre.quote_date end, (now() at time zone v_tz)::date) > coalesce(v_vu, case when p_quote ? 'valid_until' then null else v_pre.valid_until end, '9999-12-31'::date) then
        v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'before_quote_date');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    if v_id is null then
      v_number := private.next_number(p_company_id, v_branch, 'quote');
      insert into public.sales_quotes (company_id, branch_id, number, customer_id, quote_date, valid_until, currency, price_list_id, price_rate, status, invoice_discount,
                                       subtotal, discount_total, tax_total, total, notes, client_request_id, request_hash, created_by, updated_by/*T9-C>*/, customer_po_number/*<T9-C*/)
      values (p_company_id, v_branch, v_number, v_cust.id, coalesce(v_qd, (now() at time zone v_tz)::date), v_vu, v_cust.currency, v_pl, v_prate, coalesce(v_status, 'draft'), v_disc,
              (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
              v_notes, v_req, v_hash, v_uid, v_uid/*T9-C>*/, v_po/*<T9-C*/)
      returning * into v_doc;
    else
      select * into v_doc from public.sales_quotes q where q.company_id = p_company_id and q.id = v_id for update;
      if v_doc.status = 'converted' or (v_has_lines and v_doc.status not in ('draft', 'sent')) then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_has_lines then
        update public.sales_quotes q
           set branch_id = v_branch, customer_id = v_cust.id, quote_date = coalesce(v_qd, q.quote_date),
               valid_until = case when p_quote ? 'valid_until' then v_vu else q.valid_until end, currency = v_cust.currency, price_list_id = v_pl, price_rate = v_prate,
               status = coalesce(v_status, q.status), invoice_discount = v_disc, subtotal = (v_calc ->> 'subtotal')::numeric,
               discount_total = (v_calc ->> 'discount_total')::numeric, tax_total = (v_calc ->> 'tax_total')::numeric, total = (v_calc ->> 'total')::numeric,
               notes = case when p_quote ? 'notes' then v_notes else q.notes end,/*T9-C>*/ customer_po_number = case when p_quote ? 'customer_po_number' then v_po else q.customer_po_number end,/*<T9-C*/ updated_at = now(), updated_by = v_uid
         where q.company_id = p_company_id and q.id = v_id
         returning * into v_doc;
        delete from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_doc.id;
      else
        update public.sales_quotes q
           set valid_until = case when p_quote ? 'valid_until' then v_vu else q.valid_until end, status = coalesce(v_status, q.status),
               notes = case when p_quote ? 'notes' then v_notes else q.notes end,/*T9-C>*/ customer_po_number = case when p_quote ? 'customer_po_number' then v_po else q.customer_po_number end,/*<T9-C*/ updated_at = now(), updated_by = v_uid
         where q.company_id = p_company_id and q.id = v_id
         returning * into v_doc;
        if v_doc.valid_until is not null and v_doc.valid_until < v_doc.quote_date then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'valid_until', 'code', 'before_quote_date')))::text;
        end if;
      end if;
    end if;
    if v_has_lines then
      insert into public.sales_quote_lines (company_id, quote_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                            tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total/*T12>*/, warehouse_id/*<T12*/)
      select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
             (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric, (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric,
             (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
             (x ->> 'line_total')::numeric/*T12>*/, (x ->> 'warehouse_id')::uuid/*<T12*/
        from jsonb_array_elements(v_calc -> 'rows') x;
    end if;
    perform private.audit_event(p_company_id, 'sales_quote_save', 'sales_quotes', v_doc.id, v_doc.number,
      jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'status', v_doc.status, 'created', v_id is null));
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'customer_id', v_doc.customer_id,
    'quote_date', v_doc.quote_date, 'valid_until', v_doc.valid_until, 'price_list_id', v_doc.price_list_id, 'currency', v_doc.currency,
    'invoice_discount', v_doc.invoice_discount, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total,
    'total', v_doc.total, 'notes', v_doc.notes,/*T9-C>*/ 'customer_po_number', v_doc.customer_po_number,/*<T9-C*/ 'created', (v_id is null and not v_replay), 'warnings', v_warn,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_unit_id', l.item_unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_price', l.unit_price, 'list_price', l.list_price, 'discount', l.discount, 'header_discount', l.header_discount,
                       'tax_id', l.tax_id, 'tax_rate', l.tax_rate, 'tax_amount', l.tax_amount, 'net', l.net, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_doc.id))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsi_qsave$;

-- ================================================================ public.sales_quote_to_invoice (latest earlier body: 20270123000020_customer_po_number.sql)
create or replace function public.sales_quote_to_invoice(p_company_id uuid, p_quote_id uuid)
returns uuid
language plpgsql security definer set search_path = ''
as $mzsi_q2i$
declare
  v_uid uuid := auth.uid();
  v_pre public.sales_quotes%rowtype;
  v_q public.sales_quotes%rowtype;
  v_wh public.warehouses%rowtype;
  v_cust public.customers%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_inv uuid;
  v_today date;
  r record;
begin
  perform private.authorize(p_company_id, 'sales.invoice.create');
  select * into v_pre from public.sales_quotes q where q.company_id = p_company_id and q.id = p_quote_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'sales.invoice.create', v_pre.branch_id);
  select * into v_q from public.sales_quotes q where q.company_id = p_company_id and q.id = p_quote_id for update;
  if v_q.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.create', v_q.branch_id);
  end if;
  if v_q.status not in ('draft', 'sent', 'accepted') then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_q.status)::text;
  end if;
  -- an expired quote does not convert: its prices were valid until valid_until (the quote is not changed; extend valid_until first)
  select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
  if v_q.valid_until is not null and v_q.valid_until < v_today then
    v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'expired');
  end if;
  select * into v_wh from public.warehouses w
   where w.company_id = p_company_id and w.branch_id = v_q.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active for key share;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
  end if;
  select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_q.customer_id for key share;
  if not v_cust.is_active then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
  elsif not v_cust.all_branches
        and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_q.branch_id) then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
  end if;
  if v_cust.currency <> v_q.currency then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
  end if;
  for r in select l.line_no, i.is_active/*T9-B>*/, i.is_sellable/*<T9-B*/ from public.sales_quote_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
            where l.company_id = p_company_id and l.quote_id = v_q.id order by l.item_id for key share of i loop
/*T9-B>*/    if not r.is_sellable then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'not_sellable');
    end if;/*<T9-B*/
    if not r.is_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
    end if;
  end loop;
/*T12>*/  v_errors := v_errors || private.line_warehouse_errors(p_company_id, v_q.branch_id, (
    select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'warehouse_id', l.warehouse_id)), '[]'::jsonb) from public.sales_quote_lines l
     where l.company_id = p_company_id and l.quote_id = v_q.id and l.warehouse_id is not null));/*<T12*/
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.sales_invoices (company_id, branch_id, warehouse_id, customer_id, price_list_id, currency, price_rate, invoice_discount, subtotal, discount_total, tax_total,
                                     total, status, quote_id, draft_payments, notes, created_by, updated_by/*T9-C>*/, customer_po_number/*<T9-C*/)
  values (p_company_id, v_q.branch_id, v_wh.id, v_q.customer_id, v_q.price_list_id, v_q.currency, v_q.price_rate, v_q.invoice_discount, v_q.subtotal, v_q.discount_total, v_q.tax_total,
          v_q.total, 'draft', v_q.id, '[]'::jsonb, v_q.notes, v_uid, v_uid/*T9-C>*/, v_q.customer_po_number/*<T9-C*/)
  returning id into v_inv;
  insert into public.sales_invoice_lines (company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                          tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total/*T12>*/, warehouse_id/*<T12*/)
  select l.company_id, v_inv, l.line_no, l.item_id, l.item_unit_id, l.qty, l.factor, l.base_qty, l.unit_price, l.list_price, l.gross, l.discount, l.header_discount,
         l.tax_id, l.tax_rate, l.tax_inclusive, l.net, l.tax_amount, l.line_total/*T12>*/, coalesce(l.warehouse_id, v_wh.id)/*<T12*/
    from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_q.id;
  update public.sales_quotes q set status = 'converted', updated_at = now(), updated_by = v_uid where q.company_id = p_company_id and q.id = v_q.id;
  perform private.audit_event(p_company_id, 'sales_quote_to_invoice', 'sales_quotes', v_q.id, v_q.number, jsonb_build_object('invoice_id', v_inv));
  return v_inv;
end $mzsi_q2i$;

-- ================================================================ private.sales_invoice_post_core (latest earlier body: 20270123000014_sales_item_rules.sql)
create or replace function private.sales_invoice_post_core(p_company_id uuid, p_invoice_id uuid, p_approval jsonb, p_pos jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_core$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_cost boolean;
  v_pre public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_wh public.warehouses%rowtype;
  v_cust public.customers%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_tz text;
  v_at timestamptz := now();
  v_inst timestamptz := clock_timestamp();
  v_date date;
  v_today date;
  v_mat timestamptz;
  v_derr jsonb;
  v_items uuid[];
  r record;
  a record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_cur text;
  v_rate numeric := 1;
  v_age int;
  v_prn numeric;
  v_max numeric;
  v_eff numeric := 0;
  v_rd text;
  v_rc text;
  v_ver text;
  v_need_d boolean := false;
  v_need_c boolean := false;
/*T9-B>*/  v_need_l boolean := false;     -- a discount over the branch limit (v_need_d: that, or a price under an item's lowest)
  v_need_m boolean := false;
  v_min jsonb := '[]'::jsonb;    -- the lines under the items' lowest price
  v_short numeric := 0;          -- by how much, together
  v_mrate numeric;/*<T9-B*/
  v_own_d boolean;
  v_own_c boolean;
  v_tok_d text;
  v_tok_c text;
  v_appr_d uuid;
  v_appr_c uuid;
  v_dev uuid;
  v_upl uuid;
  v_cg boolean;
  v_via_d text;
  v_via_c text;
  v_ap_d jsonb;
  v_ap_c jsonb;
  v_cc jsonb;
  -- payments
  v_dp jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_m text;
  v_pc text;
  v_amt numeric;
  v_box public.cash_accounts%rowtype;
  v_boxf boolean;
  v_kind text;
  v_prows jsonb := '[]'::jsonb;
  v_others numeric := 0;
  v_credit numeric := 0;
  v_credit_n int := 0;
  v_usd_n int := 0;
  v_usd_amt numeric := 0;
  v_usd_idx int;
  v_t numeric;
  v_rem numeric;
  v_change numeric := 0;
  v_d numeric := 0;
  v_step numeric;
  v_chbox public.cash_accounts%rowtype;
  v_n0 int;
  -- journal
  v_number text;
  v_jl jsonb := '[]'::jsonb;
  v_fx jsonb;
  v_entry uuid;
  v_cogs uuid;
  v_cost_total numeric := 0;
  v_net numeric;
  v_dsc numeric;
  v_desc text;
  v_due date;
/*T12>*/  v_later boolean;           -- the goods leave by delivery notes
  v_rm jsonb;/*<T12*/
begin
  if p_pos is null then
    v_member := private.authorize(p_company_id, 'sales.invoice.post');
    v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  else
    v_member := (p_pos ->> 'member_id')::uuid;                                   -- the cashier of the device invoice (judged by the caller)
    v_cost := false;
  end if;
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if p_pos is null then
    perform private.authorize(p_company_id, 'sales.invoice.post', v_pre.branch_id);
  end if;

  -- ---------------------------------------------------------------- the approval shape
  if p_approval is not null then
    if jsonb_typeof(p_approval) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
    else
      for v_k in select k from jsonb_object_keys(p_approval) k loop
        if v_k not in ('token', 'discount_token', 'credit_token') or jsonb_typeof(p_approval -> v_k) <> 'string' then
          v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
          exit;
        end if;
      end loop;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- the document row lock, then the state (the scope is judged again on the locked row)
  select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if p_pos is null and v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.post', v_doc.branch_id);
  end if;
  if v_doc.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_dp := coalesce(v_doc.draft_payments, '[]'::jsonb);
  select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id for key share;
  if v_wh.kind = 'transit' or not v_wh.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                 'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end, 'warehouse_id', v_wh.id)))::text;
  end if;

/*T12>*/  v_later := v_doc.delivery_mode = 'later' and p_pos is null;
  -- the lines' own warehouses, of this branch still
  v_errors := v_errors || private.line_warehouse_errors(p_company_id, v_doc.branch_id, (
    select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'warehouse_id', l.warehouse_id)), '[]'::jsonb) from public.sales_invoice_lines l
     where l.company_id = p_company_id and l.invoice_id = v_doc.id and l.warehouse_id <> v_doc.warehouse_id));/*<T12*/
  -- ---------------------------------------------------------------- the customer: locked (no key update) when a credit portion exists, before the credit check
  if exists (select 1 from jsonb_array_elements(v_dp) e where e ->> 'method' = 'credit') then
    select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_doc.customer_id for no key update;
  else
    select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_doc.customer_id for key share;
  end if;
  if not v_cust.is_active then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
  elsif not v_cust.all_branches
        and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_doc.branch_id) then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
  end if;
  if v_cust.currency <> v_doc.currency then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
  end if;
  v_cur := v_doc.currency;
  if v_doc.total <= 0 then
    v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
  end if;

  -- ---------------------------------------------------------------- the items ascending, the date, the period
  select array_agg(distinct l.item_id) into v_items from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
  perform private.lock_items(v_items);
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
  v_today := (v_at at time zone v_tz)::date;
  v_date := coalesce(v_doc.invoice_date, v_today);
  if v_date > v_today then
    v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
  else
    select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'invoice_date')), '[]'::jsonb) into v_derr
      from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
             (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
               where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock'/*T12>*/ and coalesce(l.warehouse_id, v_doc.warehouse_id) = v_doc.warehouse_id/*<T12*/))) e;
    v_errors := v_errors || v_derr;
/*T12>*/    -- the lines of the other warehouses, each by the counts and the opening of its own
    select v_errors || coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'invoice_date')), '[]'::jsonb) into v_errors
      from (select l.warehouse_id, jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no) as ls
              from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
             where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock' and l.warehouse_id <> v_doc.warehouse_id group by l.warehouse_id order by l.warehouse_id) w,
           jsonb_array_elements(private.stock_doc_date_errors(p_company_id, w.warehouse_id, v_date, w.ls)) e
     where e ->> 'code' <> 'no_fiscal_period';/*<T12*/
  end if;

  -- ---------------------------------------------------------------- the lines as they are now (active item / tax, R54)
  for r in select l.line_no, l.item_id, l.qty, l.factor, l.tax_id, i.is_active as item_active, iu.unit_id/*T9-B>*/, i.is_sellable/*<T9-B*/, t.is_active as tax_active
             from public.sales_invoice_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
             join public.item_units iu on iu.company_id = l.company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
             left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
    if not r.item_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
    end if;
/*T9-B>*/    if p_pos is null and not r.is_sellable then      -- a device invoice is a sale already made: never refused for this
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'not_sellable');
    end if;/*<T9-B*/
    if r.tax_id is not null and not r.tax_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', r.tax_id);
    end if;
    v_w := private.qty_fraction_check(p_company_id, r.item_id, r.unit_id, r.qty, r.factor);
    if v_w is not null then
      v_errors := v_errors || (jsonb_build_object('line', r.line_no, 'field', 'qty') || v_w);
    end if;
  end loop;

  -- ---------------------------------------------------------------- the rate (a USD invoice, or a dollar payment)
  if v_cur = 'USD' or exists (select 1 from jsonb_array_elements(v_dp) e where e ->> 'method' = 'cash_usd') then
    if p_pos ? 'rate' then
      v_rate := (p_pos ->> 'rate')::numeric;                                     -- a device invoice: the rate the device sold at (judged by the caller, E2-I5)
    else
    v_inst := private.sales_rate_at(p_company_id, v_date);                       -- the rate in force on the invoice date (today's for today)
    v_rate := private.current_rate(p_company_id, 'USD', v_inst);
    v_age := private.rate_age_minutes(p_company_id, 'USD', v_inst);
    if v_age > 1440 then
      v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
    end if;
    end if;
  end if;
  -- the prices of USD-priced items were resolved at save at v_doc.price_rate; when the rate in force for this posting differs, say so (a warning, never a refusal;
  -- the saved prices stand). No cost figure is involved.
  if v_doc.price_rate is not null then
    v_prn := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
    if v_prn is distinct from v_doc.price_rate then
      v_warn := v_warn || jsonb_build_object('code', 'PRICE_RATE_CHANGED', 'detail', jsonb_build_object('saved_rate', v_doc.price_rate, 'current_rate', v_prn));
    end if;
  end if;

  -- ---------------------------------------------------------------- the payments: boxes, methods, the sum
  if jsonb_array_length(v_dp) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'required');
  end if;
  for v_p in select e from jsonb_array_elements(v_dp) e loop
    v_pi := v_pi + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_m := v_p ->> 'method';
    v_pc := v_p ->> 'currency';
    v_amt := (v_p ->> 'amount')::numeric;
    v_box := null; v_boxf := false;
    if v_m = 'credit' then
      if v_cust.is_cash_customer then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'credit_cash_customer');
      end if;
      if v_credit_n > 0 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_credit');
      end if;
      if v_pc <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      end if;
      v_credit_n := v_credit_n + 1;
      v_credit := v_credit + v_amt;
      v_others := v_others + v_amt;
    else
      if v_m = 'cash_usd' then
        if v_cur <> 'SDG' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_not_allowed');
        end if;
        if v_pc <> 'USD' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
        end if;
        if v_usd_n > 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_cash_usd');
        end if;
        v_usd_n := v_usd_n + 1;
        v_usd_amt := v_amt;
        v_usd_idx := v_pi;
      elsif v_pc <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      else
        v_others := v_others + v_amt;
      end if;
      v_kind := case when v_m = 'bank' then 'bank' else 'cash' end;
      if v_p ? 'cash_account_id' then
        select * into v_box from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
        elsif not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_inactive');
        elsif v_box.branch_id <> v_doc.branch_id then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_branch');
        elsif v_box.currency <> v_pc then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_currency');
        elsif v_box.kind <> v_kind then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_kind');
        else
          v_boxf := true;
        end if;
      else
        select x.* into v_box from public.cash_accounts x
         where x.company_id = p_company_id and x.branch_id = v_doc.branch_id and x.kind = v_kind and x.currency = v_pc and x.is_active
         order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                             and mm.key in ('cash', 'bank_default') and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
         limit 1;
        v_boxf := found;
        if not v_boxf then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_required');
        end if;
      end if;
    end if;
    if jsonb_array_length(v_errors) = v_n0 then
      v_prows := v_prows || jsonb_build_object('line_no', v_pi, 'method', v_m, 'cash_account_id', v_box.id, 'account_id', v_box.account_id, 'currency', v_pc,
        'amount', v_amt, 'reference', v_p -> 'reference', 'attachment_path', v_p -> 'attachment_path');
    end if;
  end loop;
  -- the sum: the payments cover the total exactly; a dollar payment covers the rest and the change leaves the SDG box. Change is paid out of CASH tendered only
  -- (I-4): never beside a credit portion (change_with_credit), never as much as the whole dollar tender or when the dollars are not needed (overtender).
  if jsonb_array_length(v_errors) = 0 then
    if v_usd_n = 0 then
      if v_others <> v_doc.total then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others);
      end if;
    else
      v_rem := v_doc.total - v_others;
      v_t := private.round_money(v_usd_amt * v_rate);
      if v_others > v_doc.total then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others);   -- the non-dollar methods alone exceed the total
      elsif v_rem <= 0 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'overtender');                          -- the dollars are not needed
      elsif v_t < v_rem then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others + v_t);
      else
        select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number' then (c.settings ->> 'price_rounding_step')::numeric end
          into v_step from public.companies c where c.id = p_company_id;
        v_change := private.round_to_step(v_t - v_rem, v_step);
        v_d := v_t - v_change - v_rem;
        if v_change >= v_t then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'overtender');
        elsif v_change > 0 and v_credit_n > 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'change_with_credit');
        elsif v_change > 0 then
          select x.* into v_chbox from public.cash_accounts x
           where x.company_id = p_company_id and x.branch_id = v_doc.branch_id and x.kind = 'cash' and x.currency = 'SDG' and x.is_active
           order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                               and mm.key = 'cash' and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
           limit 1;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'change_box_missing');
          end if;
        end if;
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the approvals: a discount above the branch limit, a credit the check refuses
  -- The discount of a line is its EFFECTIVE percentage against the list price frozen at save (ruling S18), measured NET OF TAX on both sides so a tax basis
  -- (inclusive / exclusive) can never hide a reduction: 1 - line net / net of (list_price x qty) (the line net is after the line and invoice discounts); a line with no list price is measured against its own gross; a price above the list is never a discount. The line and the
  -- invoice discount count together (10% + 10% is about 19%). The limit is branches.settings.max_discount_pct; absent, malformed or above 100 = 0, so any
  -- discount needs approval (provisional ruling S19). The amounts are the stored ones: post does not re-resolve the list price.
  select case when (b.settings ->> 'max_discount_pct') ~ '^[0-9]{1,3}(\.[0-9]{1,4})?$' and (b.settings ->> 'max_discount_pct')::numeric <= 100
              then (b.settings ->> 'max_discount_pct')::numeric end into v_max
    from public.branches b where b.company_id = p_company_id and b.id = v_doc.branch_id;
  v_max := coalesce(v_max, 0);
  select coalesce(max(case when x.base > 0 and x.after < x.base then (x.base - x.after) * 100 / x.base else 0 end), 0),
         coalesce(bool_or(x.base > 0 and (x.base - x.after) * 100 > v_max * x.base), false)
    into v_eff, v_need_d
    from (select case when y.tax_rate is null then y.b0 else (select t.net from private.compute_tax(y.b0, y.tax_rate, y.tax_inclusive) t) end as base,
                 y.net as after
            from (select l.net, l.tax_rate, l.tax_inclusive,
                         case when l.list_price is null then l.gross else private.round_money(l.list_price * l.qty) end as b0
                    from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id) y) x;
/*T9-B>*/  -- a price under the item's lowest one (items.min_sale_price) asks for the same approval as the discount: one permission, one token, whose context
  -- names both. The prices were made at v_doc.price_rate (a device's: its own rate); with neither, the rate in force.
  if exists (select 1 from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.min_sale_price is not null) then
    v_mrate := coalesce((p_pos ->> 'rate')::numeric, v_doc.price_rate);
    if v_mrate is null then
      begin
        v_mrate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
      exception when sqlstate 'P0001' then
        v_mrate := null;
      end;
    end if;
    v_min := private.min_price_lines(p_company_id, v_cur, v_mrate,
               (select jsonb_agg(to_jsonb(l) order by l.line_no) from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id));
    v_need_m := v_min <> '[]'::jsonb;
    v_short := coalesce((select sum((e ->> 'short')::numeric) from jsonb_array_elements(v_min) e), 0);
  end if;
  v_need_l := v_need_d;
  v_need_d := v_need_d or v_need_m;/*<T9-B*/
  if v_credit > 0 then
    v_cc := private.check_credit(p_company_id, v_cust.id, v_credit);
    v_need_c := not (v_cc ->> 'ok')::boolean;
  end if;
  if p_pos is null then
    v_own_d := v_need_d and private.has_permission(p_company_id, 'sales.discount.approve');
    v_own_c := v_need_c and private.has_permission(p_company_id, 'sales.credit.override');
    -- a token is bound to the FIGURES it approved and to the draft's version (I-2): the context's reason carries the maximum effective percentage (discount) or
    -- the credit amount, the invoice total and the draft's updated_at (microseconds); any save after the request changes it, so the token no longer matches.
    -- The context the app must request the token with is returned in the refusal (detail.context).
    v_ver := (extract(epoch from v_doc.updated_at) * 1000000)::bigint::text;
    v_rd := 'discount:' || round(v_eff, 4)::text || ':' || v_doc.total::text || ':' || v_ver;
/*T9-B>*/    if v_need_m then
      v_rd := case when v_need_l then v_rd || ':min_price:' || v_short::text else 'min_price:' || v_short::text || ':' || v_doc.total::text || ':' || v_ver end;
    end if;/*<T9-B*/
    v_rc := 'credit:' || v_credit::text || ':' || v_doc.total::text || ':' || v_ver;
    if v_need_d then
      if v_own_d then
        v_appr_d := v_member;
      else
        v_tok_d := coalesce(p_approval ->> 'discount_token', case when not (v_need_c and not v_own_c) then p_approval ->> 'token' end);
        if v_tok_d is null then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED',
            /*T9-B was "detail = jsonb_build_object('reason', 'discount', "*/detail = (case when v_need_m then jsonb_build_object('min_price_lines', v_min) else '{}'::jsonb end
                      || jsonb_build_object('reason', case when v_need_l then 'discount' else 'min_price' end, /*<T9-B*/'max_discount_pct', v_max, 'effective_pct', round(v_eff, 4),
                                        'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, /*T9-B was "'reason', v_rd))::text;"*/'reason', v_rd)))::text;/*<T9-B*/
        end if;
        v_ap_d := jsonb_build_object('token', v_tok_d);
        v_appr_d := private.verify_approval(p_company_id, v_ap_d, 'sales.discount.approve', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rd));
      end if;
    end if;
    if v_need_c then
      if v_own_c then
        v_appr_c := v_member;
      else
        v_tok_c := coalesce(p_approval ->> 'credit_token', case when not (v_need_d and not v_own_d) then p_approval ->> 'token' end);
        if v_tok_c is null then
          raise exception using errcode = 'P0001', message = 'CREDIT_LIMIT_EXCEEDED',
            detail = jsonb_build_object('limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit, 'overdue', v_cc -> 'overdue',
                                        'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rc))::text;
        end if;
        v_ap_c := jsonb_build_object('token', v_tok_c);
        v_appr_c := private.verify_approval(p_company_id, v_ap_c, 'sales.credit.override', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rc));
      end if;
    end if;
  else
    -- a device invoice (TRD 04 §4): the sale happened, so a missing approval never refuses it. Fix round 1, ruling A: the privileges of a device document
    -- are the MINIMUM of the named cashier and the uploader (the signed-in member who sent it; on a resolver retry the ORIGINAL uploader, never the resolver).
    --   * both hold the permission at the branch: clean, approved by the cashier (approved_via 'cashier');
    --   * only the named cashier holds it (another member's session uploaded it: the cashier was identified on the device by the POS PIN): approved by the
    --     cashier, approved_via 'device_pin', reviewed DISCOUNT_DEVICE_APPROVED / CREDIT_DEVICE_APPROVED;
    --   * else a member the DEVICE names (approver_member_id) who holds the permission AND pos.use at the branch AND a POS PIN (E2-C2, m2): approved by that
    --     member, approved_via 'device_pin', reviewed the same way;
    --   * else DISCOUNT_UNAPPROVED / CREDIT_UNAPPROVED (reviewed).
    -- pos_sync opens one review sync_issue for any of these.
    v_upl := coalesce(nullif(p_pos ->> 'uploader_member_id', '')::uuid, v_member);
    v_dev := nullif(p_pos ->> 'approver_member_id', '')::uuid;
    if v_dev is not null and (v_dev = v_member
         or not exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_dev and m.pos_pin_hash is not null)
         or not private.pos_member_grants(p_company_id, v_dev, v_doc.branch_id, 'pos.use')) then
      v_dev := null;                                                             -- the cashier named itself, or the named member cannot approve on this device
    end if;
    if v_need_d then
      v_cg := private.pos_member_grants(p_company_id, v_member, v_doc.branch_id, 'sales.discount.approve');
      if v_cg and (v_upl = v_member or private.pos_member_grants(p_company_id, v_upl, v_doc.branch_id, 'sales.discount.approve')) then
        v_appr_d := v_member; v_via_d := 'cashier';
      elsif v_cg or (v_dev is not null and private.pos_member_grants(p_company_id, v_dev, v_doc.branch_id, 'sales.discount.approve')) then
        v_appr_d := case when v_cg then v_member else v_dev end; v_via_d := 'device_pin';
/*T9-B>*/        if v_need_l then/*<T9-B*/
        v_warn := v_warn || jsonb_build_object('code', 'DISCOUNT_DEVICE_APPROVED',
                    'detail', jsonb_build_object('approver_member_id', v_appr_d, 'max_discount_pct', v_max, 'effective_pct', round(v_eff, 4)));
/*T9-B>*/        end if;
        if v_need_m then
          v_warn := v_warn || jsonb_build_object('code', 'MIN_PRICE_DEVICE_APPROVED', 'detail', jsonb_build_object('approver_member_id', v_appr_d, 'lines', v_min));
        end if;/*<T9-B*/
      else
/*T9-B>*/        if v_need_l then/*<T9-B*/
        v_warn := v_warn || jsonb_build_object('code', 'DISCOUNT_UNAPPROVED', 'detail', jsonb_build_object('max_discount_pct', v_max, 'effective_pct', round(v_eff, 4)));
/*T9-B>*/        end if;
        if v_need_m then
          v_warn := v_warn || jsonb_build_object('code', 'MIN_PRICE_UNAPPROVED', 'detail', jsonb_build_object('lines', v_min));
        end if;/*<T9-B*/
      end if;
    end if;
    if v_need_c then
      v_cg := private.pos_member_grants(p_company_id, v_member, v_doc.branch_id, 'sales.credit.override');
      if v_cg and (v_upl = v_member or private.pos_member_grants(p_company_id, v_upl, v_doc.branch_id, 'sales.credit.override')) then
        v_appr_c := v_member; v_via_c := 'cashier';
      elsif v_cg or (v_dev is not null and private.pos_member_grants(p_company_id, v_dev, v_doc.branch_id, 'sales.credit.override')) then
        v_appr_c := case when v_cg then v_member else v_dev end; v_via_c := 'device_pin';
        v_warn := v_warn || jsonb_build_object('code', 'CREDIT_DEVICE_APPROVED',
                    'detail', jsonb_build_object('approver_member_id', v_appr_c, 'limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit,
                                                 'overdue', v_cc -> 'overdue'));
      else
        v_warn := v_warn || jsonb_build_object('code', 'CREDIT_UNAPPROVED',
                    'detail', jsonb_build_object('limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit, 'overdue', v_cc -> 'overdue'));
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- the fiscal period, then the moves (the engine returns the amounts; the entry posts them)
  perform private.assert_period_open(p_company_id, v_date);
  v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
  for r in select l.id, l.line_no, l.item_id, l.base_qty, l.batch_id, i.track_batches/*T12>*/, coalesce(l.warehouse_id, v_doc.warehouse_id) as wh/*<T12*/
             from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock'
            order by l.item_id, l.batch_id nulls first, l.line_no loop
/*T12>*/    if v_later then
      v_rm := private.reservation_move(p_company_id, r.id, 'reserve', r.base_qty, 'sales_invoice', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_rm -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_cost_total := v_cost_total + (v_rm ->> 'cost_amount')::numeric;
      -- the owner, 2026-12: posted and said, not refused. The delivery itself stays refused from an expired batch
      if r.track_batches and exists (select 1 from public.companies c where c.id = p_company_id and c.settings ->> 'expired_batch_policy' = 'block')
         and exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = r.wh and sb.item_id = r.item_id and sb.qty > 0)
         and not exists (select 1 from public.stock_balances sb left join public.batches b on b.company_id = sb.company_id and b.id = sb.batch_id
                          where sb.company_id = p_company_id and sb.warehouse_id = r.wh and sb.item_id = r.item_id and sb.qty > 0 and (b.expiry_date is null or b.expiry_date >= v_today)) then
        v_warn := v_warn || jsonb_build_object('code', 'STOCK_EXPIRED', 'line', r.line_no, 'detail', jsonb_build_object('item_id', r.item_id, 'warehouse_id', r.wh));
      end if;
      continue;
    end if;/*<T12*/
    if r.batch_id is null and r.track_batches then
/*T12 was "      for a in select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, v_doc.warehouse_id, r.item_id, r.base_qty, v_date) f loop"*/      if p_pos is null then perform private.assert_available(p_company_id, r.wh, r.item_id, r.base_qty); end if;
      for a in select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, r.wh, r.item_id, r.base_qty, v_date) f loop/*<T12*/
        v_mv := /*T12 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, a.batch_id,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, r.wh, r.item_id, a.batch_id,/*<T12*/ - a.base_qty, null,
                  'sale', 'sales_invoice', v_doc.id, r.id, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total - (v_mv ->> 'cost_amount')::numeric;
        insert into public.sales_invoice_line_batches (company_id, invoice_id, line_id, item_id, batch_id, base_qty)
        values (p_company_id, v_doc.id, r.id, r.item_id, a.batch_id, a.base_qty)
        on conflict (company_id, line_id, batch_id) do update set base_qty = public.sales_invoice_line_batches.base_qty + excluded.base_qty;
      end loop;
    else
      v_mv := /*T12 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, r.wh, r.item_id, r.batch_id,/*<T12*/ - r.base_qty, null,
                'sale', 'sales_invoice', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_cost_total := v_cost_total - (v_mv ->> 'cost_amount')::numeric;
      if r.batch_id is not null then
        insert into public.sales_invoice_line_batches (company_id, invoice_id, line_id, item_id, batch_id, base_qty)
        values (p_company_id, v_doc.id, r.id, r.item_id, r.batch_id, r.base_qty);
      end if;
    end if;
  end loop;

  -- ---------------------------------------------------------------- the number (late: the sequence row is held to the end), then the entries
  v_number := coalesce(p_pos ->> 'number', private.next_number(p_company_id, v_doc.branch_id, 'sales_invoice'));   -- a device invoice keeps its device number
  v_desc := 'فاتورة مبيعات ' || v_number;
  v_fx := case when v_cur = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
  for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' in ('cash', 'bank') loop
    v_jl := v_jl || (jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'debit', (v_p ->> 'amount')::numeric, 'branch_id', v_doc.branch_id,
                                        'memo', v_desc) || v_fx);
  end loop;
  if v_usd_n > 0 then
    for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' = 'cash_usd' loop
      v_jl := v_jl || jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'debit', v_usd_amt, 'currency', 'USD', 'exchange_rate', v_rate,
                                         'branch_id', v_doc.branch_id, 'memo', v_desc);
    end loop;
    if v_change > 0 then
      v_jl := v_jl || jsonb_build_object('account_id', v_chbox.account_id, 'credit', v_change, 'currency', 'SDG', 'branch_id', v_doc.branch_id,
                                         'memo', v_desc || ' - الباقي');
    end if;
    if v_d > 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', 'credit', v_d, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    elsif v_d < 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', 'debit', - v_d, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    end if;
  end if;
  if v_credit > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'ar', 'debit', v_credit, 'branch_id', v_doc.branch_id, 'party_type', 'customer', 'party_id', v_cust.id,
                                        'memo', v_desc) || v_fx);
  end if;
  -- the revenue legs (decision O34): revenue is credited GROSS of the explicit discounts (net of tax) and the discounts are debited to the Discounts Allowed
  -- account (key 'sales_discount', 4122; unmapped = VALIDATION_FAILED account_mapping/missing from the engine). v_dsc = sum over the lines of
  -- (net of tax of the gross) - (the line's net), i.e. the line discounts and the invoice-discount shares taken out of the tax; so Cr sales = v_net + v_dsc
  -- balances against the Dr leg and every other leg exactly (a rounding remainder stays with the revenue leg). A price lowered by pos.price.override is not a
  -- discount: the line's gross is already the lower price. Zero discount = no discount leg. Cancel reverses the whole entry.
  select coalesce(sum(l.net), 0),
         coalesce(sum(case when l.tax_rate is null then l.gross else (select t.net from private.compute_tax(l.gross, l.tax_rate, l.tax_inclusive) t) end - l.net), 0)
    into v_net, v_dsc
    from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
  if v_net + v_dsc > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'sales', 'credit', v_net + v_dsc, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end if;
  if v_dsc > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'sales_discount', 'debit', v_dsc, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end if;
  for r in select t.account_out as acc, sum(l.tax_amount) as amt
             from public.sales_invoice_lines l left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id and l.tax_amount > 0
            group by t.account_out order by t.account_out nulls last loop
    v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_output') else jsonb_build_object('account_id', r.acc) end
                     || jsonb_build_object('credit', r.amt, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end loop;
  v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'sales_invoice', v_doc.id, v_desc, v_jl);
  if v_cost_total > 0 then
    v_cogs := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'sales_invoice_cogs', v_doc.id, 'تكلفة مبيعات ' || v_number,
      jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'branch_id', v_doc.branch_id, 'debit', v_cost_total, 'memo', v_desc),
                        /*T12 was "jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_cost_total, 'memo', v_desc)"*/jsonb_build_object('account_key', case when v_later then 'inventory_undelivered' else 'inventory' end, 'branch_id', v_doc.branch_id, 'credit', v_cost_total, 'memo', v_desc)/*<T12*/));
  end if;

/*T12>*/  if p_pos is null and not v_later then
    perform private.delivery_note_issue(p_company_id, v_doc.id, v_date);     -- the papers of the goods that just left; dn's sequence row after the journal's (file 6, F)
  end if;/*<T12*/
  -- ---------------------------------------------------------------- the payment rows and the document
  for v_p in select e from jsonb_array_elements(v_prows) e loop
    insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base,
                                          change_amount, reference, attachment_path, created_by)
    values (p_company_id, v_doc.branch_id, 'sales_invoice', v_doc.id, (v_p ->> 'line_no')::int, v_p ->> 'method', nullif(v_p ->> 'cash_account_id', '')::uuid,
            v_p ->> 'currency', (v_p ->> 'amount')::numeric,
            case when v_p ->> 'currency' = 'USD' then v_rate else 1 end,
            case when v_p ->> 'method' = 'cash_usd' then v_t else private.round_money((v_p ->> 'amount')::numeric * case when v_p ->> 'currency' = 'USD' then v_rate else 1 end) end,
            case when v_p ->> 'method' = 'cash_usd' then v_change else 0 end, v_p ->> 'reference', v_p ->> 'attachment_path', v_uid);
  end loop;
  v_due := coalesce(v_doc.due_date, case when v_credit > 0 and v_cust.payment_terms_days is not null then v_date + v_cust.payment_terms_days end);
  update public.sales_invoices i
     -- fix round 1 (F): an SDG invoice is at rate 1 and total_base = total, whatever its payments (spec D of 000002); the rate of a dollar payment lives on
     -- its payment row. Only a USD invoice carries the USD rate.
     set status = 'posted', number = v_number, invoice_date = v_date, due_date = v_due, exchange_rate = case when v_cur = 'USD' then v_rate else 1 end,
         total_base = private.round_money(i.total * case when v_cur = 'USD' then v_rate else 1 end), paid_amount = i.total - v_credit, balance_due = v_credit, change_amount = v_change,
         approved_by = coalesce(v_appr_c, v_appr_d), journal_entry_id = v_entry, cogs_entry_id = v_cogs, draft_payments = null,
         posted_at = v_at, posted_by = v_uid, updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = 'draft'
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
  end if;
/*T12>*/  if v_later then
    perform private.delivery_state_refresh(p_company_id, v_doc.id);
  end if;/*<T12*/
  perform private.audit_event(p_company_id, 'sales_invoice_post', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'currency', v_doc.currency, 'balance_due', v_doc.balance_due,
                       'entry_id', v_entry, 'approved_by', v_doc.approved_by, 'self_approved_discount', coalesce(v_need_d/*T9-B>*/ and v_need_l/*<T9-B*/ and v_appr_d = v_member, false),
                       'self_approved_credit', coalesce(v_need_c and v_appr_c = v_member, false))/*T9-B>*/
    || case when v_need_m then jsonb_build_object('min_price_lines', v_min, 'min_price_approved_by', v_appr_d,
                                                  'self_approved_min_price', coalesce(v_appr_d = v_member, false)) else '{}'::jsonb end/*<T9-B*/
/*T12>*/    || case when v_later then jsonb_build_object('delivery_mode', 'later') else '{}'::jsonb end/*<T12*/
    || case when p_pos is null then '{}'::jsonb
            else jsonb_build_object('origin', 'pos', 'uploader_member_id', p_pos -> 'uploader_member_id', 'cashier_member_id', v_member,
                                    'resolver_member_id', p_pos -> 'resolver_member_id',
                                    'approved_via', case when 'device_pin' in (v_via_d, v_via_c) then 'device_pin' else coalesce(v_via_d, v_via_c) end,
                                    'discount_approved_by', v_appr_d, 'approved_via_discount', v_via_d,
                                    'credit_approved_by', v_appr_c, 'approved_via_credit', v_via_c) end);

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'warehouse_id', v_doc.warehouse_id,
    'customer_id', v_doc.customer_id, 'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'currency', v_doc.currency,
    'exchange_rate', v_doc.exchange_rate, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', v_doc.total_base, 'paid_amount', v_doc.paid_amount, 'balance_due', v_doc.balance_due, 'change_amount', v_doc.change_amount,
    'journal_entry_id', v_doc.journal_entry_id, 'approved_by', v_doc.approved_by,/*T12>*/
    'delivery_mode', v_doc.delivery_mode, 'delivery_status', (select x.status from public.sales_invoice_deliveries x where x.company_id = p_company_id and x.invoice_id = v_doc.id),
    'delivery_notes', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'number', n.number, 'warehouse_id', n.warehouse_id) order by n.number), '[]'::jsonb)
                         from public.delivery_notes n where n.company_id = p_company_id and n.invoice_id = v_doc.id),/*<T12*/
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'qty', l.qty, 'base_qty', l.base_qty,
                       'unit_price', l.unit_price, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'batch_id', b.batch_id, 'base_qty', b.base_qty)
                                         order by l.line_no, bt.expiry_date nulls last, bt.batch_no), '[]'::jsonb)
                  from public.sales_invoice_line_batches b join public.sales_invoice_lines l on l.company_id = b.company_id and l.id = b.line_id
                  join public.batches bt on bt.company_id = b.company_id and bt.id = b.batch_id
                 where b.company_id = p_company_id and b.invoice_id = v_doc.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'cash_account_id', x.cash_account_id, 'currency', x.currency,
                       'amount', x.amount, 'rate', x.rate, 'amount_base', x.amount_base, 'change_amount', x.change_amount) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'sales_invoice' and x.document_id = v_doc.id),
    'warnings', v_warn)
    || case when v_cost then jsonb_build_object('cogs_entry_id', v_doc.cogs_entry_id) else '{}'::jsonb end;
end $mzsi_core$;

-- ================================================================ public.sales_invoice_cancel (latest earlier body: 20270112000003_sales_returns.sql)
create or replace function public.sales_invoice_cancel(p_company_id uuid, p_invoice_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_cancel$
declare
  v_uid uuid := auth.uid();
  v_pre public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_tz text;
  v_today date;
  v_at timestamptz := now();
  v_items uuid[];
  r record;
  v_rev uuid;
  v_crev uuid;
begin
  perform private.authorize(p_company_id, 'sales.invoice.cancel');
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'sales.invoice.cancel', v_pre.branch_id);
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.cancel', v_doc.branch_id);
  end if;
  if v_doc.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;

  if v_doc.status = 'posted' then
    if v_reason is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
    end if;
    if exists (select 1 from public.sales_returns x where x.company_id = p_company_id and x.original_invoice_id = v_doc.id) then   -- T004 Task 3
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
    end if;
    if exists (select 1 from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
                where va.company_id = p_company_id and va.document_type = 'sales_invoice' and va.document_id = v_doc.id and v.status = 'posted') then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements')::text;
    end if;
/*T12>*/    if exists (select 1 from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_doc.id and s.delivered_qty > 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_deliveries')::text;
    end if;/*<T12*/
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    select array_agg(distinct m.item_id) into v_items from public.stock_moves m
/*T12 was "     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id;"*/     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id;
    v_items := v_items || array(select s.item_id from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_doc.id);/*<T12*/
    perform private.lock_items(v_items);
    perform private.assert_period_open(p_company_id, v_today);
    -- the stock back, move for move, at exactly the cost that left (the engine returns the batches of the sale)
    for r in select m.item_id, m.batch_id, m.source_line_id, - m.qty as qty, - k.cost_amount as amt/*T12>*/, m.warehouse_id/*<T12*/
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id and m.move_type = 'sale'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      perform /*T12 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, r.qty, null,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, r.warehouse_id, r.item_id, r.batch_id, r.qty, null,/*<T12*/
                'sale_return', 'sales_invoice', v_doc.id, r.source_line_id, v_at, r.amt);
    end loop;
/*T12>*/    -- a later delivery: nothing left, so everything is released, at exactly what it was booked at
    for r in select s.line_id, s.reserved_qty from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_doc.id and s.reserved_qty > 0 order by s.item_id, s.line_id loop
      perform private.reservation_move(p_company_id, r.line_id, 'release', r.reserved_qty, 'sales_invoice', v_doc.id, r.line_id, v_at);
    end loop;
    perform private.delivery_state_refresh(p_company_id, v_doc.id);
    update public.delivery_notes n set status = 'reversed', reversed_at = v_at, reversed_by = v_uid, reverse_date = v_today, reverse_reason = v_reason
     where n.company_id = p_company_id and n.invoice_id = v_doc.id and n.kind = 'immediate' and n.status = 'posted';/*<T12*/
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);
    if v_doc.cogs_entry_id is not null then
      v_crev := private.reverse_journal(p_company_id, v_doc.cogs_entry_id, v_today, v_reason);
    end if;
  end if;

  update public.sales_invoices i
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = v_at, cancelled_by = v_uid, reversal_entry_id = v_rev, cogs_reversal_entry_id = v_crev, draft_payments = null,
         updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = v_doc.status
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'cancelled')::text;
  end if;
  perform private.audit_event(p_company_id, 'sales_invoice_cancel', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was_posted', v_rev is not null, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzsi_cancel$;

-- ================================================================ public.sales_return_post (latest earlier body: 20270113000023_sales_return_exact_cover.sql)
create or replace function public.sales_return_post(p_company_id uuid, p_return jsonb, p_approval jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsr_post$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_member uuid;
  v_cost boolean;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_n0 int;
  v_req uuid;
  v_hash text;
  v_replay boolean := false;
  v_has_inv boolean;
  v_inv_id uuid;
  v_pre public.sales_invoices%rowtype;
  v_inv public.sales_invoices%rowtype;
  v_ret public.sales_returns%rowtype;
  v_prev public.sales_returns%rowtype;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_bid uuid;
  v_branch uuid;
  v_cust public.customers%rowtype;
  v_custf boolean := false;
  v_cur text;
  v_pl uuid;
  v_allowed uuid;
  v_plr public.price_lists%rowtype;
  v_pr numeric;
  v_disc numeric := 0;
  v_notes text;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_mat timestamptz;
  v_derr jsonb;
  v_lines jsonb;
  v_calc jsonb;
  v_rows jsonb := '[]'::jsonb;
  v_row jsonb;
  v_line jsonb;
  v_i int := 0;
  v_ol public.sales_invoice_lines%rowtype;
  v_item public.items%rowtype;
  v_seen uuid[] := '{}';
  v_olid uuid;
  v_qty numeric;
  v_base numeric;
  v_nb uuid;
  v_nbf boolean;
  v_prev_q numeric;
  v_prev_gross numeric;
  v_prev_disc numeric;
  v_prev_hdr numeric;
  v_prev_net numeric;
  v_prev_tax numeric;
  v_prev_dn numeric;
  v_cq numeric;
  v_gn numeric;
  v_gross numeric;
  v_dsc numeric;
  v_hdr numeric;
  v_net numeric;
  v_tax numeric;
  v_dn numeric;
  v_taxacc uuid;
  v_alloc jsonb;
  v_left numeric;
  v_take numeric;
  v_acost numeric;
  v_bq jsonb;
  v_x jsonb;
  v_cov jsonb;
  v_fc timestamptz;
  v_fid uuid;
  v_q0 numeric;
  v_rq numeric;
  v_rn numeric;
  v_rc numeric;
  v_rhi numeric;
  v_ns int;
  v_nseen int;
  v_kx int;
  v_ov numeric;
  v_su numeric;
  v_seg numeric;
  v_ucost numeric;
  v_ids uuid[];
  v_los numeric[];
  v_his numeric[];
  v_cqs numeric[];
  v_ccs numeric[];
  v_bts uuid[];
  v_owns boolean[];   -- N-4: the tracked range is the line's own sale move (true) or a reversed outbound move of another source (false)
  v_kr int;            -- N-4: the tracked range of the outbound move an inbound move reverses
  v_rem numeric;
  v_jx int;
  mv record;
  v_bad boolean;
  a record;
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_items uuid[];
  v_rate numeric := 1;
  v_lr numeric;
  v_prate numeric;
  v_age int;
  v_inst timestamptz;
  v_has_stock boolean := false;
  v_sub numeric := 0;
  v_dt numeric := 0;
  v_tt numeric := 0;
  v_tot numeric := 0;
  v_sdn numeric := 0;
  v_cost_total numeric := 0;
  v_fraction jsonb;
  -- payments
  v_pay jsonb;
  v_pays jsonb := '[]'::jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_m text;
  v_pc text;
  v_amt numeric;
  v_box public.cash_accounts%rowtype;
  v_boxf boolean;
  v_kind text;
  v_prows jsonb := '[]'::jsonb;
  v_sum numeric := 0;
  v_cash numeric := 0;
  v_credit numeric := 0;
  v_credit_n int := 0;
  v_paid numeric;
  v_refunded numeric;
  -- approval
  v_ap jsonb;
  v_rr text;
  v_appr uuid;
  v_own boolean;
  -- journal
  v_number text;
  v_desc text;
  v_fx jsonb;
  v_jl jsonb := '[]'::jsonb;
  v_entry uuid;
  v_ret_id uuid := gen_random_uuid();
/*T12>*/  v_und boolean := false;    -- cancels goods never delivered: no stock
  v_expl boolean := false;   -- the caller named the return's warehouse
  v_later boolean := false;  -- the line is of an invoice delivered by notes
  v_rd date;                 -- the last day a note of the cancelled lines was reversed
  v_res public.sales_line_reservations%rowtype;
  v_lwh uuid;
  v_mode text;
  v_la jsonb;
  v_res_total numeric := 0;  -- what 1143 gives up/*<T12*/
begin
  v_member := private.authorize(p_company_id, 'sales.return.post');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');

  -- ---------------------------------------------------------------- shape
  if p_return is null or jsonb_typeof(p_return) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'return', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_return -> 'invoice_id'), 'null') <> 'null' then
    if jsonb_typeof(p_return -> 'invoice_id') = 'string' and (p_return ->> 'invoice_id') ~* c_uuid then
      v_inv_id := (p_return ->> 'invoice_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'invoice_id', 'code', 'invalid');
    end if;
  end if;
  v_has_inv := v_inv_id is not null;
  for v_k in select k from jsonb_object_keys(p_return) k loop
    if v_k not in ('request_id', 'invoice_id', 'branch_id', 'warehouse_id', 'return_date', 'notes', 'lines', 'payments', 'customer_id', 'price_list_id', 'currency', 'discount'/*T12>*/, 'undelivered'/*<T12*/) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif v_has_inv and v_k in ('customer_id', 'price_list_id', 'currency', 'discount') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_allowed');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_return -> 'request_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  elsif jsonb_typeof(p_return -> 'request_id') = 'string' and (p_return ->> 'request_id') ~* c_uuid then
    v_req := (p_return ->> 'request_id')::uuid;
  else
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end if;
/*T12>*/  if coalesce(jsonb_typeof(p_return -> 'undelivered'), 'null') <> 'null' then
    if jsonb_typeof(p_return -> 'undelivered') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'undelivered', 'code', 'invalid');
    else
      v_und := (p_return ->> 'undelivered')::boolean;
      if v_und and not v_has_inv then
        v_errors := v_errors || jsonb_build_object('field', 'invoice_id', 'code', 'required');
      end if;
      if v_und and coalesce(jsonb_typeof(p_return -> 'warehouse_id'), 'null') <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_allowed');
      end if;
    end if;
  end if;/*<T12*/
  v_lines := p_return -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if p_approval is not null then
    if jsonb_typeof(p_approval) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
    else
      for v_k in select k from jsonb_object_keys(p_approval) k loop
        if v_k <> 'token' or jsonb_typeof(p_approval -> v_k) <> 'string' then
          v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
          exit;
        end if;
      end loop;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the invoice's branch (pre-read), then the replay of an earlier call of the same request
  if v_has_inv then
    select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = v_inv_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'sales.return.post', v_pre.branch_id);
  end if;
  v_hash := md5((p_return - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('sales_return_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.sales_returns x where x.company_id = p_company_id and x.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'sales.return.post', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_ret := v_prev;
  end if;

  if not v_replay then
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;

    -- -------------------------------------------------------------- the document row lock first (an invoice), the state, the customer
    if v_has_inv then
      select * into v_inv from public.sales_invoices i where i.company_id = p_company_id and i.id = v_inv_id for update;
      if v_inv.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'sales.return.post', v_inv.branch_id);
      end if;
      if v_inv.status <> 'posted' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)))::text;
      end if;
      v_branch := v_inv.branch_id;
      v_cur := v_inv.currency;
      v_rate := v_inv.exchange_rate;
/*T12>*/      v_mode := v_inv.delivery_mode;
      if v_und and v_mode <> 'later' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'undelivered', 'code', 'not_later')))::text;
      end if;/*<T12*/
      select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_inv.customer_id for key share;
      v_custf := true;
    end if;

    -- -------------------------------------------------------------- the branch and the receiving warehouse
    if coalesce(jsonb_typeof(p_return -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'branch_id') <> 'string' or (p_return ->> 'branch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
      elsif not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = (p_return ->> 'branch_id')::uuid) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      elsif v_has_inv and (p_return ->> 'branch_id')::uuid <> v_branch then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'mismatch');
      else
        v_bid := (p_return ->> 'branch_id')::uuid;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_return -> 'warehouse_id'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'warehouse_id') <> 'string' or (p_return ->> 'warehouse_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
      else
/*T12 was "        select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_return ->> 'warehouse_id')::uuid for key share;"*/        v_expl := true;
        select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_return ->> 'warehouse_id')::uuid for key share;/*<T12*/
        v_whf := found;
        if not v_whf then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
        end if;
      end if;
    elsif v_has_inv then
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_inv.warehouse_id for key share;       -- the sale's own warehouse
      v_whf := found;
    elsif v_bid is not null then
      select * into v_wh from public.warehouses w
       where w.company_id = p_company_id and w.branch_id = v_bid and w.kind = 'normal' and w.is_default_sales and w.is_active for key share;
      v_whf := found;
      if not v_whf then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    end if;
    if v_whf then
      if v_wh.kind = 'transit' or v_wh.branch_id is null then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
        v_whf := false;
      elsif not v_wh.is_active/*T12>*/ and (v_expl or not v_has_inv)/*<T12*/ then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_wh.id);   -- S13: stock never enters a stopped warehouse
      elsif v_has_inv and v_wh.branch_id <> v_branch then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'branch_mismatch');
      elsif v_bid is not null and v_wh.branch_id <> v_bid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'mismatch');
      end if;
    end if;
    if not v_has_inv and v_whf then
      v_branch := v_wh.branch_id;
      perform private.authorize(p_company_id, 'sales.return.post', v_branch);
    end if;

    -- -------------------------------------------------------------- the customer, currency and price list of a return WITHOUT an invoice
    if not v_has_inv then
      if coalesce(jsonb_typeof(p_return -> 'customer_id'), 'null') <> 'null' then
        if jsonb_typeof(p_return -> 'customer_id') <> 'string' or (p_return ->> 'customer_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
        else
          select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = (p_return ->> 'customer_id')::uuid for key share;
          v_custf := found;
          if not v_custf then
            v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
          end if;
        end if;
      else
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.is_cash_customer for key share;
        v_custf := found;
        if not v_custf then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
        end if;
      end if;
      if v_custf then
        if not v_cust.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
        elsif v_branch is not null and not v_cust.all_branches
              and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_branch) then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
        end if;
        v_cur := v_cust.currency;
      end if;
      if coalesce(jsonb_typeof(p_return -> 'currency'), 'null') <> 'null' then
        if jsonb_typeof(p_return -> 'currency') <> 'string' or (p_return ->> 'currency') not in ('SDG', 'USD') then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
        elsif v_cur is not null and (p_return ->> 'currency') <> v_cur then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
        end if;
      end if;
      -- the price list (ruling S21): the customer's default list (the company's when he has none or his is stopped); another list needs pos.price.override
      if coalesce(jsonb_typeof(p_return -> 'price_list_id'), 'null') <> 'null' then
        if jsonb_typeof(p_return -> 'price_list_id') <> 'string' or (p_return ->> 'price_list_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
        else
          select * into v_plr from public.price_lists l where l.company_id = p_company_id and l.id = (p_return ->> 'price_list_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
          elsif not v_plr.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'inactive');
          else
            v_pl := v_plr.id;
          end if;
        end if;
      end if;
      if v_custf then
        v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.id = v_cust.price_list_id and l.is_active);
        if v_allowed is null then
          v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.is_default);
          if v_cust.price_list_id is not null then
            v_warn := v_warn || jsonb_build_object('code', 'CUSTOMER_LIST_INACTIVE', 'detail', jsonb_build_object('price_list_id', v_cust.price_list_id));
          end if;
        end if;
        if v_pl is null then
          v_pl := v_allowed;
        elsif v_pl is distinct from v_allowed and not private.has_permission(p_company_id, 'pos.price.override') then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_allowed);
        end if;
      end if;
      if coalesce(jsonb_typeof(p_return -> 'discount'), 'null') <> 'null' then
        v_txt := case when jsonb_typeof(p_return -> 'discount') in ('number', 'string') then p_return ->> 'discount' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
          v_disc := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid');
        end if;
      end if;
    end if;

    -- -------------------------------------------------------------- the date, the notes
    v_date := v_today;
    if coalesce(jsonb_typeof(p_return -> 'return_date'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'return_date') = 'string' and (p_return ->> 'return_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_date := (p_return ->> 'return_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'invalid');
      end if;
      if v_date > v_today then
        v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'future');
      elsif v_has_inv and v_date < v_inv.invoice_date then
        v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
      end if;
    end if;
    if coalesce(jsonb_typeof(p_return -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'notes') = 'string' and char_length(btrim(p_return ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_return ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    if v_has_inv then
      -- the items of the original lines are locked here (after the invoice, customer and warehouse), so the cost replay below reads them without a concurrent move
      perform private.lock_items((select array_agg(distinct l.item_id order by l.item_id) from public.sales_invoice_lines l
                                   where l.company_id = p_company_id and l.invoice_id = v_inv.id
                                     and l.id in (select (e ->> 'original_line_id')::uuid from jsonb_array_elements(v_lines) e
                                                   where jsonb_typeof(e) = 'object' and (e ->> 'original_line_id') ~* c_uuid)));
      -- WITH an invoice: each line names an original line and a quantity in its unit; the amounts are the proportional, cumulative parts (decision D), the
      -- batches and the cost come from the sale moves of the original line (decision E)
      for v_line in select e from jsonb_array_elements(v_lines) e loop
        v_i := v_i + 1;
        v_n0 := jsonb_array_length(v_errors);
        v_ol := null; v_item := null; v_qty := null; v_base := null; v_nb := null; v_olid := null; v_alloc := '[]'::jsonb; v_bq := null; v_bad := false;
        if jsonb_typeof(v_line) <> 'object' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_line) k loop
          if v_k not in ('original_line_id', 'qty', 'batch_id', 'batches'/*T12>*/, 'warehouse_id'/*<T12*/) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
          end if;
        end loop;
        if coalesce(jsonb_typeof(v_line -> 'original_line_id'), 'null') = 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'required');
        elsif jsonb_typeof(v_line -> 'original_line_id') <> 'string' or (v_line ->> 'original_line_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'invalid');
        else
          v_olid := (v_line ->> 'original_line_id')::uuid;
          select * into v_ol from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_inv.id and l.id = v_olid;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'not_found');
            v_ol := null;
          elsif v_olid = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'duplicate');
            v_ol := null;
          else
            v_seen := v_seen || v_olid;
          end if;
        end if;
        v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
          v_qty := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
        end if;
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
          else
            v_nb := (v_line ->> 'batch_id')::uuid;
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'batches'), 'null') <> 'null' then
          -- batches:[{batch_id, qty}] (qty in the line's unit): the exact split of a line that was sold from several batches (M-2)
          if v_nb is not null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'conflict');
          elsif jsonb_typeof(v_line -> 'batches') <> 'array' or jsonb_array_length(v_line -> 'batches') not between 1 and 50 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
          else
            v_bq := '[]'::jsonb;
            for v_x in select e from jsonb_array_elements(v_line -> 'batches') e loop
              if jsonb_typeof(v_x) <> 'object' then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
                v_bq := null;
                exit;
              end if;
              v_txt := case when jsonb_typeof(v_x -> 'qty') in ('number', 'string') then v_x ->> 'qty' end;
              if exists (select 1 from jsonb_object_keys(v_x) k where k not in ('batch_id', 'qty'))
                 or jsonb_typeof(v_x -> 'batch_id') is distinct from 'string' or (v_x ->> 'batch_id') !~* c_uuid
                 or v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
                v_bq := null;
                exit;
              elsif exists (select 1 from jsonb_array_elements(v_bq) y where (y ->> 'batch_id')::uuid = (v_x ->> 'batch_id')::uuid) then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'duplicate');
                v_bq := null;
                exit;
              end if;
              v_bq := v_bq || jsonb_build_object('batch_id', (v_x ->> 'batch_id')::uuid, 'qty', v_txt::numeric);
            end loop;
          end if;
        end if;
        if v_ol.id is null or v_qty is null or jsonb_array_length(v_errors) > v_n0 then
          continue;
        end if;
/*T12>*/        -- where the goods go: the line's word, else the return's, else where the line was sold from
        v_lwh := coalesce(case when v_expl then v_wh.id end, v_ol.warehouse_id, v_inv.warehouse_id);
        if coalesce(jsonb_typeof(v_line -> 'warehouse_id'), 'null') <> 'null' then
          if v_und then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'warehouse_id', 'code', 'not_allowed');
            continue;
          elsif jsonb_typeof(v_line -> 'warehouse_id') <> 'string' or (v_line ->> 'warehouse_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'warehouse_id', 'code', 'invalid');
            continue;
          end if;
          v_lwh := (v_line ->> 'warehouse_id')::uuid;
        end if;
        if not v_und and (not v_expl or v_lwh <> v_wh.id) then
          v_la := private.line_warehouse_errors(p_company_id, v_branch, jsonb_build_array(jsonb_build_object('line', v_i, 'warehouse_id', v_lwh)));
          if v_la <> '[]'::jsonb then
            -- the sale's own warehouse, not named by anybody: the document's field, as before a line had one
            if v_line ->> 'warehouse_id' is null then
              v_la := jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', v_la #> '{0,code}', 'warehouse_id', v_lwh));
            end if;
            if not v_errors @> v_la then v_errors := v_errors || v_la; end if;
            continue;
          end if;
        end if;/*<T12*/
        select * into v_item from public.items i where i.company_id = p_company_id and i.id = v_ol.item_id;
        v_base := v_qty * v_ol.factor;
        if v_bq is not null then
          select coalesce(jsonb_agg(jsonb_build_object('batch_id', y ->> 'batch_id', 'base_qty', (y ->> 'qty')::numeric * v_ol.factor)), '[]'::jsonb) into v_bq from jsonb_array_elements(v_bq) y;
          if (select coalesce(sum((y ->> 'base_qty')::numeric), 0) from jsonb_array_elements(v_bq) y) <> v_base then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'sum_mismatch', 'qty', trim_scale(v_qty));
            continue;
          end if;
        end if;
        if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
          continue;
        end if;
        -- what earlier returns of this line already took (the invoice row is locked: nobody adds a return meanwhile)
        select coalesce(sum(x.base_qty), 0), coalesce(sum(x.gross), 0), coalesce(sum(x.discount), 0), coalesce(sum(x.header_discount), 0), coalesce(sum(x.net), 0),
               coalesce(sum(x.tax_amount), 0), coalesce(sum(x.discount_net), 0)
          into v_prev_q, v_prev_gross, v_prev_disc, v_prev_hdr, v_prev_net, v_prev_tax, v_prev_dn
          from public.sales_return_lines x where x.company_id = p_company_id and x.original_line_id = v_ol.id;
/*T12>*/        -- an invoice delivered by notes: only what was delivered comes back, only what was not is cancelled
        v_later := v_mode = 'later' and v_item.kind = 'stock';
        if v_und and not v_later then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'not_stock');
          continue;
        end if;
        if v_later then
          select * into v_res from public.sales_line_reservations s where s.company_id = p_company_id and s.line_id = v_ol.id;
          if v_und and v_base > v_res.reserved_qty then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_undelivered', 'sold', v_ol.qty,
              'delivered', trim_scale(v_res.delivered_qty / v_ol.factor), 'remaining', trim_scale(v_res.reserved_qty / v_ol.factor));
            continue;
          elsif not v_und and v_prev_q - v_res.cancelled_qty + v_base > v_res.delivered_qty then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_returnable', 'sold', v_ol.qty, 'delivered', trim_scale(v_res.delivered_qty / v_ol.factor),
              'returned', trim_scale((v_prev_q - v_res.cancelled_qty) / v_ol.factor), 'returnable', trim_scale((v_res.delivered_qty - v_prev_q + v_res.cancelled_qty) / v_ol.factor));
            continue;
          end if;
          if v_und and (v_nb is not null or v_bq is not null) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bq is not null then 'batches' else 'batch_id' end, 'code', 'not_allowed');
            continue;
          end if;
        end if;/*<T12*/
        if v_prev_q + v_base > v_ol.base_qty then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_returnable', 'sold', v_ol.qty,
                                                     'returned', trim_scale(v_prev_q / v_ol.factor), 'returnable', trim_scale((v_ol.base_qty - v_prev_q) / v_ol.factor));
          continue;
        end if;
        v_cq := v_prev_q + v_base;
        -- the parts of the line, cumulative to the cent (decision D)
        v_gn := case when v_ol.tax_rate is null then v_ol.gross else (select t.net from private.compute_tax(v_ol.gross, v_ol.tax_rate, v_ol.tax_inclusive) t) end;
        v_gross := round(v_ol.gross * v_cq / v_ol.base_qty, 2) - v_prev_gross;
        v_dsc := round(v_ol.discount * v_cq / v_ol.base_qty, 2) - v_prev_disc;
        v_hdr := round(v_ol.header_discount * v_cq / v_ol.base_qty, 2) - v_prev_hdr;
        v_net := round(v_ol.net * v_cq / v_ol.base_qty, 2) - v_prev_net;
        v_tax := round(v_ol.tax_amount * v_cq / v_ol.base_qty, 2) - v_prev_tax;
        v_dn := round((v_gn - v_ol.net) * v_cq / v_ol.base_qty, 2) - v_prev_dn;
        v_taxacc := (select t.account_out from public.taxes t where t.company_id = p_company_id and t.id = v_ol.tax_id);
        -- the batches and the original cost (stock items only)
        if v_item.kind <> 'stock' and (v_nb is not null or v_bq is not null) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bq is not null then 'batches' else 'batch_id' end, 'code', 'not_tracked');
          continue;
        end if;
        if v_item.kind = 'stock' then
          if (v_nb is not null or v_bq is not null) and not v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bq is not null then 'batches' else 'batch_id' end, 'code', 'not_tracked');
            continue;
          end if;
/*T12 was "          if v_bq is not null and exists (select 1 from jsonb_array_elements(v_bq) x"*/          if not v_later and v_bq is not null and exists (select 1 from jsonb_array_elements(v_bq) x/*<T12*/
                                           where not exists (select 1 from public.stock_moves m where m.company_id = p_company_id and m.source_type = 'sales_invoice'
                                                                and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale'
                                                                and m.batch_id = (x ->> 'batch_id')::uuid)) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'not_original');
            continue;
          end if;
          -- S25 (units sold below zero): the engine books the real cost of a deficit on the RECEIPT that refills it (cost_diff = deficit covered x (receipt unit
          -- cost - the average before)), so the units that were sold below zero end up costed at the unit cost of the inbound moves that covered them. The item's
          -- non-transit moves are replayed in posting order (created_at, id), the way the engine computes its quantity: the part of a sale move that went below zero
          -- takes the next free positions of the deficit queue, an inbound move into a negative balance refills the oldest open positions first (FIFO), at its
          -- own unit cost (stock_move_costs.unit_cost_base). A refilled unit costs what the covering receipt cost; the part of the sale from positive stock and any
          -- part of the deficit not refilled yet keep the booked cost. The item rows are locked before (see lock_items above the lines), so the replay is not stale.
          --   * Early exit (no replay): the replay can only change a cost when a later move of the item carries a non-zero cost_diff_amount. A cover at v_c = A has
          --     diff 0 and costs exactly the booked cost (A stays fixed while the quantity is <= 0, and a deficit stays open only while it is), so skipping is correct;
          --     a sale that never went below zero has no range and the replay ends at once.
          --   * Bounded window: the replay starts at the line's first sale move (positions are rebased to the open queue at that move: the deficit open before it
          --     comes first) and stops as soon as every deficit range of the line is refilled.
          --   * N-5 / I-2 / I-3: the line's own earlier returns (source_type sales_return, original_line_id = this line) first give back the open positions of the
          --     returned batch (never a cover of those units); only the excess (refilled units) acts as an ordinary inbound at its unit cost (see the loop).
          --   * Return order (h): a return takes the UNREFILLED part of a batch first, at the booked cost of those units, then the refilled part at the receipts' cost, so
          --     two half-returns are the same as one full return, and a return into a partly open deficit leaves no COGS behind. The cost of the first r units of a batch is
          --     f(r) = round(booked cost of the unrefilled part x min(r, U) / U + cost of the refilled part x max(r - U, 0) / refilled, 2), U = sold - refilled; a return takes
          --     f(returned before + this return) - what the earlier returns booked, and a return that crosses U is posted as two moves (unrefilled, then refilled).
          v_cov := '[]'::jsonb;
          v_fid := null;
          select m.created_at, m.id into v_fc, v_fid
            from public.stock_moves m
           where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale'
           order by m.created_at, m.id limit 1;
/*T12 was "          if v_fid is not null and exists (select 1 from public.stock_moves x"*/          if v_later then
            select m.created_at, m.id into v_fc, v_fid from public.stock_reservation_moves m where m.company_id = p_company_id and m.line_id = v_ol.id and m.kind = 'reserve';
          end if;
          if v_fid is not null and (exists (select 1 from public.stock_moves x/*<T12*/
                                             join public.warehouses wh on wh.company_id = x.company_id and wh.id = x.warehouse_id and wh.kind <> 'transit'
                                             join public.stock_move_costs kc on kc.company_id = x.company_id and kc.move_id = x.id
                                            where x.company_id = p_company_id and x.item_id = v_ol.item_id and /*T12 was "(x.created_at, x.id) > (v_fc, v_fid) and kc.cost_diff_amount <> 0) then"*/(x.created_at, x.id) > (v_fc, v_fid) and kc.cost_diff_amount <> 0)
             or exists (select 1 from public.stock_reservation_moves x join public.stock_reservation_move_costs kc on kc.company_id = x.company_id and kc.move_id = x.id
                         where x.company_id = p_company_id and x.item_id = v_ol.item_id and (x.created_at, x.id) > (v_fc, v_fid) and kc.cost_diff_amount <> 0)) then/*<T12*/
            -- the company quantity just before the line's first sale move = today's quantity (stock_balances, written only by the engine together with each move)
            -- minus the moves from that sale move on: a range scan of stock_moves_item_seq_idx bounded by the sale, not the item's whole history
            v_q0 := (select coalesce(sum(sb.qty), 0) from public.stock_balances sb
                       join public.warehouses wh on wh.company_id = sb.company_id and wh.id = sb.warehouse_id and wh.kind <> 'transit'
                      where sb.company_id = p_company_id and sb.item_id = v_ol.item_id)
                  - (select coalesce(sum(x.qty), 0)
                       from public.stock_moves x join public.warehouses wh on wh.company_id = x.company_id and wh.id = x.warehouse_id and wh.kind <> 'transit'
                      where x.company_id = p_company_id and x.item_id = v_ol.item_id and (x.created_at, x.id) >= (v_fc, v_fid));
/*T12>*/            if exists (select 1 from public.stock_reservation_moves x where x.company_id = p_company_id and x.item_id = v_ol.item_id) then
              -- the engine's quantity is the available, and a reservation changes it: both sides are said in it
              v_q0 := (select coalesce(sum(sb.qty), 0) from public.stock_balances sb join public.warehouses wh on wh.company_id = sb.company_id and wh.id = sb.warehouse_id and wh.kind <> 'transit'
                        where sb.company_id = p_company_id and sb.item_id = v_ol.item_id)
                    - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = v_ol.item_id)
                    - (select coalesce(sum(x.qty), 0) from private.item_pool_moves(p_company_id, v_ol.item_id, v_fc, v_fid) x);
            end if;/*<T12*/
            select count(*) into v_ns from public.stock_moves m
             where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale';
/*T12 was "            v_rq := v_q0; v_rn := greatest(- v_q0, 0);"*/            if v_later then v_ns := 1; end if;
            v_rq := v_q0; v_rn := greatest(- v_q0, 0);/*<T12*/ v_rc := 0; v_rhi := 0; v_nseen := 0;
            v_ids := '{}'; v_los := '{}'; v_his := '{}'; v_cqs := '{}'; v_ccs := '{}'; v_bts := '{}'; v_owns := '{}';
            for mv in
/*T12 was "              select x.id, x.qty, x.batch_id, kc.unit_cost_base as uc,
                     kc.reverses_move_id as rv,                                                                   -- N-4
                     (x.qty < 0 and exists (select 1 from public.stock_move_costs z
                                             where z.company_id = x.company_id and z.reverses_move_id = x.id)) as is_rvd,   -- N-4
                     (x.source_type = 'sales_invoice' and x.source_id = v_inv.id and x.source_line_id = v_ol.id and x.move_type = 'sale') as is_sale,
                     (x.source_type = 'sales_return' and x.source_line_id in (select y.id from public.sales_return_lines y
                                                                                where y.company_id = p_company_id and y.original_line_id = v_ol.id)) as is_own
                from public.stock_moves x
                join public.warehouses wh on wh.company_id = x.company_id and wh.id = x.warehouse_id and wh.kind <> 'transit'
                left join public.stock_move_costs kc on kc.company_id = x.company_id and kc.move_id = x.id
               where x.company_id = p_company_id and x.item_id = v_ol.item_id and (x.created_at, x.id) >= (v_fc, v_fid)
"*/              select x.id, x.qty, x.batch_id, x.uc, x.rv, x.is_rvd,
                     (x.source_type = 'sales_invoice' and x.source_id = v_inv.id and x.source_line_id = v_ol.id and x.move_type in ('sale', 'reserve')) as is_sale,
                     (x.source_type = 'sales_return' and x.source_line_id in (select y.id from public.sales_return_lines y
                                                                                where y.company_id = p_company_id and y.original_line_id = v_ol.id)) as is_own
                from private.item_pool_moves(p_company_id, v_ol.item_id, v_fc, v_fid) x
/*<T12*/               order by x.created_at, x.id
            loop
              if mv.qty < 0 then
                v_ov := greatest(- mv.qty - greatest(v_rq, 0), 0);
                if mv.is_sale then
                  v_nseen := v_nseen + 1;
                  if v_ov > 0 then
                    v_ids := array_append(v_ids, mv.id);
                    v_los := array_append(v_los, v_rn);
                    v_his := array_append(v_his, v_rn + v_ov);
                    v_cqs := array_append(v_cqs, 0::numeric);
                    v_ccs := array_append(v_ccs, 0::numeric);
                    v_bts := array_append(v_bts, mv.batch_id);
                    v_owns := array_append(v_owns, true);
                    v_rhi := v_rn + v_ov;
                  end if;
                elsif mv.is_rvd and v_ov > 0 then
                  -- N-4: an outbound move of another source that a later inbound move reverses: its deficit positions are tracked so that its
                  -- reversal can give them back (below)
                  v_ids := array_append(v_ids, mv.id);
                  v_los := array_append(v_los, v_rn);
                  v_his := array_append(v_his, v_rn + v_ov);
                  v_cqs := array_append(v_cqs, 0::numeric);
                  v_ccs := array_append(v_ccs, 0::numeric);
                  v_bts := array_append(v_bts, mv.batch_id);
                  v_owns := array_append(v_owns, false);
                end if;
                v_rn := v_rn + v_ov;
              else
                v_ov := least(mv.qty, greatest(- v_rq, 0));
                if v_ov > 0 and mv.rv is not null then
                  -- N-4 (ruling S27): an inbound move that reverses an outbound move (engine record reverses_move_id: an invoice cancel, an auto-receive
                  -- or transit transfer) first gives back THAT move's own open positions (from the top of its range; every later position moves down),
                  -- like I-2; only the rest of its cover refills the oldest open positions (FIFO). A reversed move that opened no position inside the
                  -- window (it was posted before the line's first sale) is not tracked: its positions lie below the line's, where giving them back and
                  -- filling FIFO have the same effect on the line. A move posted before 20270113000022 has no link and is a FIFO cover, as before.
                  v_kr := array_position(v_ids, mv.rv);
                  if v_kr is not null and not v_owns[v_kr] then
                    v_su := least(v_ov, v_his[v_kr] - greatest(v_los[v_kr], v_rc));
                    if v_su > 0 then
                      v_his[v_kr] := v_his[v_kr] - v_su;
                      for v_jx in v_kr + 1 .. array_length(v_ids, 1) loop
                        v_los[v_jx] := v_los[v_jx] - v_su;
                        v_his[v_jx] := v_his[v_jx] - v_su;
                      end loop;
                      v_rn := v_rn - v_su;
                      v_ov := v_ov - v_su;
                      v_rhi := 0;
                      for v_jx in 1 .. array_length(v_ids, 1) loop
                        if v_owns[v_jx] then v_rhi := v_his[v_jx]; end if;
                      end loop;
                    end if;
                  end if;
                end if;
                if v_ov > 0 and mv.is_own then
                  -- I-2: the line's own earlier return gives back units of the line's OWN open deficit in the SAME batch (the unrefilled part goes first): it
                  -- removes positions from the top of that batch's open ranges and every later position moves down, instead of filling the oldest open positions
                  -- of the queue (which may belong to another document's older deficit). I-3: what exceeds them (refilled units of that batch) is an ordinary
                  -- inbound at its unit cost: it fills the oldest open positions, which may be another batch of the same line (a cover of that batch).
                  v_rem := v_ov;
                  for v_kx in reverse coalesce(array_length(v_ids, 1), 0) .. 1 loop
                    exit when v_rem <= 0;
                    continue when not v_owns[v_kx];                                                                 -- N-4: the line's own ranges only
                    continue when v_bts[v_kx] is distinct from mv.batch_id/*T12>*/ and not v_later/*<T12*/;
                    v_su := least(v_rem, v_his[v_kx] - greatest(v_los[v_kx], v_rc));
                    if v_su > 0 then
                      v_his[v_kx] := v_his[v_kx] - v_su;
                      for v_jx in v_kx + 1 .. array_length(v_ids, 1) loop
                        v_los[v_jx] := v_los[v_jx] - v_su;
                        v_his[v_jx] := v_his[v_jx] - v_su;
                      end loop;
                      v_rn := v_rn - v_su;
                      v_rem := v_rem - v_su;
                    end if;
                  end loop;
                  v_rhi := 0;                                                                                     -- N-4: the top of the line's last own range
                  for v_jx in 1 .. coalesce(array_length(v_ids, 1), 0) loop
                    if v_owns[v_jx] then v_rhi := v_his[v_jx]; end if;
                  end loop;
                  v_ov := v_rem;
                end if;
                if v_ov > 0 then
                  for v_kx in 1 .. coalesce(array_length(v_ids, 1), 0) loop
                    v_su := greatest(0, least(v_his[v_kx], v_rc + v_ov) - greatest(v_los[v_kx], v_rc));
                    v_cqs[v_kx] := v_cqs[v_kx] + v_su;
                    v_ccs[v_kx] := v_ccs[v_kx] + v_su * coalesce(mv.uc, 0);
                  end loop;
                  v_rc := v_rc + v_ov;
                end if;
              end if;
              v_rq := v_rq + mv.qty;
              exit when v_nseen >= v_ns and v_rc >= v_rhi;
            end loop;
            v_cov := coalesce((select jsonb_agg(jsonb_build_object('id', t.i, 'q', t.q, 'c', t.c)) from unnest(v_ids, v_cqs, v_ccs) as t(i, q, c) where t.q > 0), '[]'::jsonb);
          end if;
          v_left := v_base;
          for a in
            select s.batch_id, s.sold_q, s.bk, s.cbk, s.cq, s.cc, coalesce(t.ret_q, 0) as ret_q, coalesce(t.ret_k, 0) as ret_k
              from (select m.batch_id, - sum(m.qty) as sold_q, sum(- k.cost_amount) as bk,
                           sum(coalesce(c.q, 0) * (- k.cost_amount) / (- m.qty)) as cbk, sum(coalesce(c.q, 0)) as cq, sum(coalesce(c.c, 0)) as cc
                      from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
                      left join jsonb_to_recordset(v_cov) as c(id uuid, q numeric, c numeric) on c.id = m.id
                     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale'
                     group by m.batch_id) s
              left join (select m.batch_id, sum(m.qty) as ret_q, sum(k.cost_amount) as ret_k
                           from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
                          where m.company_id = p_company_id and m.source_type = 'sales_return' and m.move_type = 'sale_return'
                            and m.source_id in (select x.id from public.sales_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id)
                            and m.source_line_id in (select y.id from public.sales_return_lines y where y.company_id = p_company_id and y.original_line_id = v_ol.id)
                          group by m.batch_id) t on t.batch_id is not distinct from s.batch_id
              left join public.batches bt on bt.company_id = p_company_id and bt.item_id = v_ol.item_id and bt.id = s.batch_id
             order by bt.expiry_date nulls last, bt.batch_no, s.batch_id
          loop
            if v_bq is not null then
              -- the caller split the line: each named batch is capped at what was sold from it minus what already came back to it
              v_take := coalesce((select sum((x ->> 'base_qty')::numeric) from jsonb_array_elements(v_bq) x where (x ->> 'batch_id')::uuid is not distinct from a.batch_id), 0);
              if v_take > a.sold_q - a.ret_q then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'exceeds_returnable', 'batch_id', a.batch_id,
                              'sold', trim_scale(a.sold_q / v_ol.factor), 'returned', trim_scale(a.ret_q / v_ol.factor), 'returnable', trim_scale((a.sold_q - a.ret_q) / v_ol.factor));
                v_bad := true;
                v_take := 0;
              end if;
            elsif v_nb is not null and a.batch_id is distinct from v_nb then
              continue;
            else
              v_take := least(a.sold_q - a.ret_q, v_left);
            end if;
            if v_take <= 0 then
              continue;
            end if;
            -- the unrefilled part U of the batch goes first, then the refilled part (see the return order above)
            v_su := a.sold_q - a.cq;
            v_seg := least(v_take, greatest(v_su - a.ret_q, 0));
            v_acost := greatest(round(case when v_su > 0 then (a.bk - a.cbk) * least(a.ret_q + v_take, v_su) / v_su else 0 end
                                      + case when a.cq > 0 then a.cc * greatest(a.ret_q + v_take - v_su, 0) / a.cq else 0 end, 2) - a.ret_k, 0);
            v_ucost := case when v_seg > 0 then least(v_acost, greatest(round(case when v_su > 0 then (a.bk - a.cbk) * (a.ret_q + v_seg) / v_su else 0 end, 2) - a.ret_k, 0)) else 0 end;
            if v_seg > 0 then
              v_alloc := v_alloc || jsonb_build_object('batch_id', a.batch_id, 'seg', 1, 'base_qty', v_seg, 'cost', v_ucost);
            end if;
            if v_take - v_seg > 0 then
              v_alloc := v_alloc || jsonb_build_object('batch_id', a.batch_id, 'seg', 2, 'base_qty', v_take - v_seg, 'cost', v_acost - v_ucost);
            end if;
            v_left := v_left - v_take;
          end loop;
/*T12>*/          if v_later then
            v_la := private.later_return_alloc(p_company_id, v_ol.id, v_ol.factor, v_base, v_cov, v_nb, v_bq, v_und);
            if v_la ? 'error' then
              v_errors := v_errors || (jsonb_build_object('line', v_i) || (v_la -> 'error'));
              continue;
            end if;
            v_alloc := v_la -> 'alloc';
            v_left := 0;
          end if;/*<T12*/
          if v_bad then
            continue;
          end if;
          if v_nb is not null and not exists (select 1 from jsonb_array_elements(v_alloc) x where (x ->> 'batch_id')::uuid = v_nb)
             and not exists (select 1 from public.stock_moves m where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id
                                and m.source_line_id = v_ol.id and m.move_type = 'sale' and m.batch_id = v_nb) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_original');
            continue;
          end if;
          if v_left > 0 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_returnable', 'sold', v_ol.qty,
                          'returned', trim_scale(v_prev_q / v_ol.factor), 'returnable', trim_scale((v_base - v_left) / v_ol.factor));
            if v_nb is not null then
              v_errors := jsonb_set(v_errors, array[(jsonb_array_length(v_errors) - 1)::text, 'batch_id'], to_jsonb(v_nb));
            end if;
            continue;
          end if;
          v_has_stock := true;
        end if;
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'id', gen_random_uuid(), 'original_line_id', v_ol.id, 'item_id', v_ol.item_id, 'item_unit_id', v_ol.item_unit_id,
          'unit_id', (select u.unit_id from public.item_units u where u.company_id = p_company_id and u.id = v_ol.item_unit_id),
          'qty', trim_scale(v_qty), 'factor', trim_scale(v_ol.factor), 'base_qty', trim_scale(v_base), 'unit_price', v_ol.unit_price, 'list_price', v_ol.list_price,
          'gross', v_gross, 'discount', v_dsc, 'header_discount', v_hdr, 'tax_id', v_ol.tax_id, 'tax_rate', v_ol.tax_rate, 'tax_inclusive', v_ol.tax_inclusive,
          'tax_account_out', v_taxacc, 'net', v_net, 'tax_amount', v_tax, 'discount_net', v_dn, 'line_total', v_net + v_tax, 'batch_id', v_nb,
          'kind', v_item.kind, 'track_batches', v_item.track_batches, 'alloc', v_alloc/*T12>*/, 'warehouse_id', v_lwh/*<T12*/);
      end loop;
    else
      -- WITHOUT an invoice: priced as an invoice line (S18 / S21 / S22); the cost is the current average
      begin
        v_lr := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
      exception when sqlstate 'P0001' then
        v_lr := null;
      end;
      v_calc := private.sales_doc_lines(p_company_id, v_lines, v_disc, true, v_branch, v_pl, v_cur, v_lr, private.has_permission(p_company_id, 'pos.price.override'));
      v_errors := v_errors || (v_calc -> 'errors');
      v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;
      if jsonb_array_length(v_calc -> 'errors') = 0 then
        for v_row in select e from jsonb_array_elements(v_calc -> 'rows') e loop
          if (v_row ->> 'kind') = 'stock' then
            v_has_stock := true;
            if (v_row ->> 'track_batches')::boolean and (v_row ->> 'batch_id') is null then
              v_errors := v_errors || jsonb_build_object('line', (v_row ->> 'line_no')::int, 'field', 'batch_id', 'code', 'required');
            end if;
          end if;
          v_gn := case when (v_row ->> 'tax_rate') is null then (v_row ->> 'gross')::numeric
                       else (select t.net from private.compute_tax((v_row ->> 'gross')::numeric, (v_row ->> 'tax_rate')::numeric, (v_row ->> 'tax_inclusive')::boolean) t) end;
          v_rows := v_rows || (v_row || jsonb_build_object('id', gen_random_uuid(), 'original_line_id', null, 'discount_net', v_gn - (v_row ->> 'net')::numeric,
                                                            'tax_account_out', v_row -> 'tax_account_out', 'alloc', '[]'::jsonb));
        end loop;
      end if;
    end if;
    if v_has_stock and not v_whf and not exists (select 1 from jsonb_array_elements(v_errors) x where x ->> 'field' in ('warehouse_id', 'branch_id')) then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    end if;

    -- -------------------------------------------------------------- the totals
    select coalesce(sum((x ->> 'gross')::numeric), 0), coalesce(sum((x ->> 'discount')::numeric + (x ->> 'header_discount')::numeric), 0),
           coalesce(sum((x ->> 'tax_amount')::numeric), 0), coalesce(sum((x ->> 'line_total')::numeric), 0), coalesce(sum((x ->> 'discount_net')::numeric), 0)
      into v_sub, v_dt, v_tt, v_tot, v_sdn from jsonb_array_elements(v_rows) x;
    if jsonb_array_length(v_errors) = 0 and v_tot <= 0 then
      v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
    end if;

    -- -------------------------------------------------------------- the refund rows (the shape, the boxes, the sum, the cap)
    v_pay := p_return -> 'payments';
    if coalesce(jsonb_typeof(v_pay), 'null') = 'null' or (jsonb_typeof(v_pay) = 'array' and jsonb_array_length(v_pay) = 0) then
      v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'required');
    elsif jsonb_typeof(v_pay) <> 'array' or jsonb_array_length(v_pay) > 10 then
      v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid');
    else
      for v_p in select e from jsonb_array_elements(v_pay) e loop
        v_pi := v_pi + 1;
        v_n0 := jsonb_array_length(v_errors);
        v_box := null; v_boxf := false;
        if jsonb_typeof(v_p) <> 'object' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_p) k loop
          if v_k not in ('method', 'amount', 'currency', 'cash_account_id', 'reference', 'attachment_path') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'unknown');
          end if;
        end loop;
        v_m := case when jsonb_typeof(v_p -> 'method') = 'string' then v_p ->> 'method' end;
        if v_m = 'cash_usd' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_not_allowed');
        elsif v_m is null or v_m not in ('cash', 'bank', 'credit') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_invalid');
        end if;
        v_txt := case when jsonb_typeof(v_p -> 'amount') in ('number', 'string') then v_p ->> 'amount' end;
        v_amt := null;
        if v_txt is null or v_txt !~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' or v_txt::numeric <= 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'amount_invalid');
        else
          v_amt := v_txt::numeric;
        end if;
        v_pc := case when jsonb_typeof(v_p -> 'currency') = 'string' then v_p ->> 'currency' end;
        if v_pc is null or v_pc not in ('SDG', 'USD') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_invalid');
        elsif v_cur is not null and v_pc <> v_cur then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
        end if;
        if coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' and (jsonb_typeof(v_p -> 'reference') <> 'string' or char_length(v_p ->> 'reference') > 120) then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'reference_invalid');
        end if;
        if coalesce(jsonb_typeof(v_p -> 'attachment_path'), 'null') <> 'null'
           and (jsonb_typeof(v_p -> 'attachment_path') <> 'string' or char_length(v_p ->> 'attachment_path') > 500
                or (v_p ->> 'attachment_path') not like p_company_id::text || '/%') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'attachment_invalid');
        end if;
        if v_m = 'credit' then
          if v_custf and v_cust.is_cash_customer then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'credit_cash_customer');
          end if;
          if v_credit_n > 0 then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_credit');
          end if;
          if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_allowed');
          end if;
          v_credit_n := v_credit_n + 1;
          v_credit := v_credit + coalesce(v_amt, 0);
        elsif v_m in ('cash', 'bank') then
          v_cash := v_cash + coalesce(v_amt, 0);
          v_kind := case when v_m = 'bank' then 'bank' else 'cash' end;
          if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
            if jsonb_typeof(v_p -> 'cash_account_id') <> 'string' or (v_p ->> 'cash_account_id') !~* c_uuid then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_invalid');
            else
              select * into v_box from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
              if not found then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
              elsif not v_box.is_active then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_inactive');
              elsif v_branch is not null and v_box.branch_id <> v_branch then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_branch');
              elsif v_pc is not null and v_box.currency <> v_pc then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_currency');
              elsif v_box.kind <> v_kind then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_kind');
              else
                v_boxf := true;
              end if;
            end if;
          elsif v_branch is not null and v_pc is not null then
            select x.* into v_box from public.cash_accounts x
             where x.company_id = p_company_id and x.branch_id = v_branch and x.kind = v_kind and x.currency = v_pc and x.is_active
             order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                                 and mm.key in ('cash', 'bank_default') and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
             limit 1;
            v_boxf := found;
            if not v_boxf then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_required');
            end if;
          end if;
        end if;
        if jsonb_array_length(v_errors) = v_n0 then
          v_prows := v_prows || jsonb_build_object('line_no', v_pi, 'method', v_m, 'cash_account_id', v_box.id, 'account_id', v_box.account_id, 'currency', v_pc,
            'amount', v_amt, 'reference', v_p -> 'reference', 'attachment_path', v_p -> 'attachment_path');
        end if;
        v_sum := v_sum + coalesce(v_amt, 0);
      end loop;
      if jsonb_array_length(v_errors) = 0 and v_sum <> v_tot then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_tot, 'paid', v_sum);
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the items (ascending), R54, the date guards
    select array_agg(distinct (x ->> 'item_id')::uuid) into v_items from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock';
    perform private.lock_items(v_items);
    for v_row in select e from jsonb_array_elements(v_rows) e order by (e ->> 'line_no')::int loop
      v_fraction := private.qty_fraction_check(p_company_id, (v_row ->> 'item_id')::uuid, (v_row ->> 'unit_id')::uuid, (v_row ->> 'qty')::numeric, (v_row ->> 'factor')::numeric);
      if v_fraction is not null then
        v_errors := v_errors || (jsonb_build_object('line', (v_row ->> 'line_no')::int, 'field', 'qty') || v_fraction);
      end if;
    end loop;
    if v_has_stock then
      select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'return_date')), '[]'::jsonb) into v_derr
        from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_wh.id, v_date,
               (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'line_no')::int, 'item_id', (x ->> 'item_id')::uuid) order by (x ->> 'line_no')::int), '[]'::jsonb)
/*T12 was "                  from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock'))) e;"*/                  from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock' and coalesce((x ->> 'warehouse_id')::uuid, v_wh.id) = v_wh.id))) e;/*<T12*/
      v_errors := v_errors || v_derr;
/*T12>*/      -- the lines that go to another warehouse, each by the counts and the opening of its own
      select v_errors || coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'return_date')), '[]'::jsonb) into v_errors
        from (select (x ->> 'warehouse_id')::uuid as wh, jsonb_agg(jsonb_build_object('line', (x ->> 'line_no')::int, 'item_id', (x ->> 'item_id')::uuid) order by (x ->> 'line_no')::int) as ls
                from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock' and (x ->> 'warehouse_id')::uuid <> v_wh.id group by 1 order by 1) w,
             jsonb_array_elements(private.stock_doc_date_errors(p_company_id, w.wh, v_date, w.ls)) e
       where e ->> 'code' <> 'no_fiscal_period';
      -- goods cancelled before their delivery leave 1143, as a delivery does: not before the day a note of the line was reversed (file 6, G)
      if v_und and v_date < v_today then
        select max(n.reverse_date) into v_rd from public.delivery_notes n join public.delivery_note_lines l on l.company_id = n.company_id and l.note_id = n.id
         where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.status = 'reversed' and l.invoice_line_id in (select (x ->> 'original_line_id')::uuid from jsonb_array_elements(v_rows) x);
        if v_date < v_rd then
          v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'before_reversal', 'reverse_date', v_rd);
        end if;
      end if;/*<T12*/
    end if;
    if v_has_inv and v_cash > 0 then
      -- a cash refund is never larger than what the invoice was paid (net of the cash refunded by its earlier returns): decision G
      v_paid := v_inv.paid_amount + private.document_allocated(p_company_id, 'sales_invoice', v_inv.id);
      select coalesce(sum(x.cash_refund), 0) into v_refunded from public.sales_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id;
      if v_cash > greatest(v_paid - v_refunded, 0) then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'refund_exceeds_paid', 'max', greatest(v_paid - v_refunded, 0));
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the approval of a return WITHOUT an invoice (decision F)
    if not v_has_inv then
      v_rr := 'return:' || v_tot::text || ':' || v_cash::text || ':' || v_cust.id::text || ':' || coalesce(v_wh.id::text, '-') || ':' || v_date::text || ':'
              || md5((select coalesce(string_agg((x ->> 'item_id') || '/' || (x ->> 'item_unit_id') || '/' || (x ->> 'qty') || '/' || (x ->> 'unit_price') || '/'
                                                 || coalesce(x ->> 'batch_id', '-') || '/' || (x ->> 'line_total'), ',' order by (x ->> 'line_no')::int), '')
                        from jsonb_array_elements(v_rows) x)
                     || '|' || (select coalesce(string_agg((y ->> 'method') || '/' || (y ->> 'amount') || '/' || coalesce(y ->> 'cash_account_id', '-') || '/' || coalesce(y ->> 'account_id', '-'), ',' order by (y ->> 'line_no')::int), '')
                                  from jsonb_array_elements(v_prows) y));
/*T12>*/      if exists (select 1 from jsonb_array_elements(v_rows) x where x ->> 'warehouse_id' is not null) then      -- the approver saw where the goods go
        v_rr := v_rr || ':' || md5((select string_agg(coalesce(x ->> 'warehouse_id', '-'), ',' order by (x ->> 'line_no')::int) from jsonb_array_elements(v_rows) x));
      end if;/*<T12*/
      v_own := private.has_permission(p_company_id, 'sales.return.approve');
      if v_own then
        v_appr := v_member;
      else
        if p_approval is null or (p_approval ->> 'token') is null then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED',
            detail = jsonb_build_object('reason', 'no_invoice', 'context', jsonb_build_object('type', 'sales_return', 'id', v_req::text, 'reason', v_rr))::text;
        end if;
        v_ap := jsonb_build_object('token', p_approval ->> 'token');
        v_appr := private.verify_approval(p_company_id, v_ap, 'sales.return.approve', jsonb_build_object('type', 'sales_return', 'id', v_req::text, 'reason', v_rr));
      end if;
    end if;

    -- -------------------------------------------------------------- the rate of a return without an invoice in USD
    if not v_has_inv and v_cur = 'USD' then
      v_inst := private.sales_rate_at(p_company_id, v_date);
      v_rate := private.current_rate(p_company_id, 'USD', v_inst);
      v_age := private.rate_age_minutes(p_company_id, 'USD', v_inst);
      if v_age > 1440 then
        v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
      end if;
    end if;

    -- -------------------------------------------------------------- the fiscal period, then the moves (the engine returns the amounts; the entry posts them)
    perform private.assert_period_open(p_company_id, v_date);
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
    if v_has_inv then
      -- I-1: per item, EVERY unrefilled part (seg 1, booked cost) of every line and batch of the return is posted before ANY refilled part (seg 2, receipt cost):
      -- the unrefilled units give back open deficit positions at the cost they were booked at (the engine charges nothing), and only then do the refilled units
      -- arrive at what the receipts cost. Posting a refilled part into a still-open deficit would let the engine re-value it at the average (COGS left behind).
      for r in select (e ->> 'id')::uuid as id, (e ->> 'line_no')::int as line_no, (e ->> 'item_id')::uuid as item_id, (x ->> 'batch_id')::uuid as batch_id,
/*T12 was "                      (x ->> 'base_qty')::numeric as base_qty, (x ->> 'cost')::numeric as cost
"*/                      (x ->> 'base_qty')::numeric as base_qty, (x ->> 'cost')::numeric as cost, (e ->> 'original_line_id')::uuid as ol, (e ->> 'warehouse_id')::uuid as wh
/*<T12*/                 from jsonb_array_elements(v_rows) e cross join lateral jsonb_array_elements(e -> 'alloc') x
                where e ->> 'kind' = 'stock'
                order by (e ->> 'item_id')::uuid, (x ->> 'seg')::int, (e ->> 'line_no')::int, (x ->> 'batch_id')::uuid nulls first loop
/*T12 was "        v_mv := private.apply_stock_move(p_company_id, v_branch, v_wh.id, r.item_id, r.batch_id, r.base_qty, null, 'sale_return', 'sales_return', v_ret_id, r.id, v_mat, r.cost);"*/        if v_und then
          v_mv := private.reservation_move(p_company_id, r.ol, 'release', r.base_qty, 'sales_return', v_ret_id, r.id, v_mat, null, r.cost);
          v_res_total := v_res_total + (v_mv ->> 'reserved_value')::numeric;
        else
          v_mv := private.apply_stock_move(p_company_id, v_branch, r.wh, r.item_id, r.batch_id, r.base_qty, null, 'sale_return', 'sales_return', v_ret_id, r.id, v_mat, r.cost);
        end if;/*<T12*/
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total + (v_mv ->> 'cost_amount')::numeric;
      end loop;
    else
      for r in select (e ->> 'id')::uuid as id, (e ->> 'line_no')::int as line_no, (e ->> 'item_id')::uuid as item_id, (e ->> 'base_qty')::numeric as base_qty,
                      (e ->> 'batch_id')::uuid as batch_id/*T12>*/, coalesce((e ->> 'warehouse_id')::uuid, v_wh.id) as wh/*<T12*/
                 from jsonb_array_elements(v_rows) e where e ->> 'kind' = 'stock'
                order by (e ->> 'item_id')::uuid, (e ->> 'batch_id')::uuid nulls first, (e ->> 'line_no')::int loop
/*T12 was "        v_mv := private.apply_stock_move(p_company_id, v_branch, v_wh.id, r.item_id, r.batch_id, r.base_qty, null, 'sale_return', 'sales_return', v_ret_id, r.id, v_mat);"*/        v_mv := private.apply_stock_move(p_company_id, v_branch, r.wh, r.item_id, r.batch_id, r.base_qty, null, 'sale_return', 'sales_return', v_ret_id, r.id, v_mat);/*<T12*/
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total + (v_mv ->> 'cost_amount')::numeric;
      end loop;
    end if;

    -- -------------------------------------------------------------- the number (late: the sequence row is held to the end), then the entries (decision D)
    v_number := private.next_number(p_company_id, v_branch, 'sales_return');
    v_desc := 'مرتجع مبيعات ' || v_number;
    v_fx := case when v_cur = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
    for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' in ('cash', 'bank') loop
      v_jl := v_jl || (jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'credit', (v_p ->> 'amount')::numeric, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end loop;
    if v_credit > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'ar', 'credit', v_credit, 'branch_id', v_branch, 'party_type', 'customer', 'party_id', v_cust.id, 'memo', v_desc) || v_fx);
    end if;
    select coalesce(sum((x ->> 'net')::numeric + (x ->> 'discount_net')::numeric), 0) into v_gross from jsonb_array_elements(v_rows) x;
    if v_gross > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'sales_returns', 'debit', v_gross, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end if;
    if v_sdn > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'sales_discount', 'credit', v_sdn, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end if;
    for r in select x ->> 'tax_account_out' as acc, sum((x ->> 'tax_amount')::numeric) as amt
               from jsonb_array_elements(v_rows) x where (x ->> 'tax_amount')::numeric > 0
              group by x ->> 'tax_account_out' order by x ->> 'tax_account_out' nulls last loop
      v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_output') else jsonb_build_object('account_id', r.acc::uuid) end
                       || jsonb_build_object('debit', r.amt, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end loop;
    v_entry := private.post_journal(p_company_id, v_branch, v_date, 'sales_return', v_ret_id, v_desc, v_jl);
/*T12>*/    if v_und and (v_cost_total > 0 or v_res_total > 0) then
      -- 1143 closes at the invoice's cost; what receipts since made of goods sold below zero goes to inventory (decision G)
      perform private.post_journal(p_company_id, v_branch, v_date, 'sales_return_cogs', v_ret_id, 'تكلفة ما لم يُسلَّم - ' || v_number,
        (select jsonb_agg(x.l || jsonb_build_object('branch_id', v_branch, 'memo', v_desc)) from (values
           (v_res_total, jsonb_build_object('account_key', 'inventory_undelivered', 'debit', v_res_total)),
           (v_cost_total - v_res_total, case when v_cost_total > v_res_total then jsonb_build_object('account_key', 'inventory', 'debit', v_cost_total - v_res_total)
                                             else jsonb_build_object('account_key', 'inventory', 'credit', v_res_total - v_cost_total) end),
           (v_cost_total, jsonb_build_object('account_key', 'cogs', 'credit', v_cost_total))) as x(a, l) where x.a <> 0));
      v_cost_total := 0;
    end if;/*<T12*/
    if v_cost_total > 0 then
      perform private.post_journal(p_company_id, v_branch, v_date, 'sales_return_cogs', v_ret_id, 'تكلفة مرتجع مبيعات ' || v_number,
        jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'branch_id', v_branch, 'debit', v_cost_total, 'memo', v_desc),
                          jsonb_build_object('account_key', 'cogs', 'branch_id', v_branch, 'credit', v_cost_total, 'memo', v_desc)));
    end if;

    -- -------------------------------------------------------------- the rows
    insert into public.sales_returns (id, company_id, branch_id, warehouse_id, original_invoice_id, number, return_date, customer_id, price_list_id, currency, price_rate,
                                      exchange_rate, invoice_discount, subtotal, discount_total, tax_total, total, total_base, cash_refund, balance_credit, notes,
                                      client_request_id, request_hash, approved_by, journal_entry_id, created_by/*T12>*/, undelivered/*<T12*/)
/*T12 was "    values (v_ret_id, p_company_id, v_branch, coalesce(v_wh.id, v_inv.warehouse_id), v_inv_id,"*/    values (v_ret_id, p_company_id, v_branch, coalesce(case when not v_expl and v_has_inv then (select min(x ->> 'warehouse_id')::uuid from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock' having count(distinct x ->> 'warehouse_id') = 1) end, v_wh.id, v_inv.warehouse_id), v_inv_id,/*<T12*/ v_number, v_date, v_cust.id, v_pl, v_cur, v_prate,
            v_rate, v_disc, v_sub, v_dt, v_tt, v_tot, private.round_money(v_tot * v_rate), v_cash, v_credit, v_notes,
            v_req, v_hash, v_appr, v_entry, v_uid/*T12>*/, v_und/*<T12*/)
    returning * into v_ret;
    insert into public.sales_return_lines (id, company_id, return_id, line_no, original_line_id, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross,
                                           discount, header_discount, tax_id, tax_rate, tax_inclusive, net, tax_amount, discount_net, line_total, batch_id/*T12>*/, warehouse_id/*<T12*/)
    select (x ->> 'id')::uuid, p_company_id, v_ret.id, (x ->> 'line_no')::int, (x ->> 'original_line_id')::uuid, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid,
           (x ->> 'qty')::numeric, (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric,
           (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric, (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean,
           (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric, (x ->> 'discount_net')::numeric, (x ->> 'line_total')::numeric, (x ->> 'batch_id')::uuid/*T12>*/, coalesce((x ->> 'warehouse_id')::uuid, v_wh.id)/*<T12*/
      from jsonb_array_elements(v_rows) x;
    for v_p in select e from jsonb_array_elements(v_prows) e loop
      insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base,
                                            change_amount, reference, attachment_path, created_by)
      values (p_company_id, v_branch, 'sales_return', v_ret.id, (v_p ->> 'line_no')::int, v_p ->> 'method', nullif(v_p ->> 'cash_account_id', '')::uuid, v_p ->> 'currency',
              (v_p ->> 'amount')::numeric, case when v_p ->> 'currency' = 'USD' then v_rate else 1 end,
              private.round_money((v_p ->> 'amount')::numeric * case when v_p ->> 'currency' = 'USD' then v_rate else 1 end), 0,
              v_p ->> 'reference', v_p ->> 'attachment_path', v_uid);
    end loop;
/*T12>*/    if v_und then
      perform private.delivery_state_refresh(p_company_id, v_inv.id);
    end if;/*<T12*/
    perform private.audit_event(p_company_id, 'sales_return_post', 'sales_returns', v_ret.id, v_ret.number,
      jsonb_build_object('customer_id', v_ret.customer_id, 'original_invoice_id', v_ret.original_invoice_id, 'total', v_ret.total, 'currency', v_ret.currency,
                         'cash_refund', v_ret.cash_refund, 'balance_credit', v_ret.balance_credit, 'entry_id', v_entry, 'approved_by', v_ret.approved_by,/*T12>*/ 'undelivered', v_und,/*<T12*/
                         'self_approved_return', coalesce(not v_has_inv and v_appr = v_member, false)));
  end if;

  return jsonb_build_object('id', v_ret.id, 'number', v_ret.number, 'status', v_ret.status, 'branch_id', v_ret.branch_id, 'warehouse_id', v_ret.warehouse_id,
    'original_invoice_id', v_ret.original_invoice_id, 'customer_id', v_ret.customer_id, 'return_date', v_ret.return_date, 'currency', v_ret.currency,
    'exchange_rate', v_ret.exchange_rate, 'subtotal', v_ret.subtotal, 'discount_total', v_ret.discount_total, 'tax_total', v_ret.tax_total, 'total', v_ret.total,
    'total_base', v_ret.total_base, 'cash_refund', v_ret.cash_refund, 'balance_credit', v_ret.balance_credit, 'journal_entry_id', v_ret.journal_entry_id,
    'approved_by', v_ret.approved_by,/*T12>*/ 'undelivered', v_ret.undelivered,/*<T12*/
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'original_line_id', l.original_line_id, 'item_id', l.item_id, 'qty', l.qty,
                       'base_qty', l.base_qty, 'unit_price', l.unit_price, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_return_lines l where l.company_id = p_company_id and l.return_id = v_ret.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', g.line_no, 'batch_id', g.batch_id, 'base_qty', g.q) order by g.line_no, g.expiry_date nulls last, g.batch_no), '[]'::jsonb)
                  from (select l.line_no, m.batch_id, bt.expiry_date, bt.batch_no, sum(m.qty) as q
                          from public.stock_moves m join public.sales_return_lines l on l.company_id = m.company_id and l.id = m.source_line_id
                          join public.batches bt on bt.company_id = m.company_id and bt.item_id = m.item_id and bt.id = m.batch_id
                         where m.company_id = p_company_id and m.source_type = 'sales_return' and m.source_id = v_ret.id and m.batch_id is not null
                         group by l.line_no, m.batch_id, bt.expiry_date, bt.batch_no) g),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'cash_account_id', x.cash_account_id, 'currency', x.currency,
                       'amount', x.amount, 'rate', x.rate, 'amount_base', x.amount_base) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'sales_return' and x.document_id = v_ret.id),
    'warnings', v_warn)
    || case when v_cost then jsonb_build_object('cogs_entry_id', (select e.id from public.journal_entries e
                                                                  where e.company_id = p_company_id and e.source_type = 'sales_return_cogs' and e.source_id = v_ret.id)) else '{}'::jsonb end
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsr_post$;

-- ================================================================ private.document_view_build (latest earlier body: 20270123000022_customer_po_paper.sql)
create or replace function private.document_view_build(p_company uuid, p_type text, p_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_doc   jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_more  jsonb;
  v_more_key text;
  v_branch uuid;
  v_customer uuid;
  v_company jsonb;                -- M3: the company's name and legal identity (was its name, text)
  v_extra jsonb := '{}'::jsonb;   -- N6: the receipt's named non-invoice settlements and its on-account part
  v_supplier uuid;                 -- PO: the supplier of a purchase order
  v_employee uuid;                 -- T5-9: the employee of a payslip
  v_party jsonb;                   -- M7: the document's party snapshot (null: none, the live row is read)
  v_seller jsonb;                  -- T7-A1: the document's seller snapshot (null: none, the company's live row is read)
  v_invoice_buyer boolean := false; -- T7-A3b: a sales invoice link (any customer type): its buyer's tax number and registration are shown
  v_out jsonb;
begin
  if p_type = 'sales_invoice' then
    select i.branch_id, i.customer_id, i.party_snapshot, i.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)/*T9-C>*/ || case when i.customer_po_number is null then '{}'::jsonb else jsonb_build_object('customer_po_number', i.customer_po_number) end/*<T9-C*/
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.sales_invoices i
     where i.company_id = p_company and i.id = p_id and i.status <> 'draft';
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_invoice_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = p_company and l.invoice_id = p_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = p_company and p.document_type = 'sales_invoice' and p.document_id = p_id;
    end if;

  elsif p_type = 'sales_return' then
    select r.branch_id, r.customer_id, r.party_snapshot, r.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)/*T12>*/ || case when r.undelivered then jsonb_build_object('undelivered', true) else '{}'::jsonb end/*<T12*/
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.sales_returns r
      left join public.sales_invoices oi on oi.company_id = r.company_id and oi.id = r.original_invoice_id
     where r.company_id = p_company and r.id = p_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_return_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = p_company and l.return_id = p_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = p_company and p.document_type = 'sales_return' and p.document_id = p_id;
    end if;

  elsif p_type = 'sales_quote' then   -- Q: a quote of any status; no cost, no id, no member
    select q.branch_id, q.customer_id, q.party_snapshot, q.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)/*T9-C>*/ || case when q.customer_po_number is null then '{}'::jsonb else jsonb_build_object('customer_po_number', q.customer_po_number) end/*<T9-C*/
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.sales_quotes q
      join public.companies co on co.id = q.company_id
     where q.company_id = p_company and q.id = p_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_quote_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = p_company and l.quote_id = p_id;
    end if;

  elsif p_type = 'purchase_order' then   -- PO (decision G): item, unit and quantity only - never a cost, never received_qty
    select o.branch_id, o.supplier_id, o.party_snapshot, o.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.purchase_orders o
     where o.company_id = p_company and o.id = p_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty)/*T9-B>*/
                                    || case when it.hs_code is not null and exists (select 1 from public.suppliers s where s.company_id = p_company
                                                                                       and s.id = v_supplier and s.supplier_kind = 'imported')
                                            then jsonb_build_object('hs_code', it.hs_code) else '{}'::jsonb end/*<T9-B*/
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.purchase_order_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.units u on u.company_id = l.company_id and u.id = l.unit_id
       where l.company_id = p_company and l.order_id = p_id;
    end if;

  elsif p_type = 'payslip' then   -- T5-9 (D): one employee's line of an approved / paid run; no id, no bank, no account
    select l.branch_id, l.employee_id, r.seller_snapshot,   -- T7-A1: + the run's seller snapshot (a payslip is a line of its run)
           jsonb_build_object('number', r.number, 'month', to_char(r.month, 'YYYY-MM'), 'kind', r.kind, 'status', r.status, 'currency', 'SDG',
                              'salary_currency', l.salary_currency, 'salary_basic', l.salary_basic, 'days_served', l.days_served,
                              'absent_days', l.absent_days, 'late_minutes', l.late_minutes, 'overtime_hours', l.overtime_hours,
                              'basic', l.basic, 'absence', l.absence, 'late', l.late, 'overtime', l.overtime, 'allowances', l.allowances,
                              'deductions', l.deductions, 'adjustments', l.adjustments, 'advances', l.advances, 'net', l.net,
                              'paid_amount', l.paid_amount)
      into v_branch, v_employee, v_seller, v_doc   -- T7-A1: + v_seller
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = p_company and l.id = p_id and r.status in ('approved', 'paid');
    if found then
      -- the employee's own allowances and deductions (an employer contribution is not his pay; no account ids)
      select coalesce(jsonb_agg(jsonb_build_object('kind', x ->> 'kind', 'code', x ->> 'code', 'name_ar', x ->> 'name_ar', 'amount', (x ->> 'amount')::numeric)
                                order by case x ->> 'kind' when 'allowance' then 0 else 1 end, (x ->> 'code') collate "C"), '[]'::jsonb)
        into v_lines
        from public.payroll_lines l, jsonb_array_elements(l.components) x
       where l.company_id = p_company and l.id = p_id and x ->> 'kind' in ('allowance', 'deduction');
      v_more_key := 'adjustments';
      select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'amount', a.amount) order by a.created_at, a.id), '[]'::jsonb)
        into v_more
        from public.payroll_adjustments a
       where a.company_id = p_company and a.line_id = p_id;
    end if;

  elsif p_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id, v.party_snapshot, v.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.vouchers v
      join public.cash_accounts ca on ca.company_id = v.company_id and ca.id = v.cash_account_id
     where v.company_id = p_company and v.id = p_id and v.type = 'receipt' and v.party_type = 'customer' and v.status <> 'draft';
    if found then
      v_more_key := 'allocations';
      select coalesce(jsonb_agg(jsonb_build_object('number', i.number, 'currency', a.currency, 'amount', a.amount)
                                order by i.due_date nulls last, i.invoice_date, i.posted_at, i.number collate "C"), '[]'::jsonb)
        into v_more
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
       where a.company_id = p_company and a.voucher_id = p_id and a.document_type = 'sales_invoice';
      -- N6: the earlier debts it settled by name (no id: what they are, their date, the customer's own reference of an opening line, the amount),
      -- and the part left on the customer's account (the receipt currency), so the page never calls a named settlement a credit
      v_extra := jsonb_build_object(
        'debit_allocations', (
          select coalesce(jsonb_agg(jsonb_build_object('kind', case when e.source_type = 'customer_opening' then 'opening_balance' else 'earlier_debt' end,
                                                       'date', l.entry_date, 'reference', ol.reference, 'currency', a.currency, 'amount', a.amount)
                                    order by l.entry_date, l.line_no, l.id), '[]'::jsonb)
            from public.voucher_allocations a
            join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
            join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
            left join public.customer_opening_lines ol on e.source_type = 'customer_opening' and ol.company_id = e.company_id
                                                      and ol.opening_id = e.source_id and ol.line_no = l.line_no
           where a.company_id = p_company and a.voucher_id = p_id and a.document_type = 'customer_debit'),
        'on_account', (private.customer_receipt_result(p_company, p_id) -> 'unallocated'));
    end if;
  end if;

  if v_doc is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  -- T7-A1: the seller as the document was issued (its seller snapshot without the version key: the same ten keys); else (a draft quote or
  -- order, a document the backfill did not reach) the company as it is now, as before
  if v_seller is not null then
    -- T7-A1h: the ten NAMED keys of the stored snapshot (was v_seller - 'v'): a key added to a stored snapshot never reaches the page
    v_company := jsonb_build_object('name', v_seller -> 'name', 'legal_name', v_seller -> 'legal_name', 'name_en', v_seller -> 'name_en',
                                    'tax_number', v_seller -> 'tax_number', 'commercial_registration', v_seller -> 'commercial_registration',
                                    'address', v_seller -> 'address', 'city', v_seller -> 'city', 'country', v_seller -> 'country',
                                    'phone', v_seller -> 'phone', 'email', v_seller -> 'email');
  else
    -- M3: the name as before, and the identity the company prints on its documents (null = not set; nothing private, no id)
    select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                              'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                              'country', c.country, 'phone', c.phone, 'email', c.email)
      into v_company from public.companies c where c.id = p_company;
  end if;
  -- T7-A3b (the owner's decision of 2026-12-20; was T7-A3 B): every sales invoice link shows its buyer's tax number and registration, whatever
  -- the customer's type; their values come from the snapshot as issued (the live row only when the invoice holds none), null = not set
  v_invoice_buyer := p_type = 'sales_invoice';
  v_out := jsonb_build_object(
    'type', p_type,
    'company', v_company,   -- M3: was jsonb_build_object('name', <name>); T7-A1: the seller snapshot first
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)/*T9-A>*/ || case when b.city is null then '{}'::jsonb else jsonb_build_object('city', b.city) end/*<T9-A*/
                 from public.branches b where b.company_id = p_company and b.id = v_branch),
    -- M7: the customer as the document was issued to him (its snapshot), else as he is now; never his national ID, e-mail or contact
    -- (T8-4: his phone and address are added below, on an invoice and a quote alone). T7-A3b (A): his name, tax number and registration on a sales invoice (any type); {name} alone on every other document
    'customer', case when v_party is not null
                     then case when v_invoice_buyer   -- T7-A3b
                               then jsonb_build_object('name', v_party ->> 'name', 'tax_number', v_party ->> 'tax_number',
                                                       'commercial_registration', v_party ->> 'commercial_registration')
                               else jsonb_build_object('name', v_party ->> 'name') end   -- T7-A3
                     else (select case when v_invoice_buyer   -- T7-A3b
                                       then jsonb_build_object('name', cu.name, 'tax_number', cu.tax_number, 'commercial_registration', cu.commercial_registration)
                                       else jsonb_build_object('name', cu.name) end   -- T7-A3
                             from public.customers cu where cu.company_id = p_company and cu.id = v_customer) end,
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  -- T8-4: the customer's phone and address on a sales invoice and a quote, as they are now (contact data, not his tax identity: never in the
  -- snapshot); a key only for what is written, and nothing for the walk-in customer
  if p_type in ('sales_invoice', 'sales_quote') and jsonb_typeof(v_out -> 'customer') = 'object' then
    v_out := jsonb_set(v_out, '{customer}', (v_out -> 'customer') || coalesce(
      (select jsonb_strip_nulls(jsonb_build_object('phone', nullif(btrim(cu.phone), ''), 'address', nullif(btrim(cu.address), '')))
         from public.customers cu where cu.company_id = p_company and cu.id = v_customer and not cu.is_cash_customer), '{}'::jsonb));
  end if;
  -- T8-4 end
/*T9-A>*/  -- the customer's English name on every paper that names him: the one of the day of issue (an older snapshot has none), of a draft today's
  if jsonb_typeof(v_out -> 'customer') = 'object' then
    v_out := jsonb_set(v_out, '{customer}', (v_out -> 'customer') || jsonb_strip_nulls(jsonb_build_object('name_en',
      case when v_party is not null then v_party ->> 'name_en'
           else (select cu.name_en from public.customers cu where cu.company_id = p_company and cu.id = v_customer) end)));
  end if;
  -- what the company prints under an invoice and a quote, as it is now; a key only for what is set
  if p_type in ('sales_invoice', 'sales_quote') then
    v_out := v_out || (select jsonb_strip_nulls(jsonb_build_object('invoice_footer', nullif(btrim(c.settings ->> 'invoice_footer', E' \t\r\n'), ''),
                                                                   'bank_accounts', c.settings -> 'print_bank_accounts'))
                         from public.companies c where c.id = p_company);
  end if;/*<T9-A*/
  if p_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             -- M7: the supplier as the order was sent to him (its snapshot), else as he is now; never his bank data, phone, e-mail, contact or
             -- address. T7-A3 (C): his name alone (M7's tax number and registration dropped: the controller's ruling A3)
             || jsonb_build_object('supplier', case when v_party is not null
                                                    then jsonb_build_object('name', v_party ->> 'name')   -- T7-A3
                                                    else (select jsonb_build_object('name', s.name)   -- T7-A3
                                                            from public.suppliers s where s.company_id = p_company and s.id = v_supplier) end);
/*T9-A>*/    -- where the goods are to be delivered, when the order's warehouse has an address
    v_out := jsonb_set(v_out, '{document}', (v_out -> 'document') || coalesce(
      (select jsonb_build_object('delivery', jsonb_build_object('name_ar', w.name_ar, 'name_en', w.name_en, 'address', w.address))
         from public.purchase_orders o join public.warehouses w on w.company_id = o.company_id and w.id = o.warehouse_id
        where o.company_id = p_company and o.id = p_id and w.address is not null), '{}'::jsonb));/*<T9-A*/
/*T9-B>*/    -- the goods' weight (kg) and volume (m3), of the lines whose item has one; partial: another line's item has none
    v_out := jsonb_set(v_out, '{document}', (v_out -> 'document') || (
      select case when count(i.weight_kg) > 0 then jsonb_build_object('weight_kg', trim_scale(round(sum(l.base_qty * i.weight_kg), 6)),
                                                                      'weight_partial', count(i.weight_kg) < count(*)) else '{}'::jsonb end
             || case when count(i.volume_m3) > 0 then jsonb_build_object('volume_m3', trim_scale(round(sum(l.base_qty * i.volume_m3), 6)),
                                                                         'volume_partial', count(i.volume_m3) < count(*)) else '{}'::jsonb end
        from public.purchase_order_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where l.company_id = p_company and l.order_id = p_id));/*<T9-B*/
  elsif p_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = p_company and e.id = v_employee));
  end if;
  return v_out;
end $$;

-- ================================================================ the account of a company that was created while the files were being applied
-- ==== BEGIN BACKFILL T12-1143 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'inventory_undelivered'
            where g.code = '114' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'inventory_undelivered' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1143', '1144', '1145', '1146', '1147', '1148', '1149']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T12: company % has no free code from 1143 to 1149 for the goods sold and not delivered', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'inventory_undelivered'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'inventory_undelivered', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T12-1143 ====
