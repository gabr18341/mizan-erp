-- T013 file 2 of PR 3: a sum shared over goods that are partly on the way, partly in stock and partly sold; taken back again; and what one line of a purchase is worth to
-- the supplier when it is returned or claimed. Nothing calls the three helpers yet; the three replaced bodies read tables that are empty: safe alone.
-- Decisions:
--  A. private.purchase_value_spread shares a sum of each line by its units of today: awaited (1144), arrived and still ours (1141, and the average), arrived and gone (5111).
--     «Still ours» = least(pool + our own trucks, arrived and not returned); a price credit (sign -1) keeps the rule of an immediate purchase, without the trucks.
--  B. private.purchase_value_unspread is not a new split: each part comes back from where it is NOW. What the document itself had put on sales comes off sales, whatever was
--     bought since; the rest comes off stock for the units still here and off sales for those sold since, the older stock taken as sold first. Only quantities decide.
--     Older or later than the document is one clock: stock_moves.created_at against the shift's own created_at, this invoice's notes too, never receipt_notes.created_at.
--  C. Both are called ONCE for a source (unique keys), post no journal, take no lock and judge no right, date or later document: the caller has done so, and holds the rows
--     of the invoice, its items (all of them), its lines. Contract: T013 pr3-brief 4. The next part of T013 calls them with `expense_distribution` and does not redefine them.
--  D. private.purchase_currency_share is a COPY of the arithmetic of purchase_return_post, with the claims that stand counted among what was taken before. An immediate purchase
--     keeps the original, so that its figures cannot move.
--  E. receipt_note_reverse: units sold before the note is reversed had a part of a late cost on the cost of sales: that part goes back to it (rule 3), or stock would be short.
--  F. purchase_last_value_event answers one row a line: the latest day. opening_stock_undo stops at a value shared since.
set local lock_timeout = '5s';

