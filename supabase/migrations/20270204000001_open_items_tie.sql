-- YR-1: debts of one date and one due date are listed as paid in the order in which they are paid.
-- The fault: what a payment gives to an opening balance is no allocation, it stays on account, and the open-items rule applies it, the oldest debt first.
-- The plans of customer_receipt_post (20270113000014) and supplier_payment_post (20270128000001) order the debts by due date, date, a debt that is not an
-- invoice before an invoice, posting time, number, id; the open items ordered them by due date, date, id, and ids are random. So an opening and an invoice of
-- one date and one due date (or two such invoices) were a tie by chance: the plan had paid the opening and the list showed the invoice as paid, and the next
-- payment then allocated nothing to the invoice, which stayed open on its own page although the party owed nothing.
-- The rule: the order of the plans, whole, in private.customer_open_items and private.supplier_open_items: in the running sum that applies what is on account
-- and in the order of the rows. The plans do not change. No signature, right, table or row changes, and not what a party owes:
-- only which of two tied debts is the paid one. Where neither has a due date (a party without terms) that also settles the aging, which was by chance: an
-- opening without a due date is never overdue, an invoice without one is overdue from its own date.
-- Each body is its latest earlier body; what is added stands between /*YR1>*/ and /*<YR1*/ (scripts/__tests__/open-items-tie-bodies.test.mjs).
-- Existing allocations are left as they are: docs/ops/apply-open-items-tie.md finds the documents an earlier tie left open.
set local lock_timeout = '5s';

-- ================================================================ private.customer_open_items (latest earlier body: 20270113000018_sales_ar_aging_perf.sql)
create or replace function private.customer_open_items(p_company uuid, p_customer uuid default null, p_branches uuid[] default null)
returns table (customer_id uuid, kind text, doc_id uuid, doc_date date, due_date date, branch_id uuid, amount numeric, owed numeric)
language plpgsql stable security definer set search_path = ''
as $fn$
declare
  v_nl text;
  v_head text;
