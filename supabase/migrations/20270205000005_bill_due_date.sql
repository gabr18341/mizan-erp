-- T013 PR 4b, file 5: a supplier's bill in the list of what he is owed: due on its own day, and among the debts of one day and one due date by its posting time and its number. It is not
-- an invoice: it stands before one. Without a bill every row is what it was: safe alone.
set local lock_timeout = '5s';

-- ================================================================ private.supplier_open_items (latest earlier body: 20270204000001_open_items_tie.sql)
create or replace function private.supplier_open_items(p_company uuid, p_supplier uuid default null, p_branches uuid[] default null)
returns table (supplier_id uuid, kind text, doc_id uuid, doc_date date, due_date date, branch_id uuid, amount numeric, owed numeric)
language plpgsql stable security definer set search_path = ''
as $fn$
declare
  v_nl text;
  v_one text := case when p_supplier is null then '' else ' and %s = $2' end;
begin
  -- Executed dynamically on purpose (the customer side's S6 lesson): planned with the ACTUAL arguments, a call for one supplier is driven by
  -- that supplier's rows (purchase_invoices_supplier_idx, journal_lines_party_idx); the company pass is planned without nested loops.
  if p_supplier is null then
    v_nl := current_setting('enable_nestloop');
    perform set_config('enable_nestloop', 'off', true);
  end if;
  return query execute $q$
  with sup as not materialized (
    select s.id, s.currency, s.payment_terms_days
      from public.suppliers s
     where s.company_id = $1 $q$ || format(v_one, 's.id') || $q$),
  -- the payment allocations of the open invoices in scope, joined to the invoices on their key
  al as not materialized (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
      join public.purchase_invoices i on i.company_id = a.company_id and i.id = a.document_id
     where a.company_id = $1 and a.document_type = 'purchase_invoice' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and i.status = 'posted' and i.balance_due > 0 and ($3 is null or i.branch_id = any ($3)) $q$ || format(v_one, 'i.supplier_id') || $q$
     group by a.document_id),
  inv as (
    -- M2: the stored due date, else what it was before M2 (invoice_date + the supplier's terms; null without terms): the sales mirror (D)
    select i.supplier_id as sid, i.id, i.branch_id, i.invoice_date, coalesce(i.due_date, i.invoice_date + s.payment_terms_days) as due,
           greatest(i.balance_due - coalesce(al.amt, 0), 0) as open_amt, coalesce(al.amt, 0) as alloc/*YR1>*/, i.posted_at as pa, i.number as num/*<YR1*/
      from public.purchase_invoices i
      join sup s on s.id = i.supplier_id
      left join al on al.document_id = i.id
     where i.company_id = $1 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3)) $q$ || format(v_one, 'i.supplier_id') || $q$),
  -- the payments naming a credit line (document_type 'supplier_credit', document_id = the line), posted vouchers in scope
  aln as not materialized (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
      join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
     where a.company_id = $1 and a.document_type = 'supplier_credit' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and l.party_type = 'supplier' and l.credit > 0 $q$ || format(v_one, 'l.party_id') || $q$
     group by a.document_id),
  -- what each posted supplier RECEIPT allocated to purchase returns, keyed by the receipt's journal entry
  alr as not materialized (
    select v.journal_entry_id as entry_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
     where a.company_id = $1 and a.document_type = 'purchase_return' and v.status = 'posted' and v.type = 'receipt'
       and ($3 is null or v.branch_id = any ($3)) $q$ || format(v_one, 'v.party_id') || $q$
     group by v.journal_entry_id),
  led as (
    select x.id, x.sid, x.entry_date, x.branch_id, x.dr, x.cr, x.op, x.op_due, x.terms,/*T13-4b>*/ x.b_due, x.pa, x.num,/*<T13-4b*/
           case when x.cr > 0 then x.named + x.paired else 0 end as taken
      from (
        select l.id, l.party_id as sid, l.entry_date, l.branch_id, s.payment_terms_days as terms,
               case when s.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
               case when s.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr,
               e.source_type = 'supplier_opening' as op,
               ol.due_date as op_due,/*T13-4b>*/ pe.due_date as b_due, pe.created_at as pa, pe.number as num,      -- a supplier's bill: its own/*<T13-4b*/
               coalesce(an.amt, 0) as named,
               coalesce(ar.amt, 0) as paired
          from public.journal_lines l
          join sup s on s.id = l.party_id
          join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
          left join public.supplier_opening_lines ol on e.source_type = 'supplier_opening' and ol.company_id = l.company_id
                                                     and ol.opening_id = e.source_id and ol.line_no = l.line_no
/*T13-4b>*/          left join public.purchase_expenses pe on e.source_type = 'purchase_expense' and pe.company_id = l.company_id and pe.id = e.source_id
/*<T13-4b*/
          left join aln an on an.document_id = l.id
          left join alr ar on ar.entry_id = l.entry_id
         where l.company_id = $1 and l.party_type = 'supplier' $q$ || format(v_one, 'l.party_id') || $q$
           and e.status = 'posted' and e.source_type not in ('reversal', 'purchase_invoice')
           and ($3 is null or l.branch_id = any ($3))) x),
  -- every row that bears on a supplier: items with base (what debits on account may still take) and du (the row's share of U)
  src as not materialized (
    select x.sid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id, x.open_amt as amt, x.open_amt as base, -x.alloc as du/*YR1>*/, x.pa, x.num/*<YR1*/
      from inv x
    union all
    select y.sid, 'credit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end,/*T13-4b>*/ y.b_due,/*<T13-4b*/ y.entry_date + y.terms),
           y.branch_id, y.cr, greatest(y.cr - y.taken, 0), y.dr - y.taken/*YR1>*/, /*T13-4b was "null::timestamptz, null::text"*/y.pa, y.num/*<T13-4b*//*<YR1*/
      from led y),
  w as (
    select s.sid, s.kind, s.id, s.dt, s.due, s.branch_id, s.amt, s.base,/*YR1>*/ s.pa, s.num,/*<YR1*/
           greatest(sum(s.du) over (partition by s.sid), 0) as u,
           coalesce(sum(s.base) over (partition by s.sid order by s.due nulls last, s.dt,/*YR1>*/ (s.kind = 'invoice'), s.pa, s.num collate "C",/*<YR1*/ s.id
                                     rows between unbounded preceding and 1 preceding), 0) as before
      from src s),
  ow as not materialized (
    select t.sid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt, t.base, greatest(t.base - greatest(t.u - t.before, 0), 0) as owed/*YR1>*/, t.pa, t.num/*<YR1*/
      from w t
     where t.base > 0),
  cr as not materialized (
    select t.sid, max(t.u) as u,
           coalesce(sum(t.base - greatest(t.base - greatest(t.u - t.before, 0), 0)) filter (where t.base > 0), 0) as absorbed
      from w t
     group by t.sid)
  select z.sid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.sid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed/*YR1>*/, o.pa, o.num/*<YR1*/ from ow o
          union all
          select r.sid, 'advance'::text, null::uuid, null::date, null::date, null::uuid, r.u, r.u - r.absorbed/*YR1>*/, null::timestamptz, null::text/*<YR1*/
            from cr r
           where r.u - r.absorbed > 0) z
   order by z.sid, (z.kind = 'advance'), z.due nulls last, z.dt,/*YR1>*/ (z.kind = 'invoice'), z.pa, z.num collate "C",/*<YR1*/ z.id
  $q$ using p_company, p_supplier, p_branches;
  if p_supplier is null then
    perform set_config('enable_nestloop', v_nl, true);
  end if;
end
$fn$;