-- ================================================================ private.purchase_currency_share
-- [{line_id, base_qty, ...}] in, the same with gross, discount, net, tax out, in the invoice's currency. A line may come several times: each entry begins where the one above
-- it ended. (1) the original share: the cumulative share after these units less the share before them, so parts always add up to the line; (2) the price credits not netted
-- yet come off by what these entries take of what is still held; the entries that empty the invoice take all that is left (decision D2 of 20270120000005).
create or replace function private.purchase_currency_share(p_company uuid, p_invoice uuid, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rows jsonb := '[]'::jsonb;
  v_seen jsonb := '{}'::jsonb;   -- line -> units of it above, in this call
  v_l record;
  e record;
  v_q numeric;
  v_b numeric;
  v_cn numeric;
  v_ct numeric;
  v_pi record;
  v_un numeric;
  v_ut numeric;
  v_rn numeric;
  v_rt numeric;
  v_on numeric := 0;
  v_ot numeric := 0;
  v_dtot numeric;
  v_dtax numeric;
begin
  for e in select x.y, x.n from jsonb_array_elements(p_lines) with ordinality x(y, n) order by x.n loop
    select l.id, l.gross, l.discount_amount, l.net, l.tax_amount, l.base_qty, coalesce(l.tax_inclusive, false) as incl,
           (select coalesce(sum(rl.base_qty), 0) from public.purchase_return_lines rl where rl.company_id = p_company and rl.original_line_id = l.id)
           + (select coalesce(sum(cl.base_qty), 0) from public.purchase_claim_lines cl join public.purchase_claims c on c.company_id = cl.company_id and c.id = cl.claim_id
               where cl.company_id = p_company and cl.invoice_line_id = l.id and c.status <> 'cancelled') as taken
      into strict v_l from public.purchase_invoice_lines l where l.company_id = p_company and l.invoice_id = p_invoice and l.id = (e.y ->> 'line_id')::uuid;
    v_b := v_l.taken + coalesce((v_seen ->> v_l.id::text)::numeric, 0);
    v_q := v_b + (e.y ->> 'base_qty')::numeric;
    v_seen := v_seen || jsonb_build_object(v_l.id::text, v_q - v_l.taken);
    v_rows := v_rows || (e.y || jsonb_build_object('n', e.n, 'incl', v_l.incl,
      'gross', private.round_money(v_l.gross * v_q / v_l.base_qty) - private.round_money(v_l.gross * v_b / v_l.base_qty),
      'discount', private.round_money(v_l.discount_amount * v_q / v_l.base_qty) - private.round_money(v_l.discount_amount * v_b / v_l.base_qty),
      'net', private.round_money(v_l.net * v_q / v_l.base_qty) - private.round_money(v_l.net * v_b / v_l.base_qty),
      'tax', private.round_money(v_l.tax_amount * v_q / v_l.base_qty) - private.round_money(v_l.tax_amount * v_b / v_l.base_qty)));
  end loop;
  select coalesce(sum(x.subtotal), 0), coalesce(sum(x.tax_total), 0) into v_cn, v_ct
    from public.purchase_returns x where x.company_id = p_company and x.original_invoice_id = p_invoice and x.kind = 'price_credit';
  if v_cn + v_ct > 0 then
    select coalesce(sum(private.round_money(l.net * coalesce(q.q, 0) / l.base_qty)), 0) as op_n, coalesce(sum(private.round_money(l.tax_amount * coalesce(q.q, 0) / l.base_qty)), 0) as op_t,
           coalesce(sum(l.net), 0) as lv_n, coalesce(sum(l.tax_amount), 0) as lv_t, coalesce(sum(q.n), 0) as g_n, coalesce(sum(q.t), 0) as g_t
      into v_pi
      from public.purchase_invoice_lines l
      left join (select u.line_id, sum(u.base_qty) as q, sum(u.net) as n, sum(u.tax_amount) as t
                   from (select rl.original_line_id as line_id, rl.base_qty, rl.net, rl.tax_amount from public.purchase_return_lines rl join public.purchase_invoice_lines l2 on l2.company_id = rl.company_id and l2.id = rl.original_line_id
                          where rl.company_id = p_company and l2.invoice_id = p_invoice
                         union all
                         select cl.invoice_line_id, cl.base_qty, cl.net, cl.tax_amount from public.purchase_claim_lines cl join public.purchase_claims c on c.company_id = cl.company_id and c.id = cl.claim_id
                          where c.company_id = p_company and c.invoice_id = p_invoice and c.status <> 'cancelled') u
                  group by u.line_id) q on q.line_id = l.id
     where l.company_id = p_company and l.invoice_id = p_invoice;
    select coalesce(sum((y ->> 'net')::numeric + (y ->> 'tax')::numeric), 0), coalesce(sum((y ->> 'tax')::numeric), 0) into v_on, v_ot from jsonb_array_elements(v_rows) y;
    v_un := v_cn + v_ct - ((v_pi.op_n - v_pi.g_n) + (v_pi.op_t - v_pi.g_t));                  -- the credits not netted yet
    v_ut := least(greatest(v_ct - (v_pi.op_t - v_pi.g_t), 0), greatest(v_un, 0));             -- of which tax
    v_un := greatest(v_un, 0);
    v_rn := (v_pi.lv_n - v_pi.op_n) + (v_pi.lv_t - v_pi.op_t);                                -- the original value still held
    v_rt := v_pi.lv_t - v_pi.op_t;
    v_dtot := case when v_on >= v_rn then v_un when v_rn > 0 then private.round_money(v_un * v_on / v_rn) else 0 end;
    v_dtot := least(greatest(v_dtot, 0), v_on);
    v_dtax := case when v_rt <= 0 then 0 when v_ot >= v_rt then v_ut else private.round_money(v_ut * v_ot / v_rt) end;
    v_dtax := least(greatest(v_dtax, greatest(v_dtot - (v_on - v_ot), 0)), v_ot, v_dtot);
    -- over the entries by their net and their tax, largest remainder; gross follows (net, and tax when the price holds it)
    v_rows := (select jsonb_agg(a.y || jsonb_build_object('net', (a.y ->> 'net')::numeric - a.dn, 'tax', (a.y ->> 'tax')::numeric - a.dt,
                                                          'gross', greatest((a.y ->> 'gross')::numeric - a.dn - case when (a.y ->> 'incl')::boolean then a.dt else 0 end, 0)) order by a.ln)
                 from (select b.y, b.ln, b.fn + case when b.rn_n <= round((v_dtot - v_dtax - b.sfn) * 100) then 0.01 else 0 end as dn,
                              b.ft + case when b.rn_t <= round((v_dtax - b.sft) * 100) then 0.01 else 0 end as dt
                         from (select c.*, row_number() over (order by c.en - c.fn desc, c.ln) as rn_n, sum(c.fn) over () as sfn,
                                      row_number() over (order by c.et - c.ft desc, c.ln) as rn_t, sum(c.ft) over () as sft
                                 from (select g.*, floor(g.en * 100) / 100 as fn, floor(g.et * 100) / 100 as ft
                                         from (select z.y, (z.y ->> 'n')::int as ln,
                                                      case when v_on - v_ot > 0 then (v_dtot - v_dtax) * (z.y ->> 'net')::numeric / (v_on - v_ot) else 0 end as en,
                                                      case when v_ot > 0 then v_dtax * (z.y ->> 'tax')::numeric / v_ot else 0 end as et
                                                 from jsonb_array_elements(v_rows) z(y)) g) c) b) a);
  end if;
  return (select coalesce(jsonb_agg(z.y - 'n' - 'incl' order by (z.y ->> 'n')::int), '[]'::jsonb) from jsonb_array_elements(v_rows) z(y));
end $$;

-- ================================================================ private.purchase_value_spread
-- p_lines [{line_id, amount}]: a line at most once, amounts >= 0. p_component goods | expense; p_sign 1, or -1 for a price credit. The caller holds the invoice, ALL its items
-- (private.lock_items), its purchase_line_receipts / _costs; it posts the entry. Returns what each account takes, all >= 0, together the sum of the amounts.
create or replace function private.purchase_value_spread(p_company uuid, p_invoice uuid, p_source_type text, p_source_id uuid, p_lines jsonb, p_component text, p_sign int, p_date date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_at timestamptz := clock_timestamp();   -- after the items' locks: every earlier move of theirs is older
  v_branch uuid;
  r record;
  i record;
  v_a numeric;
  v_over numeric;
  v_p numeric;
  v_tot numeric;
  v_tr numeric;
  v_rows jsonb := '[]'::jsonb;             -- the lines, in their order: what the rows of the table need
  v_transit numeric := 0;
  v_inv numeric := 0;
  v_cogs numeric := 0;
  v_q numeric;
  v_own numeric;
  v_n numeric;
  v_held numeric;
  v_part numeric;
  v_ic public.item_costs%rowtype;
  v_new numeric;
begin
  if p_sign is null or p_sign not in (1, -1) or p_component is null or p_component not in ('goods', 'expense') then
    raise exception 'purchase_value_spread: sign or component';
  end if;
  select v.branch_id into strict v_branch from public.purchase_invoices v where v.company_id = p_company and v.id = p_invoice;
  if exists (select 1 from jsonb_array_elements(p_lines) e where (e ->> 'amount')::numeric is null or (e ->> 'amount')::numeric < 0)
     or (select count(distinct e ->> 'line_id') < count(*) from jsonb_array_elements(p_lines) e) then
    raise exception 'purchase_value_spread: an amount below zero, or a line twice';
  end if;

  -- ---------------------------------------------------------------- the lines: their part on the way, and the rest
  for r in select x.line_id, x.item_id, x.open_qty as o, x.received_qty as rq, l.line_no, (e.y ->> 'amount')::numeric as amount, k.goods_total, k.goods_transit, k.expense_total, k.expense_transit, k.cost_version,
                  (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b where b.company_id = p_company and b.original_line_id = x.line_id) as t
             from jsonb_array_elements(p_lines) e(y)
             left join public.purchase_line_receipts x on x.company_id = p_company and x.invoice_id = p_invoice and x.line_id = (e.y ->> 'line_id')::uuid
             left join public.purchase_invoice_lines l on l.company_id = p_company and l.id = x.line_id
             left join public.purchase_line_costs k on k.company_id = p_company and k.line_id = x.line_id
            where (e.y ->> 'amount')::numeric > 0 order by l.line_no loop
    if r.line_id is null then
      raise exception 'purchase_value_spread: a line of another invoice';
    end if;
    v_a := r.amount;
    v_over := 0;
    v_tot := case p_component when 'goods' then r.goods_total else r.expense_total end;
    v_tr := case p_component when 'goods' then r.goods_transit else r.expense_transit end;
    if p_sign < 0 then
      v_over := greatest(v_a - v_tot, 0);          -- more than the line still carries: no unit has it, the cost of sales
      v_a := v_a - v_over;
    elsif r.o + r.rq - r.t = 0 then
      raise exception 'purchase_value_spread: nothing of the line is kept';
    end if;
    v_p := case when r.rq - r.t = 0 then v_a when r.o = 0 then 0 else private.round_money(v_a * r.o / (r.o + r.rq - r.t)) end;
    if p_sign < 0 then
      v_p := least(greatest(v_p, v_tr - (v_tot - v_a)), v_tr);
    end if;
    update public.purchase_line_costs k
       set goods_total = k.goods_total + case p_component when 'goods' then p_sign * v_a else 0 end, goods_transit = k.goods_transit + case p_component when 'goods' then p_sign * v_p else 0 end,
           expense_total = k.expense_total + case p_component when 'expense' then p_sign * v_a else 0 end, expense_transit = k.expense_transit + case p_component when 'expense' then p_sign * v_p else 0 end,
           cost_version = k.cost_version + 1, updated_at = now()
     where k.company_id = p_company and k.line_id = r.line_id;
    v_transit := v_transit + v_p;
    v_rows := v_rows || jsonb_build_object('line_id', r.line_id, 'ln', r.line_no, 'item_id', r.item_id, 'a', v_a, 'p', v_p, 'over', v_over, 'o', r.o, 'm', r.rq - r.t, 't', r.t, 'v', r.cost_version + 1, 'c', 0);
  end loop;

  -- ---------------------------------------------------------------- the items: the arrived part, on what is still held and on what is gone
  for i in select (y ->> 'item_id')::uuid as item_id, sum((y ->> 'a')::numeric - (y ->> 'p')::numeric) as amount from jsonb_array_elements(v_rows) y where (y ->> 'a')::numeric > 0 group by 1 order by 1 loop
    select coalesce(sum(sb.qty) filter (where w.kind <> 'transit'), 0), coalesce(sum(sb.qty) filter (where w.kind = 'transit'), 0) into v_q, v_own
      from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id where sb.company_id = p_company and sb.item_id = i.item_id;
    v_q := v_q - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company and sr.item_id = i.item_id);      -- sold and not delivered: no part of the value
    select sum(x.received_qty) - (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b join public.purchase_line_receipts y on y.company_id = b.company_id and y.line_id = b.original_line_id
                                   where b.company_id = p_company and y.invoice_id = p_invoice and y.item_id = i.item_id) into v_n
      from public.purchase_line_receipts x where x.company_id = p_company and x.invoice_id = p_invoice and x.item_id = i.item_id;
    v_held := case when v_q <= 0 then 0 else least(v_q + case when p_sign > 0 then v_own else 0 end, v_n) end;
    v_part := case when v_n > 0 then private.round_money(i.amount * v_held / v_n) else 0 end;
    select * into v_ic from public.item_costs c where c.company_id = p_company and c.item_id = i.item_id for update;
    if p_sign < 0 then
      v_part := least(v_part, greatest(coalesce(v_ic.stock_value_base, 0), 0));
    end if;
    v_new := v_ic.avg_cost_base;
    if v_part > 0 then
      v_new := greatest(round((v_ic.stock_value_base + p_sign * v_part) / v_q, 10), 0);
      update public.item_costs c set stock_value_base = c.stock_value_base + p_sign * v_part, avg_cost_base = v_new, updated_at = now() where c.company_id = p_company and c.item_id = i.item_id;
    end if;
    v_inv := v_inv + v_part;
    v_cogs := v_cogs + i.amount - v_part;
    -- the lines' parts of what went to the cost of sales: by what each had arrived, largest remainder, then their order
    if i.amount > v_part then
      select jsonb_agg(q.y || jsonb_build_object('c', case when q.c is null then (q.y ->> 'c')::numeric else q.c end) order by q.ln) into v_rows
        from (select z.y, z.ln, z.f + case when z.rn <= round((i.amount - v_part - z.sf) * 100) then 0.01 else 0 end as c
                from (select g.*, row_number() over (order by g.ex - g.f desc, g.ln) as rn, sum(g.f) over () as sf
                        from (select y, (y ->> 'ln')::int as ln, x.ex, floor(x.ex * 100) / 100 as f from jsonb_array_elements(v_rows) y
                               cross join lateral (select (i.amount - v_part) * ((y ->> 'a')::numeric - (y ->> 'p')::numeric) / i.amount as ex) x where (y ->> 'item_id')::uuid = i.item_id) g) z
              union all
              select y, (y ->> 'ln')::int, null from jsonb_array_elements(v_rows) y where (y ->> 'item_id')::uuid <> i.item_id) q;
    end if;
    insert into public.item_value_shifts (company_id, branch_id, item_id, source_type, source_id, received_amount, inventory_amount, cogs_amount, received_qty, kept_qty, pool_qty, own_transit_qty,
                                          avg_before, avg_after, shift_date, created_at, created_by)
    values (p_company, v_branch, i.item_id, p_source_type, p_source_id, p_sign * i.amount, p_sign * v_part, p_sign * (i.amount - v_part), v_n, v_held, v_q, v_own, v_ic.avg_cost_base, v_new, p_date, v_at, auth.uid());
  end loop;
  insert into public.purchase_cost_spreads (company_id, branch_id, invoice_id, line_id, source_type, source_id, component, amount, transit_amount, received_amount, cogs_amount, live_qty, open_qty, arrived_qty,
                                            returned_qty, cost_version, spread_date, created_at, created_by)
  select p_company, v_branch, p_invoice, (y ->> 'line_id')::uuid, p_source_type, p_source_id, p_component, p_sign * (y ->> 'a')::numeric, p_sign * (y ->> 'p')::numeric,
         p_sign * ((y ->> 'a')::numeric - (y ->> 'p')::numeric), p_sign * (y ->> 'c')::numeric, (y ->> 'o')::numeric + (y ->> 'm')::numeric, (y ->> 'o')::numeric, (y ->> 'm')::numeric, (y ->> 't')::numeric,
         (y ->> 'v')::int, p_date, v_at, auth.uid()
    from jsonb_array_elements(v_rows) y where (y ->> 'a')::numeric > 0;
  return (select jsonb_build_object('transit', v_transit, 'inventory', v_inv, 'cogs', v_cogs + coalesce(sum((y ->> 'over')::numeric), 0),
                   'lines', coalesce(jsonb_agg(jsonb_build_object('line_id', y -> 'line_id', 'transit', y -> 'p', 'received', (y ->> 'a')::numeric - (y ->> 'p')::numeric + (y ->> 'over')::numeric,
                                                                  'cogs', (y ->> 'c')::numeric + (y ->> 'over')::numeric) order by (y ->> 'ln')::int), '[]'::jsonb))
            from jsonb_array_elements(v_rows) y);
end $$;

-- ================================================================ private.purchase_value_unspread
-- The undo of a source spread with sign 1 (design 4.4-F). Returns what comes OFF each account, together what was spread. The caller posts the mirror of the source's entry and
-- one entry for the difference. IN_USE {own_transit, item_id}: everything we have of an item is in our own truck, and a part should come off its value.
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
revoke execute on function private.purchase_currency_share(uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function private.purchase_value_spread(uuid, uuid, text, uuid, jsonb, text, int, date) from public, anon, authenticated;
revoke execute on function private.purchase_value_unspread(uuid, text, uuid, date) from public, anon, authenticated;

-- ================================================================ private.purchase_last_value_event (latest earlier body: 20270131000001_receipt_state.sql)
create or replace function private.purchase_last_value_event(p_company uuid, p_lines uuid[])
returns table (line_id uuid, event_date date, what text)
language sql stable security definer set search_path = ''
as $$
/*T13-3>*/  -- one row a line, the latest day. A claim's cancel gives its goods back to what is awaited; it answers `cost` and names no claim: who receives goods reads it
  select distinct on (q.line_id) q.line_id, q.event_date, q.what from (
  select cl.invoice_line_id as line_id, max(c.cancel_date) as event_date, 'cost'::text as what
    from public.purchase_claim_lines cl join public.purchase_claims c on c.company_id = cl.company_id and c.id = cl.claim_id
   where cl.company_id = p_company and cl.invoice_line_id = any (p_lines) and c.status = 'cancelled'
   group by cl.invoice_line_id
  union all
/*<T13-3*/  select l.invoice_line_id, max(n.reverse_date), 'reversal'
    from public.receipt_note_lines l join public.receipt_notes n on n.company_id = l.company_id and n.id = l.note_id
   where l.company_id = p_company and l.invoice_line_id = any (p_lines) and n.kind = 'later' and n.status = 'reversed'
   group by l.invoice_line_id/*T13-3>*/) q
   order by q.line_id, q.event_date desc, q.what/*<T13-3*/;
$$;

-- ================================================================ public.receipt_note_reverse (latest earlier body: 20270131000003_receipt_notes.sql)
create or replace function public.receipt_note_reverse(p_company_id uuid, p_note_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_errors jsonb := '[]'::jsonb;
  v_pre public.receipt_notes%rowtype;
  v_n public.receipt_notes%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_at timestamptz := now();
  v_today date;
  r record;
  v_q public.purchase_line_receipts%rowtype;
  v_c public.purchase_line_costs%rowtype;
  v_back numeric;              -- of the line, returned to the supplier
  v_held numeric;              -- the units the line still stands for: awaited, or received and not returned
  v_g numeric;
  v_e numeric;
  v_diff numeric := 0;         -- what the goods carry now less what the note's entry took off 1144
/*T13-3>*/  v_x numeric;                 -- what a late cost had put on the cost of sales for these units
  v_late numeric := 0;/*<T13-3*/
  v_rev uuid;
  v_adj uuid;
begin
  perform private.authorize(p_company_id, 'inventory.receipt.post');
  select * into v_pre from public.receipt_notes n where n.company_id = p_company_id and n.id = p_note_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.receipt.post', v_pre.branch_id);
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when v_reason is null then 'required' else 'too_long' end);
  end if;
  if jsonb_array_length(v_errors) = 0 and v_pre.kind = 'immediate' then
    v_errors := v_errors || jsonb_build_object('field', 'note_id', 'code', 'immediate');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.invoice_id for update;     -- the invoice row first, as every writer of its receipts
  select * into v_n from public.receipt_notes n where n.company_id = p_company_id and n.id = p_note_id for update;
  if v_n.status = 'reversed' then
    if v_n.reverse_request_id = p_request_id and v_n.reversed_by is not distinct from auth.uid() then
      return private.receipt_note_json(p_company_id, v_n.id) || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
    end if;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_n.status)::text;
  end if;
  perform 1 from public.warehouses w where w.company_id = p_company_id and w.id = v_n.warehouse_id for key share;
  perform private.lock_items((select array_agg(distinct l.item_id) from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id));
  perform 1 from public.purchase_orders o
   where o.company_id = p_company_id
     and o.id in (select ol.order_id from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                   where l.company_id = p_company_id and l.invoice_id = v_n.invoice_id)
   order by o.id for update;
  perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_n.invoice_id order by x.line_id for update;

  -- 1. what went back to the supplier came in by some note: without this one the others must still cover it (line and batch)
  if exists (
    select 1 from (select l.invoice_line_id, l.batch_id from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by 1, 2) k
     where (select coalesce(sum(l.base_qty), 0) from public.receipt_note_lines l join public.receipt_notes n on n.company_id = l.company_id and n.id = l.note_id
             where l.company_id = p_company_id and l.invoice_line_id = k.invoice_line_id and l.batch_id is not distinct from k.batch_id and n.status = 'posted' and n.id <> v_n.id)
         < (select coalesce(sum(x.base_qty), 0) from public.purchase_return_lines x where x.company_id = p_company_id and x.original_line_id = k.invoice_line_id and x.batch_id is not distinct from k.batch_id)) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
  end if;
  -- 2. the goods are still all there, item by item: the warehouse's balance of the batch, the company's pool, the warehouse's available
  for r in select 1 as k, min(l.line_no) as line_no, l.item_id, l.batch_id, sum(l.base_qty) as q,
                  coalesce((select sum(sb.qty) from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_n.warehouse_id and sb.item_id = l.item_id
                                                                               and sb.batch_id is not distinct from l.batch_id), 0) as av
             from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by l.item_id, l.batch_id
           union all
           select 2, min(l.line_no), l.item_id, null, sum(l.base_qty),
                  coalesce((select sum(sb.qty) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
                             where sb.company_id = p_company_id and sb.item_id = l.item_id and w.kind <> 'transit'), 0)
                  - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = l.item_id)
             from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by l.item_id
           union all
           select 3, min(l.line_no), l.item_id, null, sum(l.base_qty), private.stock_available(p_company_id, v_n.warehouse_id, l.item_id)
             from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by l.item_id
           order by 1, 2 loop
    if r.av < r.q then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_strip_nulls(jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'batch_id', r.batch_id, 'received', trim_scale(r.q),
                                                      'available', trim_scale(greatest(r.av, 0))))::text;
    end if;
  end loop;
  -- 3. the period of today
  select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
  perform private.assert_period_open(p_company_id, v_today);

  for r in select l.*, k.goods_amount, k.expense_amount, k.cost_version as note_version
             from public.receipt_note_lines l join public.receipt_note_line_costs k on k.company_id = l.company_id and k.note_line_id = l.id
            where l.company_id = p_company_id and l.note_id = v_n.id order by l.item_id, l.line_no loop
    select * into v_q from public.purchase_line_receipts x where x.company_id = p_company_id and x.line_id = r.invoice_line_id;
    select * into v_c from public.purchase_line_costs c where c.company_id = p_company_id and c.line_id = r.invoice_line_id for update;
    select coalesce(sum(x.base_qty), 0) into v_back from public.purchase_return_lines x where x.company_id = p_company_id and x.original_line_id = r.invoice_line_id;
    v_held := v_q.open_qty + v_q.received_qty - v_back;
    -- what these units carry now: the last received ones all that is received; at the note's own cost its own amount; else their share of the line's cost of today
    if r.base_qty = v_q.received_qty - v_back then
      v_g := v_c.goods_total - v_c.goods_transit;
      v_e := v_c.expense_total - v_c.expense_transit;
    elsif v_c.cost_version = r.note_version then
      v_g := least(r.goods_amount, v_c.goods_total - v_c.goods_transit);
      v_e := least(r.expense_amount, v_c.expense_total - v_c.expense_transit);
    else
      v_g := greatest(private.round_money(v_c.goods_total * (v_q.open_qty + r.base_qty) / v_held) - v_c.goods_transit, 0);
      v_e := greatest(private.round_money(v_c.expense_total * (v_q.open_qty + r.base_qty) / v_held) - v_c.expense_transit, 0);
    end if;