begin
  -- Executed dynamically on purpose: the statement is planned with the ACTUAL arguments, and its first part (cust, inv, led) is written per
  -- path (S6). Both parts end in the same rule (src .. the final select), so the two paths give the same rows for a customer.
  if p_customer is null then
    -- S6 fallback (decision A2): the company-wide pass is planned without nested loops; the previous value is restored after the statement
    v_nl := current_setting('enable_nestloop');
    perform set_config('enable_nestloop', 'off', true);
    -- the company: one pass; every allocation is JOINED to its document on the document's key (no IN over a CTE, no join between CTEs).
    -- KEEP IN STEP with the one-customer head below (same rows per customer); guarded by tests.test_agp_05_heads_in_step.
    v_head := $h$
  with cust as not materialized (   -- S6: inlined, so customers is joined as a base table on its key
    select c.id, c.currency, c.payment_terms_days
      from public.customers c
     where c.company_id = $1),
  -- S6: the receipt allocations of the open invoices in scope, JOINED to the invoices on their key (was: document_id in (select ... from inv))
  al as not materialized (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
      join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
     where a.company_id = $1 and a.document_type = 'sales_invoice' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and i.status = 'posted' and i.balance_due > 0 and ($3 is null or i.branch_id = any ($3))
     group by a.document_id),
  -- S6: each open invoice carries what is allocated to it (alloc), so no later step joins back to the allocations
  inv as (
    select i.customer_id as cid, i.id, i.branch_id, i.invoice_date,
           coalesce(i.due_date, i.invoice_date + c.payment_terms_days) as due,
           greatest(i.balance_due - coalesce(al.amt, 0), 0) as open_amt, coalesce(al.amt, 0) as alloc/*YR1>*/, i.posted_at as pa, i.number as num/*<YR1*/
      from public.sales_invoices i
      join cust c on c.id = i.customer_id
      left join al on al.document_id = i.id
     where i.company_id = $1 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3))),
  -- N6: the named settlements of a non-invoice debit (receipt allocations of document_type 'customer_debit', document_id = the debit's journal
  -- line), of posted vouchers in scope, counted only while that debit is live (its entry posted): a settlement of a debit whose entry was later
  -- reversed is again a credit on account. S6: JOINED to journal_lines on its key (was: document_id in (select ... from led where dr > 0)); the
  -- line's remaining conditions (posted entry, source, branch, dr > 0) come from the led row it is joined to below.
  ald as not materialized (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
      join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
     where a.company_id = $1 and a.document_type = 'customer_debit' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and l.party_type = 'customer' and l.debit > 0
     group by a.document_id),
  led as (
    select x.id, x.cid, x.entry_date, x.branch_id, x.dr, x.cr_amt, x.op, x.op_due, x.terms,
           case when x.dr > 0 then x.named else 0 end as named      -- S6: ald's "dr > 0"
      from (
        select l.id, l.party_id as cid, l.entry_date, l.branch_id, c.payment_terms_days as terms,   -- S6: the terms travel with the line
               case when c.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
               case when c.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr_amt,
               -- N5: a customer opening line and its due date. S6: a left join on the opening lines' primary key (at most one row), not a scalar
               -- subquery: the subquery was never run for other lines but was costed for every line, and that inflated estimate pushed the
               -- statement over jit_inline_above_cost (about 1.5 s of JIT compilation at 4,000 customers)
               e.source_type = 'customer_opening' as op,
               ol.due_date as op_due,
               coalesce(ad.amt, 0) as named
          from public.journal_lines l
          join cust c on c.id = l.party_id
          join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
          left join public.customer_opening_lines ol on e.source_type = 'customer_opening' and ol.company_id = l.company_id
                                                     and ol.opening_id = e.source_id and ol.line_no = l.line_no
          left join ald ad on ad.document_id = l.id
         where l.company_id = $1 and l.party_type = 'customer'
           and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
           and ($3 is null or l.branch_id = any ($3))) x)$h$;
  else
    -- S6: ONE customer (check_credit, customer_receipt_post, report_ar_aging customer_id): the plan is driven by the customer's rows.
    -- KEEP IN STEP with the company head above (same rows per customer); guarded by tests.test_agp_05_heads_in_step.
    -- (journal_lines_party_idx, sales_invoices_open_idx) whatever the statistics say of the other tables: every lookup is keyed, as a lateral
    -- aggregate per invoice, a lateral (offset 0, so it is not flattened) per line for its entry, and scalar subqueries per allocation / line
    v_head := $h$
  with cust as not materialized (
    select c.id, c.currency, c.payment_terms_days
      from public.customers c
     where c.company_id = $1 and c.id = $2),
  -- the invoice's receipt allocations (posted vouchers in scope) = the company pass's al for this invoice
  inv as (
    select i.customer_id as cid, i.id, i.branch_id, i.invoice_date,
           coalesce(i.due_date, i.invoice_date + c.payment_terms_days) as due,
           greatest(i.balance_due - al.amt, 0) as open_amt, al.amt as alloc/*YR1>*/, i.posted_at as pa, i.number as num/*<YR1*/
      from public.sales_invoices i
      join cust c on c.id = i.customer_id
      cross join lateral (
        select coalesce(sum(a.amount), 0) as amt
          from public.voucher_allocations a
         where a.company_id = i.company_id and a.document_type = 'sales_invoice' and a.document_id = i.id
           and (select v.status = 'posted' and ($3 is null or v.branch_id = any ($3))
                  from public.vouchers v where v.company_id = a.company_id and v.id = a.voucher_id)) al
     where i.company_id = $1 and i.customer_id = $2 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3))),
  led as (
    select x.id, x.cid, x.entry_date, x.branch_id, x.dr, x.cr_amt, x.op, x.op_due, x.terms,
           case when x.dr > 0 then x.named else 0 end as named
      from (
        select l.id, l.party_id as cid, l.entry_date, l.branch_id, c.payment_terms_days as terms,
               case when c.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
               case when c.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr_amt,
               e.source_type = 'customer_opening' as op,                                      -- N5
               case when e.source_type = 'customer_opening'
                    then (select ol.due_date from public.customer_opening_lines ol
                           where ol.company_id = l.company_id and ol.opening_id = e.source_id and ol.line_no = l.line_no) end as op_due,
               -- N6: the debit's named settlements (posted vouchers in scope) = the company pass's ald for this line
               case when l.debit > 0
                    then (select coalesce(sum(a.amount), 0) from public.voucher_allocations a
                           where a.company_id = l.company_id and a.document_type = 'customer_debit' and a.document_id = l.id
                             and (select v.status = 'posted' and ($3 is null or v.branch_id = any ($3))
                                    from public.vouchers v where v.company_id = a.company_id and v.id = a.voucher_id))
                    else 0 end as named
          from public.journal_lines l
          join cust c on c.id = l.party_id
          cross join lateral (select e.status, e.source_type, e.source_id from public.journal_entries e
                               where e.company_id = l.company_id and e.id = l.entry_id offset 0) e
         where l.company_id = $1 and l.party_type = 'customer' and l.party_id = $2
           and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
           and ($3 is null or l.branch_id = any ($3))) x)$h$;
  end if;
  return query execute v_head || $q$,
  -- S6: every row that bears on a customer, in ONE set: the items (an open invoice; a debit line) with base = what credits on account may still
  -- take (an invoice: its open amount; a debit, N6: its amount less its named settlements) and amt = the item's amount in the result, and du = the
  -- row's share of U (a credit line: its amount; an invoice: minus what is allocated to it; a debit: minus its named settlements).
  -- U = greatest(sum(du), 0) per customer = the old cru (credits - allocated to invoices - named on debits).
  src as not materialized (
    select x.cid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id, x.open_amt as amt, x.open_amt as base, -x.alloc as du/*YR1>*/, x.pa, x.num/*<YR1*/
      from inv x
    union all
    select y.cid, 'debit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end, y.entry_date + y.terms),   -- N5: an opening line's own due date, else O38
           y.branch_id, y.dr, greatest(y.dr - y.named, 0), y.cr_amt - y.named/*YR1>*/, null::timestamptz, null::text/*<YR1*/
      from led y),
  -- U per customer, and the items' base taken before each item in the oldest-first order (due, date, id). Both windows over ONE sort: a row
  -- without base (a credit line, a settled debit) adds 0 to the running sum, so the result is the old window over the items alone.
  w as (
    select s.cid, s.kind, s.id, s.dt, s.due, s.branch_id, s.amt, s.base,/*YR1>*/ s.pa, s.num,/*<YR1*/
           greatest(sum(s.du) over (partition by s.cid), 0) as u,
           coalesce(sum(s.base) over (partition by s.cid order by s.due nulls last, s.dt,/*YR1>*/ (s.kind = 'invoice'), s.pa, s.num collate "C",/*<YR1*/ s.id
                                     rows between unbounded preceding and 1 preceding), 0) as before
      from src s),
  -- the named settlements first (in base), then U oldest first down the items (N6: over base)
  ow as not materialized (
    select t.cid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt, t.base, greatest(t.base - greatest(t.u - t.before, 0), 0) as owed/*YR1>*/, t.pa, t.num/*<YR1*/
      from w t
     where t.base > 0),
  -- S6: U and what the items absorbed of it, per customer, by ONE group by (was: cust x ledc x alc x alcd, then cru x ab)
  cr as not materialized (
    select t.cid, max(t.u) as u,
           coalesce(sum(t.base - greatest(t.base - greatest(t.u - t.before, 0), 0)) filter (where t.base > 0), 0) as absorbed
      from w t
     group by t.cid)
  select z.cid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.cid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed/*YR1>*/, o.pa, o.num/*<YR1*/ from ow o
          union all
          select r.cid, 'credit'::text, null::uuid, null::date, null::date, null::uuid, r.u, r.u - r.absorbed/*YR1>*/, null::timestamptz, null::text/*<YR1*/
            from cr r
           where r.u - r.absorbed > 0) z
   order by z.cid, (z.kind = 'credit'), z.due nulls last, z.dt,/*YR1>*/ (z.kind = 'invoice'), z.pa, z.num collate "C",/*<YR1*/ z.id
  $q$ using p_company, p_customer, p_branches;
  if p_customer is null then
    perform set_config('enable_nestloop', v_nl, true);   -- S6 fallback: restored
  end if;
