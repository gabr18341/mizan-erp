-- T013 PR 4a, file 6 (fix round 1): the undo of a claim or of a distribution while some of the goods are in our own truck. It took the truck's part from what is in hand, and what that could not give from
-- the cost of sales with nothing sold (10 at 100, 1,000 distributed, 9 on the road, cancelled: 5111 -800, stock 1,800; 5 on the road: the 5 in hand worth nothing until it arrives). Now an undo that
-- takes anything off stock is refused (IN_USE own_transit, as when all of it is on the road) until the truck is received. With nothing on the road nothing changes. One block added, nothing else:
-- no table, no grant, no document changes. Safe alone.
set local lock_timeout = '5s';

-- ================================================================ private.purchase_value_unspread (latest earlier body: 20270202000002_value_spread.sql)
create or replace function private.purchase_value_unspread(p_company uuid, p_source_type text, p_source_id uuid, p_date date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_at timestamptz := clock_timestamp();
  s record;                                -- the source's row of an item
  w record;                                -- ... of a line
  n record;
  v_invoice uuid;
  v_p numeric;
  v_x numeric;
  v_arr numeric;
  v_rem numeric;
  v_rest numeric;                          -- of the item: neither on the way nor put on sales by the source itself
  v_own_cogs numeric;
  v_old numeric;                           -- the value the units of the older notes carry
  v_notes jsonb;                           -- the later notes that stand: {note: value}
  v_lines jsonb;
  v_transit numeric := 0;
  v_inv numeric := 0;
  v_cogs numeric := 0;
  v_q numeric;
  v_own numeric;
  v_n numeric;
  v_held numeric;
  v_q0 numeric;
  v_gx numeric;
  v_gone numeric;
  v_f jsonb;                               -- new stock since the source: [{at, q}]
  v_new numeric;
  v_o numeric;
  v_remi numeric;
  v_ahead numeric;
  v_size numeric;
  v_tv numeric;
  v_left numeric;
  v_seen numeric;
  v_st numeric;
  v_ic public.item_costs%rowtype;
  v_avg numeric;
begin
  if exists (select 1 from public.purchase_cost_spreads c where c.company_id = p_company and c.source_type = p_source_type and c.source_id = p_source_id and not c.undo and c.amount < 0) then
    raise exception 'purchase_value_unspread: a price credit is not undone';
  end if;
  for s in select * from public.item_value_shifts h where h.company_id = p_company and h.source_type = p_source_type and h.source_id = p_source_id and not h.undo order by h.item_id loop
    v_rest := 0; v_own_cogs := 0; v_old := 0; v_notes := '{}'::jsonb; v_lines := '[]'::jsonb;
    -- -------------------------------------------------------------- the lines: what is still on the way, what the source itself had put on the cost of sales
    for w in select c.*, x.open_qty as o, x.received_qty as rq, l.line_no, k.expense_total, k.expense_transit, k.goods_total, k.goods_transit, k.cost_version as now_version,
                    (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b where b.company_id = p_company and b.original_line_id = c.line_id) as t,
                    (select coalesce(sum(nl.base_qty), 0) from public.receipt_note_lines nl join public.receipt_notes rn on rn.company_id = nl.company_id and rn.id = nl.note_id
                       join public.stock_moves m on m.company_id = nl.company_id and m.id = nl.stock_move_id
                      where nl.company_id = p_company and nl.invoice_line_id = c.line_id and rn.status = 'posted' and m.created_at < s.created_at) as old_units
               from public.purchase_cost_spreads c
               join public.purchase_line_receipts x on x.company_id = c.company_id and x.line_id = c.line_id
               join public.purchase_line_costs k on k.company_id = c.company_id and k.line_id = c.line_id
               join public.purchase_invoice_lines l on l.company_id = c.company_id and l.id = c.line_id
              where c.company_id = p_company and c.source_type = p_source_type and c.source_id = p_source_id and not c.undo and x.item_id = s.item_id order by l.line_no loop
      v_invoice := w.invoice_id;
      v_p := case when w.rq = w.returned_qty then w.amount when w.o = 0 then 0 else private.round_money(w.amount * w.o / w.live_qty) end;
      v_p := least(v_p, case w.component when 'goods' then w.goods_transit else w.expense_transit end);
      v_arr := case when w.rq = w.returned_qty then 0 else private.round_money((w.amount - v_p) * (w.rq - w.t) / (w.rq - w.returned_qty)) end;       -- what the line still carries of the arrived part
      v_arr := least(v_arr, case w.component when 'goods' then w.goods_total - w.goods_transit else w.expense_total - w.expense_transit end);
      v_rem := greatest(w.old_units - w.returned_qty, 0);
      v_x := case when w.arrived_qty = 0 then 0 when v_rem = w.arrived_qty then w.cogs_amount else private.round_money(w.cogs_amount * v_rem / w.arrived_qty) end;
      v_x := least(v_x, w.amount - v_p);
      update public.purchase_line_costs k
         set goods_total = k.goods_total - case w.component when 'goods' then v_p + v_arr else 0 end, goods_transit = k.goods_transit - case w.component when 'goods' then v_p else 0 end,
             expense_total = k.expense_total - case w.component when 'expense' then v_p + v_arr else 0 end, expense_transit = k.expense_transit - case w.component when 'expense' then v_p else 0 end,
             cost_version = k.cost_version + 1, updated_at = now()
       where k.company_id = p_company and k.line_id = w.line_id;
      v_transit := v_transit + v_p;
      v_own_cogs := v_own_cogs + v_x;
      v_rest := v_rest + w.amount - v_p - v_x;
      if v_rem > 0 then
        v_old := v_old + greatest(w.amount * v_rem / w.live_qty - v_x, 0);
      end if;
      v_notes := v_notes || (select coalesce(jsonb_object_agg(q.note_id, coalesce((v_notes ->> q.note_id::text)::numeric, 0) + w.amount * q.units / w.live_qty), '{}'::jsonb)
                               from (select nl.note_id, sum(nl.base_qty) as units from public.receipt_note_lines nl join public.receipt_notes rn on rn.company_id = nl.company_id and rn.id = nl.note_id
                                       join public.stock_moves m on m.company_id = nl.company_id and m.id = nl.stock_move_id
                                      where nl.company_id = p_company and nl.invoice_line_id = w.line_id and rn.status = 'posted' and m.created_at > s.created_at group by nl.note_id) q);
      v_lines := v_lines || jsonb_build_object('line_id', w.line_id, 'ln', w.line_no, 'component', w.component, 'a', w.amount, 'p', v_p, 'x', v_x, 'o', w.o, 'm', w.rq - w.t, 't', w.t, 'v', w.now_version + 1);
    end loop;

    -- -------------------------------------------------------------- the rest: off stock for the units still here, off the cost of sales for those that have left since
    select coalesce(sum(sb.qty) filter (where wh.kind <> 'transit'), 0), coalesce(sum(sb.qty) filter (where wh.kind = 'transit'), 0) into v_q, v_own
      from public.stock_balances sb join public.warehouses wh on wh.company_id = sb.company_id and wh.id = sb.warehouse_id where sb.company_id = p_company and sb.item_id = s.item_id;
    v_q := v_q - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company and sr.item_id = s.item_id);
    v_n := coalesce((select sum(x.received_qty) from public.purchase_line_receipts x where x.company_id = p_company and x.invoice_id = v_invoice and x.item_id = s.item_id), 0)
           - coalesce((select sum(b.base_qty) from public.purchase_return_lines b join public.purchase_line_receipts y on y.company_id = b.company_id and y.line_id = b.original_line_id
                        where b.company_id = p_company and y.invoice_id = v_invoice and y.item_id = s.item_id), 0);
    v_held := case when v_q <= 0 then 0 else least(v_q + v_own, v_n) end;
    v_st := 0;
    select * into v_ic from public.item_costs c where c.company_id = p_company and c.item_id = s.item_id for update;
    v_avg := v_ic.avg_cost_base;
    if v_rest > 0 then
      v_q0 := s.pool_qty + s.own_transit_qty;
      -- purchases, notes of other purchases and openings that came in before the source and were undone since: no sale
      select coalesce(sum(o.qty), 0) into v_gx
        from public.stock_moves u
        join public.stock_moves o on o.company_id = u.company_id and o.item_id = u.item_id and o.created_at < s.created_at
                                 and (u.move_type = 'purchase_return' and o.move_type = 'purchase_receipt' and o.source_type = u.source_type and o.source_id = u.source_id and o.source_line_id = u.source_line_id
                                      and o.batch_id is not distinct from u.batch_id
                                      or u.move_type = 'opening_reversal' and o.move_type = 'opening' and o.id = u.source_line_id)
       where u.company_id = p_company and u.item_id = s.item_id and u.created_at > s.created_at
         and (u.move_type = 'opening_reversal' or u.move_type = 'purchase_return' and u.source_type in ('purchase_invoice', 'receipt_note'))
         and not (u.source_type = 'receipt_note' and exists (select 1 from public.receipt_notes rn where rn.company_id = p_company and rn.id = u.source_id and rn.invoice_id = v_invoice));
      -- this invoice's own older notes, reversed since
      select coalesce(sum(nl.base_qty), 0) into v_gone
        from public.receipt_note_lines nl join public.receipt_notes rn on rn.company_id = nl.company_id and rn.id = nl.note_id and rn.invoice_id = v_invoice and rn.status = 'reversed'
        join public.stock_moves m on m.company_id = nl.company_id and m.id = nl.stock_move_id and m.created_at < s.created_at
        join public.stock_moves u on u.company_id = nl.company_id and u.item_id = nl.item_id and u.move_type = 'purchase_return' and u.source_type = 'receipt_note' and u.source_line_id = nl.id and u.created_at > s.created_at
       where nl.company_id = p_company and nl.item_id = s.item_id;
      -- new stock since the source, and goods that had left BEFORE it and came back: the moment they left is their sale's (its reservation, when sold for a later delivery)
      select coalesce(jsonb_agg(jsonb_build_object('at', z.at, 'q', z.q)), '[]'::jsonb) into v_f
        from (select m.created_at as at, m.qty as q
                from public.stock_moves m
               where m.company_id = p_company and m.item_id = s.item_id and m.created_at > s.created_at and m.qty > 0
                 and case m.move_type
                       when 'purchase_receipt' then not (m.source_type = 'receipt_note' and exists (select 1 from public.receipt_notes rn where rn.company_id = p_company and rn.id = m.source_id and rn.invoice_id = v_invoice))
                                                    and not exists (select 1 from public.stock_moves u where u.company_id = p_company and u.item_id = m.item_id and u.move_type = 'purchase_return' and u.source_type = m.source_type
                                                                                                         and u.source_id = m.source_id and u.source_line_id = m.source_line_id and u.batch_id is not distinct from m.batch_id)
                       when 'opening' then not exists (select 1 from public.stock_moves u where u.company_id = p_company and u.item_id = m.item_id and u.move_type = 'opening_reversal' and u.source_line_id = m.id)
                       when 'manual_receipt' then true
                       when 'count_adjust' then true
                       when 'sale_return' then coalesce((
                         select least((select min(rm.created_at) from public.stock_reservation_moves rm where rm.company_id = p_company and rm.line_id = sl.line_id and rm.kind = 'reserve'),
                                      (select min(o.created_at) from public.stock_moves o where o.company_id = p_company and o.item_id = m.item_id and o.move_type = 'sale' and o.source_type = 'sales_invoice' and o.source_line_id = sl.line_id))
                           from (select case when m.source_type = 'sales_return' then (select rl.original_line_id from public.sales_return_lines rl where rl.company_id = p_company and rl.id = m.source_line_id)
                                             else m.source_line_id end as line_id) sl) < s.created_at, true)       -- a return that names no invoice is new stock
                       when 'write_off_reversal' then coalesce((
                         select min(o.created_at) from public.stock_adjustments a join public.stock_moves o on o.company_id = a.company_id and o.source_type = 'stock_adjustment' and o.source_id = a.reverses_id
                            and o.move_type = 'write_off' and o.item_id = m.item_id where a.company_id = p_company and a.id = m.source_id) < s.created_at, true)
                       else false end
              union all
              select g.created_at, abs(g.qty) from public.stock_reservation_moves g
               where g.company_id = p_company and g.item_id = s.item_id and g.kind = 'release' and g.created_at > s.created_at
                 and (select min(rm.created_at) from public.stock_reservation_moves rm where rm.company_id = p_company and rm.line_id = g.line_id and rm.kind = 'reserve') < s.created_at) z;
      -- of all the item's lines on this invoice, also those that took nothing of the source: the units that had arrived then and still stand
      select coalesce(sum(greatest(q.units - q.back, 0)), 0) into v_remi
        from (select (select coalesce(sum(nl.base_qty), 0) from public.receipt_note_lines nl join public.receipt_notes rn on rn.company_id = nl.company_id and rn.id = nl.note_id
                        join public.stock_moves m on m.company_id = nl.company_id and m.id = nl.stock_move_id
                       where nl.company_id = p_company and nl.invoice_line_id = x.line_id and rn.status = 'posted' and m.created_at < s.created_at) as units,
                     (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b join public.stock_moves m on m.company_id = b.company_id and m.source_type = 'purchase_return' and m.source_id = b.return_id
                                                                                                                      and m.source_line_id = b.id and m.created_at < s.created_at
                       where b.company_id = p_company and b.original_line_id = x.line_id) as back
                from public.purchase_line_receipts x where x.company_id = p_company and x.invoice_id = v_invoice and x.item_id = s.item_id) q;
      select coalesce(sum(nl.base_qty), 0) into v_new
        from public.receipt_note_lines nl join public.receipt_notes rn on rn.company_id = nl.company_id and rn.id = nl.note_id and rn.invoice_id = v_invoice and rn.status = 'posted'
        join public.stock_moves m on m.company_id = nl.company_id and m.id = nl.stock_move_id and m.created_at > s.created_at
       where nl.company_id = p_company and nl.item_id = s.item_id;
      v_o := v_q0 - v_gx - v_gone + (select coalesce(sum((f ->> 'q')::numeric), 0) from jsonb_array_elements(v_f) f) + v_new - (v_q + v_own);       -- the units that have left since
      -- the units of the older notes first, behind the stock that was older than they
      v_tv := 0;
      v_left := 0;
      if s.received_qty > 0 then
        v_size := least(s.kept_qty, greatest(v_q0 - v_gx, 0)) * v_remi / s.received_qty;
        v_ahead := greatest(v_q0 - v_gx - s.kept_qty, 0);
        v_tv := v_old;
        v_left := case when v_size > 0 then v_old * (1 - least(greatest(v_o - v_ahead, 0), v_size) / v_size) when v_o <= v_ahead then v_old else 0 end;
      end if;
      -- then each later note, behind the old pool and all that came in before it
      v_seen := 0;
      for n in select nl.note_id, min(m.created_at) as at, sum(nl.base_qty) as units
                 from public.receipt_note_lines nl join public.receipt_notes rn on rn.company_id = nl.company_id and rn.id = nl.note_id and rn.invoice_id = v_invoice and rn.status = 'posted'
                 join public.stock_moves m on m.company_id = nl.company_id and m.id = nl.stock_move_id and m.created_at > s.created_at
                where nl.company_id = p_company and nl.item_id = s.item_id group by nl.note_id order by 2 loop
        v_ahead := least(v_q0, greatest(v_q0 - v_gx - v_gone, 0)) + v_seen + (select coalesce(sum((f ->> 'q')::numeric) filter (where (f ->> 'at')::timestamptz < n.at), 0) from jsonb_array_elements(v_f) f);
        v_x := coalesce((v_notes ->> n.note_id::text)::numeric, 0);
        v_tv := v_tv + v_x;
        v_left := v_left + v_x * (1 - least(greatest(v_o - v_ahead, 0), n.units) / n.units);
        v_seen := v_seen + n.units;
      end loop;
      if v_tv > 0 then
        v_st := case when v_left = v_tv then v_rest else private.round_money(v_rest * v_left / v_tv) end;
      end if;
      if v_q <= 0 then
        if v_own > 0 and v_st > 0 then
          raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'own_transit', 'item_id', s.item_id)::text;
        end if;
        v_st := 0;
      end if;