/*T13-3>*/    -- a document since the note (a claim's freight, a price credit) put a part of its sum on the cost of sales, for units sold: these units' share of that part goes back
    -- to it, and not to stock (design 4.4-B, rule 3). Only of a document that stands; a price credit's is below zero
    select least(private.round_money(coalesce(sum(s.cogs_amount * least(r.base_qty, s.arrived_qty) / s.arrived_qty) filter (where s.component = 'expense'), 0)), v_e)
           + private.round_money(coalesce(sum(s.cogs_amount * least(r.base_qty, s.arrived_qty) / s.arrived_qty) filter (where s.component = 'goods'), 0)) into v_x
      from public.purchase_cost_spreads s
     where s.company_id = p_company_id and s.line_id = r.invoice_line_id and not s.undo and s.cost_version > r.note_version and s.arrived_qty > 0
       and not exists (select 1 from public.purchase_cost_spreads u where u.company_id = p_company_id and u.source_type = s.source_type and u.source_id = s.source_id and u.line_id = s.line_id and u.undo);
    v_late := v_late + v_x;
/*<T13-3*/    perform private.apply_stock_move(p_company_id, v_n.branch_id, v_n.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null, 'purchase_return', 'receipt_note', v_n.id, r.id, v_at, v_g + v_e/*T13-3>*/ - v_x/*<T13-3*/);
    update public.purchase_line_receipts x set received_qty = x.received_qty - r.base_qty, updated_at = now() where x.company_id = p_company_id and x.line_id = r.invoice_line_id;
    update public.purchase_line_costs c set goods_transit = c.goods_transit + v_g, expense_transit = c.expense_transit + v_e, updated_at = now()
     where c.company_id = p_company_id and c.line_id = r.invoice_line_id;
    v_diff := v_diff + v_g + v_e - r.goods_amount - r.expense_amount;
  end loop;
  if v_n.journal_entry_id is not null then
    v_rev := private.reverse_journal(p_company_id, v_n.journal_entry_id, v_today, v_reason);
  end if;
  if v_diff <> 0/*T13-3>*/ or v_late <> 0/*<T13-3*/ then
    v_adj := private.post_journal(p_company_id, v_n.branch_id, v_today, 'receipt_note_adjust', v_n.id, 'فرق تكلفة إلغاء إذن استلام ' || v_n.number,
/*T13-3 was "      jsonb_build_array(jsonb_build_object('account_id', v_inv.transit_account_id, 'branch_id', v_n.branch_id, 'currency', 'SDG', case when v_diff > 0 then 'debit' else 'credit' end, abs(v_diff)),
                        jsonb_build_object('account_key', 'inventory', 'branch_id', v_n.branch_id, 'currency', 'SDG', case when v_diff > 0 then 'credit' else 'debit' end, abs(v_diff))));"*/      (select jsonb_agg(x.l || jsonb_build_object('branch_id', v_n.branch_id, 'currency', 'SDG', case when x.dr > 0 then 'debit' else 'credit' end, abs(x.dr)) order by x.n)
         from (values (1, jsonb_build_object('account_id', v_inv.transit_account_id), v_diff), (2, jsonb_build_object('account_key', 'inventory'), v_late - v_diff),
                      (3, jsonb_build_object('account_key', 'cogs'), - v_late)) x(n, l, dr) where x.dr <> 0));/*<T13-3*/
  end if;
  update public.receipt_notes n set status = 'reversed', updated_at = now(), reversed_at = v_at, reversed_by = auth.uid(), reverse_date = v_today, reverse_reason = v_reason,
         reverse_request_id = p_request_id, reversal_entry_id = v_rev, adjust_entry_id = v_adj
   where n.company_id = p_company_id and n.id = v_n.id;
  perform private.order_line_refresh(p_company_id, v_n.invoice_id);
  perform private.purchase_receipt_refresh(p_company_id, v_n.invoice_id);
  perform private.audit_event(p_company_id, 'receipt_note_reverse', 'receipt_notes', v_n.id, v_n.number,
    jsonb_build_object('reason', v_reason, 'invoice_id', v_n.invoice_id, 'invoice_number', v_inv.number, 'warehouse_id', v_n.warehouse_id));
  return private.receipt_note_json(p_company_id, v_n.id) || jsonb_build_object('warnings', '[]'::jsonb);
end $$;

-- ================================================================ public.opening_stock_undo (latest earlier body: 20270126000004_delivery_guards.sql)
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
/*T12>*/  if v_bad is null then
    select m.item_id into v_bad from public.stock_reservation_moves m
     where m.company_id = p_company_id and m.item_id = any (v_items) and m.created_at > v_last order by m.item_id limit 1;
  end if;/*<T12*/
/*T13-3>*/  -- a cost shared since over the units held (a claim's freight, a price credit of a purchase received later) changed the item's value without a move
  if v_bad is null then
    select s.item_id into v_bad from public.item_value_shifts s
     where s.company_id = p_company_id and s.item_id = any (v_items) and s.created_at > v_last order by s.item_id limit 1;
  end if;/*<T13-3*/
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
             where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit')/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = x.item_id)/*<T12*/ - x.dq < 0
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