end
$fn$;
revoke execute on function private.customer_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;

-- ================================================================ private.supplier_open_items (latest earlier body: 20270121000002_pur_invoice_due_date.sql)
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
    select x.id, x.sid, x.entry_date, x.branch_id, x.dr, x.cr, x.op, x.op_due, x.terms,
           case when x.cr > 0 then x.named + x.paired else 0 end as taken
      from (
        select l.id, l.party_id as sid, l.entry_date, l.branch_id, s.payment_terms_days as terms,
               case when s.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
               case when s.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr,
               e.source_type = 'supplier_opening' as op,
               ol.due_date as op_due,
               coalesce(an.amt, 0) as named,
               coalesce(ar.amt, 0) as paired
          from public.journal_lines l
          join sup s on s.id = l.party_id
          join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
          left join public.supplier_opening_lines ol on e.source_type = 'supplier_opening' and ol.company_id = l.company_id
                                                     and ol.opening_id = e.source_id and ol.line_no = l.line_no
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
           coalesce(case when y.op then y.op_due end, y.entry_date + y.terms),
           y.branch_id, y.cr, greatest(y.cr - y.taken, 0), y.dr - y.taken/*YR1>*/, null::timestamptz, null::text/*<YR1*/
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
revoke execute on function private.supplier_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;
