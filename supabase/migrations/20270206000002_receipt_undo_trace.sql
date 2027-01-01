-- T013 PR 5a, file 2: when a receipt is undone after a late cost, the share that comes back off the cost of sales (5111) leaves one row an item in item_value_shifts (source receipt_note).
-- Nothing reads such a row yet and no figure, entry or move of the reversal changes: safe alone.
-- Decisions:
--  A. Only the part of distributed expenses (distributions, and claims that left their freight with us). The share of a price credit, which the same reversal gives back, is not late cost.
--  B. received_amount = cogs_amount = minus the part, inventory_amount 0: what returns to the goods on the way is in the entry and in purchase_line_costs.
-- Redefined, same signature, security, settings and grants; what is added stands between the marks T13-5a (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

alter table public.item_value_shifts
  drop constraint item_value_shifts_source_type_check,
  add constraint item_value_shifts_source_type_check check (source_type in ('expense_distribution', 'purchase_claim', 'purchase_return', 'receipt_note'));

-- ================================================================ public.receipt_note_reverse (latest earlier body: 20270202000002_value_spread.sql)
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
  v_adj uuid;/*T13-5a>*/
  v_part numeric;              -- of v_x, the part of distributed expenses: a price credit's is not late cost
  v_parts jsonb := '{}'::jsonb;  -- item -> the sum of them/*<T13-5a*/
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
    select least(private.round_money(coalesce(sum(s.cogs_amount * least(r.base_qty, s.arrived_qty) / s.arrived_qty) filter (where s.component = 'expense'), 0)), /*T13-5a was "v_e)
           + private.round_money("*/v_e),
           private.round_money(/*<T13-5a*/coalesce(sum(s.cogs_amount * least(r.base_qty, s.arrived_qty) / s.arrived_qty) filter (where s.component = 'goods'), 0)) /*T13-5a was "into v_x"*/into v_part, v_x/*<T13-5a*/
      from public.purchase_cost_spreads s
     where s.company_id = p_company_id and s.line_id = r.invoice_line_id and not s.undo and s.cost_version > r.note_version and s.arrived_qty > 0
       and not exists (select 1 from public.purchase_cost_spreads u where u.company_id = p_company_id and u.source_type = s.source_type and u.source_id = s.source_id and u.line_id = s.line_id and u.undo);/*T13-5a>*/
    v_x := v_x + v_part;
    v_parts := v_parts || jsonb_build_object(r.item_id::text, coalesce((v_parts ->> r.item_id::text)::numeric, 0) + v_part);/*<T13-5a*/
    v_late := v_late + v_x;
/*<T13-3*/    perform private.apply_stock_move(p_company_id, v_n.branch_id, v_n.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null, 'purchase_return', 'receipt_note', v_n.id, r.id, v_at, v_g + v_e/*T13-3>*/ - v_x/*<T13-3*/);
    update public.purchase_line_receipts x set received_qty = x.received_qty - r.base_qty, updated_at = now() where x.company_id = p_company_id and x.line_id = r.invoice_line_id;
    update public.purchase_line_costs c set goods_transit = c.goods_transit + v_g, expense_transit = c.expense_transit + v_e, updated_at = now()
     where c.company_id = p_company_id and c.line_id = r.invoice_line_id;
    v_diff := v_diff + v_g + v_e - r.goods_amount - r.expense_amount;
  end loop;/*T13-5a>*/
  -- the late cost that leaves the cost of sales with these units, item by item: no figure above depends on it, and without it the cost of sales of an item could not be told from its moves and its changes of value
  insert into public.item_value_shifts (company_id, branch_id, item_id, source_type, source_id, received_amount, inventory_amount, cogs_amount, received_qty, kept_qty, pool_qty, own_transit_qty, shift_date, created_at, created_by)
  select p_company_id, v_n.branch_id, l.item_id, 'receipt_note', v_n.id, - q.part, 0, - q.part, sum(l.base_qty), 0, 0, 0, v_today, clock_timestamp(), auth.uid()
    from public.receipt_note_lines l cross join lateral (select (v_parts ->> l.item_id::text)::numeric as part) q
   where l.company_id = p_company_id and l.note_id = v_n.id and q.part <> 0 group by l.item_id, q.part order by l.item_id;/*<T13-5a*/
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
