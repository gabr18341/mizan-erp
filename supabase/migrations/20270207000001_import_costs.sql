-- T013 PR 5b, file 1: what a shipment cost (report_import_costs), the sheet behind «تكلفة الشحنة», its print and its file. It reads; it writes nothing, takes no lock, logs no event.
-- Nothing calls it before the app is updated: safe alone.
-- Decisions:
--  A. Who reads it: who reads the purchase itself (the cost view, and posting purchases or making orders, in its branch). A purchase of a branch the reader does not reach is NOT_FOUND, as
--     one that is not there: nothing tells them apart.
--  B. Any posted purchase received later has a sheet, a local one too. One received at once: invoice_id / not_later; the last of T013 widens that.
--  C. A line's total = goods_total + expense_total of purchase_line_costs, what the ledger holds of it, sold or not. Goods at the invoice's rate + extra costs + its shares of the distributions
--     that stand + the freight of lost goods that moved here or away + what claims, price credits and returns took off (these three at or below zero) add up to it.
--  D. Claims by his answer, of the claims that are not cancelled: open (1156 still), accepted (his credit notes), refused (5113). lost = refused + what distributions and claims put on 5113
--     because nothing was left to take it: all of the shipment's 5113. cents = what claims took off 1144 less what they ask: their 5515.
--  E. An expense of a branch the reader does not reach keeps its sum and has no kind (as expense_distributions_read): one kind {"hidden": true} for all such.
--  F. Every figure in pounds. unit_cost: of the invoice line's unit, four decimals, null when nothing is kept: the cost of this shipment's goods, not the item's average.
set local lock_timeout = '5s';

