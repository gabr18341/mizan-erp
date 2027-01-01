-- T013 PR 4b, file 8: the amount of a supplier's bill as a taxable purchase in the tax report; its tax the report already reads from the ledger. Without a bill nothing changes: safe alone.
set local lock_timeout = '5s';

-- ================================================================ public.report_tax (latest earlier body: 20270202000004_later_returns.sql)
create or replace function public.report_tax(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
  v_omit boolean;   -- CC
  v_sup jsonb;      -- M1
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tax');

  with tx as (
    select a.id as account_id, 'output'::text as kind from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_output'
    union
    select m.account_id, 'output' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_output'
    union
    select t.account_out, 'output' from public.taxes t
     where t.company_id = p_company_id and t.account_out is not null
    union
    select a.id, 'input' from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_input'
    union
    select m.account_id, 'input' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_input'
    union
    select t.account_in, 'input' from public.taxes t
     where t.company_id = p_company_id and t.account_in is not null),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from tx x), null, false, false)),
  r as (
    select x.kind, a.id, a.code, a.name_ar, a.name_en, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.kind = 'output' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as net
      from tx x
      join public.accounts a on a.company_id = p_company_id and a.id = x.account_id
      left join led l on l.a_id = x.account_id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en, 'kind', r.kind,
               'debit', r.dr, 'credit', r.cr, 'net', r.net) order by (r.kind = 'input'), r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'output', coalesce(sum(r.net) filter (where r.kind = 'output'), 0),
               'input', coalesce(sum(r.net) filter (where r.kind = 'input'), 0),
               'net_payable', coalesce(sum(r.net) filter (where r.kind = 'output'), 0)
                              - coalesce(sum(r.net) filter (where r.kind = 'input'), 0)))
    into v_res from r;
  -- CC (R20 rule 5, ruling R24): the tax of a stock purchase is a fixed share of its cost, and a filing from a silently incomplete
  -- tax report is worse than none: when private.report_ledger would leave out a line of a restricted entry (the rows' accounts are
  -- the accounts it scans), the report is refused for a caller without inventory.cost.view.
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to,
              array(select (x ->> 'account_id')::uuid from jsonb_array_elements(v_res -> 'rows') x), null, false);
  if v_omit then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  -- M1 (decision C): the taxable value of the window per side and tax kind, in SDG. ev = one row per document and entry that counts in the
  -- window (sgn +1 the posting entry, -1 a cancellation or a return), dated by its entry like the ledger the rows come from.
  with ev as (
    select 'sales'::text as side, 'si'::text as src, i.id as doc, i.exchange_rate as rate, x.sgn
      from public.sales_invoices i
      cross join lateral (values (i.journal_entry_id, 1), (i.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = i.company_id and e.id = x.eid
     where i.company_id = p_company_id and i.branch_id = any (v_a.o_branches) and i.status in ('posted', 'cancelled')
       and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'sales', 'sr', r.id, r.exchange_rate, -1
      from public.sales_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.journal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'purchases', 'pi', i.id, coalesce(i.exchange_rate, 1), x.sgn
      from public.purchase_invoices i
      cross join lateral (values (i.journal_entry_id, 1), (i.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = i.company_id and e.id = x.eid
     where i.company_id = p_company_id and i.branch_id = any (v_a.o_branches) and i.status in ('posted', 'cancelled')
       and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'purchases', 'pr', r.id, r.exchange_rate, -1
      from public.purchase_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.journal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to/*T13-3>*/
    union all       -- the credit note of an accepted claim, cancelled: it counts back on the day of its reversal, and the month it was in does not move
    select 'purchases', 'pr', r.id, r.exchange_rate, 1
      from public.purchase_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.reversal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to/*<T13-3*/),
  -- the taxed lines of those documents: (doc, src, net, frozen rate, tax); a credit note is one line, its subtotal under its own tax (it
  -- freezes no rate: a credit note that carried tax counts as taxed above 0, else the tax's rate today, which is 0 for every non-standard kind)
  ln as (
    select 'si'::text as src, l.invoice_id as doc, l.net, l.tax_rate, l.tax_id from public.sales_invoice_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.invoice_id in (select v.doc from ev v where v.src = 'si')
    union all
    select 'sr', l.return_id, l.net, l.tax_rate, l.tax_id from public.sales_return_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.return_id in (select v.doc from ev v where v.src = 'sr')
    union all
    select 'pi', l.invoice_id, l.net, l.tax_rate, l.tax_id from public.purchase_invoice_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.invoice_id in (select v.doc from ev v where v.src = 'pi')
    union all
    select 'pr', l.return_id, l.net, l.tax_rate, l.tax_id from public.purchase_return_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.return_id in (select v.doc from ev v where v.src = 'pr')
    union all
    select 'pr', r.id, r.subtotal, case when r.tax_total > 0 then 1 else t.rate end, r.tax_id
      from public.purchase_returns r join public.taxes t on t.company_id = r.company_id and t.id = r.tax_id
     where r.company_id = p_company_id and r.kind = 'price_credit' and r.id in (select v.doc from ev v where v.src = 'pr')/*T13-3>*/
    union all       -- an accepted claim: each of its lines, by what of it this settlement took, under the tax and the frozen rate of its invoice line
    select 'pr', r.id, (y ->> 'net')::numeric, il.tax_rate, il.tax_id
      from public.purchase_returns r
      join public.purchase_claim_settlements s on s.company_id = r.company_id and s.id = r.claim_settlement_id
     cross join lateral jsonb_array_elements(s.line_shares) y
      join public.purchase_claim_lines cl on cl.company_id = r.company_id and cl.id = (y ->> 'claim_line_id')::uuid
      join public.purchase_invoice_lines il on il.company_id = cl.company_id and il.id = cl.invoice_line_id
     where r.company_id = p_company_id and r.kind = 'claim_credit' and il.tax_id is not null and r.id in (select v.doc from ev v where v.src = 'pr')/*<T13-3*/),
  -- per document and kind: round_money(sum(net) x rate); a line taxed above 0 is always standard
  fig as (
    select v.side, case when l.tax_rate > 0 then 'standard' else t.kind end as kind,
           v.sgn * private.round_money(sum(l.net) * v.rate) as amt
      from ev v
      join ln l on l.src = v.src and l.doc = v.doc
      join public.taxes t on t.company_id = p_company_id and t.id = l.tax_id
     group by v.side, v.src, v.doc, v.sgn, v.rate, case when l.tax_rate > 0 then 'standard' else t.kind end/*T13-4b>*/
    union all       -- a supplier's bill with tax: its amount without it, on the day of its entry, and back on the day of its cancel's
    select 'purchases', 'standard', x.sgn * b.amount_base
      from public.purchase_expenses b
     cross join lateral (values (b.journal_entry_id, 1), (b.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = b.company_id and e.id = x.eid
     where b.company_id = p_company_id and b.branch_id = any (v_a.o_branches) and b.tax_base > 0 and e.entry_date between v_a.o_from and v_a.o_to/*<T13-4b*/)
  select jsonb_build_object(
           'sales', jsonb_build_object(
               'standard', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'standard'), 0),
               'zero', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'zero'), 0),
               'exempt', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'exempt'), 0)),
           'purchases', case when private.has_permission(p_company_id, 'inventory.cost.view') then jsonb_build_object(
               'standard', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'standard'), 0),
               'zero', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'zero'), 0),
               'exempt', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'exempt'), 0)) end)
    into v_sup from fig f;
  return v_res || jsonb_build_object('supplies', v_sup);
end $$;