/*T13-4>*/      if v_own > 0 and v_st > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'own_transit', 'item_id', s.item_id)::text;
      end if;/*<T13-4*/
      v_st := least(v_st, greatest(coalesce(v_ic.stock_value_base, 0), 0));
      if v_st > 0 then
        v_avg := greatest(round((v_ic.stock_value_base - v_st) / v_q, 10), 0);
        update public.item_costs c set stock_value_base = c.stock_value_base - v_st, avg_cost_base = v_avg, updated_at = now() where c.company_id = p_company and c.item_id = s.item_id;
      end if;
    end if;
    v_inv := v_inv + v_st;
    v_cogs := v_cogs + v_own_cogs + v_rest - v_st;

    -- -------------------------------------------------------------- what is written: the lines' parts off the cost of sales = their own, and of the rest by the rest of each
    insert into public.item_value_shifts (company_id, branch_id, item_id, source_type, source_id, undo, received_amount, inventory_amount, cogs_amount, received_qty, kept_qty, pool_qty, own_transit_qty,
                                          avg_before, avg_after, shift_date, created_at, created_by)
    values (p_company, s.branch_id, s.item_id, p_source_type, p_source_id, true, - (v_own_cogs + v_rest), - v_st, - (v_own_cogs + v_rest - v_st), v_n, v_held, v_q, v_own, v_ic.avg_cost_base, v_avg, p_date, v_at, auth.uid());
    insert into public.purchase_cost_spreads (company_id, branch_id, invoice_id, line_id, source_type, source_id, undo, component, amount, transit_amount, received_amount, cogs_amount, live_qty, open_qty,
                                              arrived_qty, returned_qty, cost_version, spread_date, created_at, created_by)
    select p_company, s.branch_id, v_invoice, (z.y ->> 'line_id')::uuid, p_source_type, p_source_id, true, z.y ->> 'component', - (z.y ->> 'a')::numeric, - (z.y ->> 'p')::numeric,
           (z.y ->> 'p')::numeric - (z.y ->> 'a')::numeric, - ((z.y ->> 'x')::numeric + z.f + case when z.rn <= round((v_rest - v_st - z.sf) * 100) then 0.01 else 0 end),
           (z.y ->> 'o')::numeric + (z.y ->> 'm')::numeric, (z.y ->> 'o')::numeric, (z.y ->> 'm')::numeric, (z.y ->> 't')::numeric, (z.y ->> 'v')::int, p_date, v_at, auth.uid()
      from (select g.*, row_number() over (order by g.ex - g.f desc, g.ln) as rn, sum(g.f) over () as sf
              from (select y, (y ->> 'ln')::int as ln, q.ex, floor(q.ex * 100) / 100 as f from jsonb_array_elements(v_lines) y
                     cross join lateral (select case when v_rest > 0 then (v_rest - v_st) * ((y ->> 'a')::numeric - (y ->> 'p')::numeric - (y ->> 'x')::numeric) / v_rest else 0 end as ex) q) g) z;
  end loop;
  return jsonb_build_object('transit', v_transit, 'inventory', v_inv, 'cogs', v_cogs);
end $$;