-- ================================================================ public.report_import_costs
create function public.report_import_costs(p_company_id uuid, p_invoice_id uuid)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_i public.purchase_invoices%rowtype;
  v_rate numeric;
  v_out jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if not private.has_permission(p_company_id, 'purchases.invoice.post') then
    perform private.authorize(p_company_id, 'purchases.order.create', null, false);
  end if;
  select * into v_i from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id and private.can_access_branch(p_company_id, i.branch_id);
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_i.status <> 'posted' or v_i.receipt_mode <> 'later' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice_id')
      || case when v_i.status <> 'posted' then jsonb_build_object('code', 'not_posted', 'status', v_i.status) else '{"code": "not_later"}'::jsonb end))::text;
  end if;
  v_rate := coalesce(v_i.exchange_rate, 1);

  with src as materialized (          -- the distributions that stand, expense by expense
    select s.id, s.amount_base as amount, case when private.can_access_branch(p_company_id, jl.branch_id) then jl.account_id end as acc
      from private.expense_distributions d join private.expense_distribution_sources s on s.company_id = d.company_id and s.distribution_id = d.id
      join public.journal_lines jl on jl.company_id = s.company_id and jl.id = s.journal_line_id
     where d.company_id = p_company_id and d.invoice_id = v_i.id and d.status = 'posted'),
  sh as materialized (select h.invoice_line_id as line_id, src.acc, sum(h.amount) as amount
    from src join private.expense_distribution_shares h on h.company_id = p_company_id and h.source_id = src.id group by 1, 2),
  cl as (select q.invoice_line_id as line_id, sum(q.goods_base + case when c.includes_expenses then q.expense_base else 0 end) as claimed, sum(case when c.includes_expenses then 0 else q.expense_base end) as moved
           from public.purchase_claims c join public.purchase_claim_lines q on q.company_id = c.company_id and q.claim_id = c.id
          where c.company_id = p_company_id and c.invoice_id = v_i.id and c.status <> 'cancelled' group by 1),
  sp as (select s.line_id, coalesce(sum(s.amount) filter (where s.source_type = 'purchase_claim'), 0) as given, coalesce(sum(s.amount) filter (where s.source_type = 'purchase_return'), 0) as credit
           from public.purchase_cost_spreads s where s.company_id = p_company_id and s.invoice_id = v_i.id group by 1),
  w as (select l.id, l.line_no, l.factor, l.item_id, l.unit_id, x.ordered_qty, x.received_qty, x.short_qty, x.open_qty, b.qty as back, x.open_qty + x.received_qty - b.qty as kept,
               private.round_money(l.net * v_rate) as goods, coalesce(l.allocated_extra_cost_base, 0) as extra, (select coalesce(sum(sh.amount), 0) from sh where sh.line_id = l.id) as shared,
               coalesce(sp.given, 0) - coalesce(cl.moved, 0) as from_lost, - coalesce(cl.claimed, 0) as claimed, coalesce(sp.credit, 0) as credit, k.goods_total + k.expense_total as total,
               k.goods_transit + k.expense_transit as on_the_way
          from public.purchase_invoice_lines l join public.purchase_line_receipts x on x.company_id = l.company_id and x.line_id = l.id
          join public.purchase_line_costs k on k.company_id = l.company_id and k.line_id = l.id left join cl on cl.line_id = l.id left join sp on sp.line_id = l.id
         cross join lateral (select coalesce(sum(r.base_qty), 0) as qty from public.purchase_return_lines r where r.company_id = p_company_id and r.original_line_id = l.id) b
         where l.company_id = p_company_id and l.invoice_id = v_i.id),
  z as (select w.*, w.total - w.goods - w.extra - w.shared - w.from_lost - w.claimed - w.credit as gone from w),
  f as (select sum(z.goods) as goods, sum(z.extra) as extra, sum(z.total) as kept, sum(z.on_the_way) as way, - sum(z.from_lost) as loss, - sum(z.credit) as credit, - sum(z.gone) as gone, - sum(z.claimed) as claimed from z),
  d as (select coalesce(sum(d.amount_base), 0) as amount, coalesce(sum(d.loss_amount), 0) as loss from private.expense_distributions d where d.company_id = p_company_id and d.invoice_id = v_i.id and d.status = 'posted'),
  c as (select coalesce(sum(c.open_base), 0) as open, coalesce(sum(c.amount_base), 0) as asked from public.purchase_claims c where c.company_id = p_company_id and c.invoice_id = v_i.id and c.status <> 'cancelled'),
  a as (select coalesce(sum(s.amount_base) filter (where s.outcome = 'accepted'), 0) as yes, coalesce(sum(s.amount_base) filter (where s.outcome = 'rejected'), 0) as no
          from public.purchase_claims c join public.purchase_claim_settlements s on s.company_id = c.company_id and s.claim_id = c.id
         where c.company_id = p_company_id and c.invoice_id = v_i.id and c.status <> 'cancelled' and s.status = 'posted')
  select jsonb_build_object(
    'invoice', jsonb_build_object('id', v_i.id, 'number', v_i.number, 'date', v_i.invoice_date, 'currency', v_i.currency, 'exchange_rate', v_i.exchange_rate, 'total', v_i.total, 'is_import', v_i.is_import,
      'incoterm', v_i.incoterm, 'branch_id', v_i.branch_id, 'supplier', (select jsonb_build_object('id', s.id, 'name', s.name) from public.suppliers s where s.company_id = p_company_id and s.id = v_i.supplier_id),
      'receipt_status', (select r.status from public.purchase_invoice_receipts r where r.company_id = p_company_id and r.invoice_id = v_i.id)),
    'kinds', (select coalesce(jsonb_agg(case when q.acc is null then '{"hidden": true}'::jsonb else jsonb_build_object('account_id', q.acc, 'code', n.code, 'name_ar', n.name_ar, 'name_en', n.name_en) end
        || jsonb_build_object('amount', q.amount, 'pct', case when f.goods > 0 then round(q.amount * 100 / f.goods, 2) end) order by n.code nulls last), '[]'::jsonb)
        from (select src.acc, sum(src.amount) as amount from src group by 1) q left join public.accounts n on n.company_id = p_company_id and n.id = q.acc),
    'lines', (select jsonb_agg(jsonb_build_object('line_id', z.id, 'line_no', z.line_no, 'item_id', z.item_id, 'code', it.code, 'name_ar', it.name_ar, 'name_en', it.name_en, 'unit', u.name_ar,
        'ordered', trim_scale(round(z.ordered_qty / z.factor, 6)), 'received', trim_scale(round(z.received_qty / z.factor, 6)), 'short', trim_scale(round(z.short_qty / z.factor, 6)),
        'open', trim_scale(round(z.open_qty / z.factor, 6)), 'returned', trim_scale(round(z.back / z.factor, 6)), 'kept', trim_scale(round(z.kept / z.factor, 6)), 'goods', z.goods, 'extra', z.extra,
        'shares', (select coalesce(jsonb_agg(case when sh.acc is null then '{"hidden": true}'::jsonb else jsonb_build_object('account_id', sh.acc) end || jsonb_build_object('amount', sh.amount) order by n.code nulls last), '[]'::jsonb)
                     from sh left join public.accounts n on n.company_id = p_company_id and n.id = sh.acc where sh.line_id = z.id and sh.amount <> 0),
        'from_lost', z.from_lost, 'claimed', z.claimed, 'credit', z.credit, 'left', z.gone, 'total', z.total, 'on_the_way', z.on_the_way,
        'unit_cost', case when z.kept > 0 then round(z.total * z.factor / z.kept, 4) end) order by z.line_no)
        from z join public.items it on it.company_id = p_company_id and it.id = z.item_id join public.units u on u.company_id = p_company_id and u.id = z.unit_id),
    'sums', jsonb_build_object('goods', f.goods, 'extra', f.extra, 'distributed', d.amount, 'all', f.goods + f.extra + d.amount, 'kept', f.kept, 'on_the_way', f.way, 'claims_open', c.open,
      'claims_accepted', a.yes, 'claims_refused', a.no, 'lost', a.no + d.loss + f.loss, 'credit', f.credit, 'returned', f.gone, 'cents', f.claimed - c.asked)) into v_out
    from f cross join d cross join c cross join a;
  return v_out;
end $$;
revoke execute on function public.report_import_costs(uuid, uuid) from public, anon;
grant execute on function public.report_import_costs(uuid, uuid) to authenticated;
