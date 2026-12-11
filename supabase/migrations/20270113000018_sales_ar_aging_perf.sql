-- T004 follow-ups Task 4 (S6): the AR aging without nested loops over materialized CTEs; the owner dashboard reads the totals only.
--
-- Cause (diagnosed on the local harness, plans in .superpowers/sdd/plan/task-4-report.md): the company-wide statement of
-- private.customer_open_items referenced its CTEs cust, inv and led several times, so PostgreSQL materialized them, and filtered the
-- allocations with semi-joins against them (a.document_id in (select x.id from inv x), a.document_id in (select y.id from led y where y.dr > 0))
-- and joined CTE to CTE (cru: cust x ledc x alc x alcd; ow: itm x cru; itm: led x cust). A CTE scan has no index: when the row estimates are off
-- (statistics stale or bloated, the CI order after rolled-back bundles) the planner puts a CTE scan on the inner side of a nested loop, which costs
-- O(allocations x open items) and O(customers x customers). The dashboard also called the full report and threw the rows away.
--
-- Decisions:
--  A. customer_open_items keeps its signature, columns, rule (N5 opening due dates, N6 named settlements, credits on account oldest first) and
--     result, row for row. Only the statement's SHAPE changes (S6):
--     - no IN (select ... from <cte>): al joins voucher_allocations to public.sales_invoices on (company_id, id) with status = 'posted' and
--       balance_due > 0 and the invoice's branch filter; ald joins voucher_allocations to public.journal_lines on (company_id, id) with
--       party_type = 'customer' and debit > 0 (the line's other conditions, posted entry, source, branch and the currency rule of dr, come from
--       the led row it is joined to);
--     - every CTE used once is `not materialized` (al, ald, src, ow, cr; inv and led are read once too, by src, so PostgreSQL inlines them);
--       cust, read twice (inv, led), is `not materialized` too, so customers is a base
--       table with its unique key (company_id, id) wherever it is joined, and it is only ever joined on c.id = <customer key>;
--     - no CTE is joined to another: w, the only one read twice (ow, cr), is only scanned and grouped; inv and led each carry what the
--       rest needs (inv: the allocated amount; led: the payment terms and the named settlements of each debit), so the credits on account
--       per customer (U), the running sum oldest first and what the items absorbed are two windows over ONE sort and one group by, not
--       joins between CTEs;
--     - a call for ONE customer (check_credit, customer_receipt_post, report_ar_aging customer_id) has its own first part (cust, inv, led):
--       its rows are read by journal_lines_party_idx and sales_invoices_open_idx, and every other lookup is keyed (a lateral aggregate of
--       the invoice's allocations, a lateral with offset 0 for the line's entry, scalar subqueries for the debit's named settlements and the
--       voucher of an allocation), so no estimate can turn it into a scan of the company's allocations, vouchers or entries. The same
--       conditions as the company pass, so the same rows. Measured: with the statistics of the CI order the earlier body took 2.6 s for one
--       customer at 4,000 customers, a first draft of this rewrite (joins as in the company pass) 28 s; this form a few ms.
--  A2. FALLBACK USED: inside the company-wide branch only (p_customer is null), `set_config('enable_nestloop', 'off', true)` before the execute,
--     and the previous value restored after it (an error inside rolls the setting back with the (sub)transaction). The rewrite alone was not
--     enough: with the statistics of the CI order (journal_entries, sales_invoices, vouchers, voucher_allocations estimated at 1 row while they
--     hold thousands), the planner still nested-looped an aggregate (al) under the open invoices and scanned sales_invoices_open_idx with a
--     join filter inside it, cubic in the invoices (task-4-report.md, "post-rewrite plan"). The company-wide pass joins big sets to big sets
--     only, where hash and merge joins are the right plans whatever the estimates. A call for one customer keeps nested loops (its indexes).
--     No new index: no plan of either path scans journal_lines by party where an index on (company_id, party_id, entry_id) would help (the company
--     pass reads every customer line once; the one-customer pass already uses journal_lines_party_idx), so journal_lines_customer_party_idx
--     was not added.
--  A3. The N5 due date of a customer opening line is read by a left join on customer_opening_lines' primary key (company_id, opening_id,
--     line_no) instead of a scalar subquery per line: same value (at most one row matches), but the subquery was costed for every customer
--     line, which put the company-wide statement above jit_inline_above_cost and cost about 1.5 s of JIT compilation per call at 4,000
--     customers (the "JIT" section of the plan in the report).
--  B. report_ar_aging gains the filter key totals_only (boolean, default false; null = absent). When true the result has the same as_of,
--     branch_scoped and totals, rows = [] and truncated = false, and no row is built. It is valid with branch_ids; with customer_id it is
--     VALIDATION_FAILED {field:'totals_only', code:'invalid'} (as is a value that is not a boolean). Unknown keys stay unknown_key. The
--     per-customer aggregation now groups the open items by customer BEFORE joining the customers (one hash join of two customer-sized sets).
--  C. report_owner_dashboard's receivables block calls report_ar_aging(p_company_id, v_sub || '{"totals_only":true}'); nothing else changes.
--  D. No signature changes (scripts/rpc-signatures.json unchanged); grants and revokes as before.
--
-- Redefines:
--   private.customer_open_items(uuid, uuid, uuid[])   latest earlier body: 20270113000014_sales_receipt_named_debits.sql
--   public.report_ar_aging(uuid, jsonb)               latest earlier body: 20270113000014_sales_receipt_named_debits.sql
--   public.report_owner_dashboard(uuid, jsonb)        latest earlier body: 20270112000007_sales_reports_dashboard.sql (receivables block only)
-- Changes are marked "S6" in the bodies.

-- ================================================================ private.customer_open_items (latest earlier body: 20270113000014) (A)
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
           greatest(i.balance_due - coalesce(al.amt, 0), 0) as open_amt, coalesce(al.amt, 0) as alloc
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
           greatest(i.balance_due - al.amt, 0) as open_amt, al.amt as alloc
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
    select x.cid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id, x.open_amt as amt, x.open_amt as base, -x.alloc as du
      from inv x
    union all
    select y.cid, 'debit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end, y.entry_date + y.terms),   -- N5: an opening line's own due date, else O38
           y.branch_id, y.dr, greatest(y.dr - y.named, 0), y.cr_amt - y.named
      from led y),
  -- U per customer, and the items' base taken before each item in the oldest-first order (due, date, id). Both windows over ONE sort: a row
  -- without base (a credit line, a settled debit) adds 0 to the running sum, so the result is the old window over the items alone.
  w as (
    select s.cid, s.kind, s.id, s.dt, s.due, s.branch_id, s.amt, s.base,
           greatest(sum(s.du) over (partition by s.cid), 0) as u,
           coalesce(sum(s.base) over (partition by s.cid order by s.due nulls last, s.dt, s.id
                                     rows between unbounded preceding and 1 preceding), 0) as before
      from src s),
  -- the named settlements first (in base), then U oldest first down the items (N6: over base)
  ow as not materialized (
    select t.cid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt, t.base, greatest(t.base - greatest(t.u - t.before, 0), 0) as owed
      from w t
     where t.base > 0),
  -- S6: U and what the items absorbed of it, per customer, by ONE group by (was: cust x ledc x alc x alcd, then cru x ab)
  cr as not materialized (
    select t.cid, max(t.u) as u,
           coalesce(sum(t.base - greatest(t.base - greatest(t.u - t.before, 0), 0)) filter (where t.base > 0), 0) as absorbed
      from w t
     group by t.cid)
  select z.cid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.cid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed from ow o
          union all
          select r.cid, 'credit'::text, null::uuid, null::date, null::date, null::uuid, r.u, r.u - r.absorbed
            from cr r
           where r.u - r.absorbed > 0) z
   order by z.cid, (z.kind = 'credit'), z.due nulls last, z.dt, z.id
  $q$ using p_company, p_customer, p_branches;
  if p_customer is null then
    perform set_config('enable_nestloop', v_nl, true);   -- S6 fallback: restored
  end if;
end
$fn$;
revoke execute on function private.customer_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;

-- ================================================================ report_ar_aging (latest earlier body: 20270113000014) (B)
create or replace function public.report_ar_aging(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzaging$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_cust uuid;
  v_limit int := 1000;
  v_scope uuid[];
  v_nall int;
  v_today date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
  v_tot boolean := false;   -- S6: totals_only
begin
  v_member := private.authorize(p_company_id, 'sales.customers.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k not in ('branch_ids', 'customer_id', 'limit', 'totals_only') then   -- S6: + totals_only
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'customer_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'customer_id') <> 'string' or (v_f ->> 'customer_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
    else
      v_cust := (v_f ->> 'customer_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
       or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 5000 then
      v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  -- S6: totals_only (boolean; null = absent): the totals without the rows (the dashboard's call). A customer's items need rows: refused with customer_id.
  if coalesce(jsonb_typeof(v_f -> 'totals_only'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'totals_only') <> 'boolean'
       or ((v_f -> 'totals_only') = 'true'::jsonb and coalesce(jsonb_typeof(v_f -> 'customer_id'), 'null') <> 'null') then
      v_errors := v_errors || jsonb_build_object('field', 'totals_only', 'code', 'invalid');
    else
      v_tot := (v_f -> 'totals_only') = 'true'::jsonb;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  -- the caller's branches of this company, then the requested ones inside them (the accounting reports' rule)
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;

  -- ONE pass over the open items of every customer (private.customer_open_items, the rule check_credit reads too); null = every branch
  with cust as (
    select c.id, c.code, c.name, c.currency
      from public.customers c
     where c.company_id = p_company_id and (v_cust is null or c.id = v_cust)
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope)))),
  it as (
    select o.customer_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.branch_id, o.amount, o.owed,
           -- O38: a non-invoice debit without a due date (null payment terms) is never overdue, as check_credit says
           case when o.kind = 'debit' and o.due_date is null then 0 else v_today - coalesce(o.due_date, o.doc_date) end as dpd
      from private.customer_open_items(p_company_id, v_cust, case when cardinality(v_scope) = v_nall then null else v_scope end) o),
  -- S6: the items are summed per customer FIRST, then joined to the customers (two customer-sized sets, one hash join; was: customers x items)
  itc as not materialized (
    select t.customer_id,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd > 90), 0) as b4,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit'), 0) as owed,
           coalesce(sum(t.owed) filter (where t.kind = 'credit'), 0) as credit
      from it t
     group by t.customer_id),
  agg as (
    select cu.id, cu.code, cu.name, cu.currency, x.nd, x.b1, x.b2, x.b3, x.b4, x.owed, x.credit
      from cust cu join itc x on x.customer_id = cu.id),
  fin as (
    select agg.*, agg.b1 + agg.b2 + agg.b3 + agg.b4 as overdue, row_number() over (order by agg.code collate "C", agg.id) as rn
      from agg where agg.owed > 0 or agg.credit > 0)
  -- S6: totals_only builds no row (the CASE leaves the rows' subquery unexecuted)
  select case when v_tot then '[]'::jsonb else (select coalesce(jsonb_agg(jsonb_build_object('customer_id', f.id, 'code', f.code, 'name', f.name, 'currency', f.currency,
                                                       'balance', f.owed - f.credit, 'not_due', f.nd, 'd0_30', f.b1, 'd31_60', f.b2, 'd61_90', f.b3,
                                                       'd90_plus', f.b4, 'overdue', f.overdue, 'credit', f.credit)
                                    || case when v_cust is null then '{}'::jsonb else jsonb_build_object('items', (
                                         select coalesce(jsonb_agg(jsonb_build_object(
                                                  'kind', t.kind, 'invoice_id', case when t.kind = 'invoice' then t.doc_id end, 'number', si.number,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed,
                                                  -- N6: the key a receipt allocation names, the debt's origin, and what may still be allocated to it
                                                  'debit_id', case when t.kind = 'debit' then t.doc_id end,
                                                  'source_type', case when t.kind = 'invoice' then 'sales_invoice' else je.source_type end,
                                                  'entry_number', je.number, 'reference', ol.reference, 'currency', f.currency,
                                                  'original', case when t.kind = 'invoice' then si.balance_due else t.amount end,
                                                  'open', case when t.kind = 'invoice'
                                                               then greatest(si.balance_due - private.document_allocated(p_company_id, 'sales_invoice', t.doc_id), 0)
                                                               else coalesce(w.owed, 0) end)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.sales_invoices si on t.kind = 'invoice' and si.company_id = p_company_id and si.id = t.doc_id
                                           left join public.journal_lines jl on t.kind = 'debit' and jl.company_id = p_company_id and jl.id = t.doc_id
                                           left join public.journal_entries je on je.company_id = p_company_id and je.id = jl.entry_id
                                           left join public.customer_opening_lines ol on je.source_type = 'customer_opening' and ol.company_id = p_company_id
                                                                                     and ol.opening_id = je.source_id and ol.line_no = jl.line_no
                                           -- fix round 1: a debit may be named up to what it still owes company-wide (the bound customer_receipt_post checks)
                                           left join private.customer_open_items(p_company_id, f.id) w on t.kind = 'debit' and w.kind = 'debit' and w.doc_id = t.doc_id
                                          where t.customer_id = f.id and t.kind <> 'credit' and t.owed > 0)) end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_limit) end,
         case when v_tot then false else (select count(*) > v_limit from fin) end,
         (select coalesce(jsonb_agg(t.j order by t.currency), '[]'::jsonb) from (
            select f.currency, jsonb_build_object('currency', f.currency, 'customers', count(*), 'balance', sum(f.owed - f.credit), 'not_due', sum(f.nd),
                                                  'd0_30', sum(f.b1), 'd31_60', sum(f.b2), 'd61_90', sum(f.b3), 'd90_plus', sum(f.b4),
                                                  'overdue', sum(f.overdue), 'credit', sum(f.credit)) as j
              from fin f group by f.currency) t)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('as_of', v_today, 'branch_scoped', cardinality(v_scope) < v_nall, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzaging$;
revoke execute on function public.report_ar_aging(uuid, jsonb) from public, anon;
grant execute on function public.report_ar_aging(uuid, jsonb) to authenticated;

-- ================================================================ report_owner_dashboard (latest earlier body: 20270112000007) (C, receivables block only)
create or replace function public.report_owner_dashboard(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzdash$
declare
  v_member uuid;
  v_a record;
  v_month date;
  v_sub jsonb := '{}'::jsonb;              -- the branch filter passed on to the reports this one reads
  v_res jsonb;
  v_x jsonb;
  v_nall int;
  v_alerts jsonb := '[]'::jsonb;
  v_age int;
  v_n int;
  v_ends timestamptz;
  v_ap text;
  v_ap_ids uuid[];
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.sales_report_args(p_company_id, v_member, p_filters, 'dash');
  v_month := date_trunc('month', v_a.o_today)::date;
  if coalesce(jsonb_typeof(p_filters -> 'branch_ids'), 'null') = 'array' and jsonb_array_length(p_filters -> 'branch_ids') > 0 then
    v_sub := jsonb_build_object('branch_ids', to_jsonb(v_a.o_branches));
    if cardinality(v_a.o_branches) = 0 then
      v_sub := jsonb_build_object('branch_ids', jsonb_build_array(gen_random_uuid()));   -- nothing requested is visible: an empty scope downstream too
    end if;
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;
  v_res := jsonb_build_object('as_of', v_a.o_today, 'branch_scoped', cardinality(v_a.o_branches) < v_nall);

  -- sales (decision A)
  if private.has_permission(p_company_id, 'sales.invoice.create') or private.has_permission(p_company_id, 'sales.invoice.post')
     or private.has_permission(p_company_id, 'reports.profit.view') then
    with inv as (
      select i.branch_id, i.invoice_date as d, i.total_base as amt
        from public.sales_invoices i
       where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
         and i.invoice_date between v_month and v_a.o_today),
    ret as (
      select r.branch_id, r.return_date as d, r.total_base as amt
        from public.sales_returns r
       where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_month and v_a.o_today),
    br as (
      select b.id, b.name_ar as name,
             coalesce((select sum(inv.amt) from inv where inv.branch_id = b.id and inv.d = v_a.o_today), 0)
               - coalesce((select sum(ret.amt) from ret where ret.branch_id = b.id and ret.d = v_a.o_today), 0) as today,
             coalesce((select sum(inv.amt) from inv where inv.branch_id = b.id), 0)
               - coalesce((select sum(ret.amt) from ret where ret.branch_id = b.id), 0) as month
        from public.branches b
       where b.company_id = p_company_id and b.id = any (v_a.o_branches))
    select jsonb_build_object(
             'sales_today', coalesce((select sum(br.today) from br), 0),
             'invoices_today', (select count(*) from inv where inv.d = v_a.o_today),
             'branch_sales', coalesce((select jsonb_agg(jsonb_build_object('branch_id', br.id, 'name', br.name, 'today', br.today, 'month', br.month)
                                                 order by br.today desc, br.name collate "C") from br), '[]'::jsonb))
      into v_x;
    v_res := v_res || v_x;

    -- the latest operations: posted invoices, returns, posted customer receipts (PRD 07 §3)
    select coalesce(jsonb_agg(t.j order by t.at desc, t.id), '[]'::jsonb) into v_x
      from (
        (select i.posted_at as at, i.id,
                jsonb_build_object('kind', 'sales_invoice', 'id', i.id, 'number', i.number, 'at', i.posted_at, 'party', cu.name,
                                   'amount', i.total, 'currency', i.currency) as j
           from public.sales_invoices i join public.customers cu on cu.company_id = i.company_id and cu.id = i.customer_id
          where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
          order by i.posted_at desc limit 10)
        union all
        (select r.created_at, r.id,
                jsonb_build_object('kind', 'sales_return', 'id', r.id, 'number', r.number, 'at', r.created_at, 'party', cu.name,
                                   'amount', r.total, 'currency', r.currency)
           from public.sales_returns r join public.customers cu on cu.company_id = r.company_id and cu.id = r.customer_id
          where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches)
          order by r.created_at desc limit 10)
        union all
        (select v.posted_at, v.id,
                jsonb_build_object('kind', 'receipt', 'id', v.id, 'number', v.number, 'at', v.posted_at, 'party', cu.name,
                                   'amount', v.amount, 'currency', v.currency)
           from public.vouchers v join public.customers cu on cu.company_id = v.company_id and cu.id = v.party_id
          where v.company_id = p_company_id and v.type = 'receipt' and v.status = 'posted' and v.party_type = 'customer'
            and v.branch_id = any (v_a.o_branches)
          order by v.posted_at desc limit 10)
        order by 1 desc, 2 limit 10) t;
    v_res := v_res || jsonb_build_object('recent', v_x);
  end if;

  -- receivables (report_ar_aging, as the caller). S6: the totals only, the rows are not built
  if private.has_permission(p_company_id, 'sales.customers.view') then
    v_x := public.report_ar_aging(p_company_id, v_sub || '{"totals_only":true}');
    v_res := v_res || jsonb_build_object('receivables', coalesce((
      select jsonb_agg(jsonb_build_object('currency', t ->> 'currency', 'balance', (t ->> 'balance')::numeric, 'overdue', (t ->> 'overdue')::numeric,
                                          'not_due', (t ->> 'not_due')::numeric, 'customers', (t ->> 'customers')::int) order by t ->> 'currency')
        from jsonb_array_elements(v_x -> 'totals') t), '[]'::jsonb));
  end if;

  -- profit, cash, payables (decision B, C)
  if private.has_permission(p_company_id, 'reports.profit.view') then
    begin
      v_x := public.report_income_statement(p_company_id, v_sub || jsonb_build_object('from', v_month, 'to', v_a.o_today));
      v_res := v_res || jsonb_build_object('net_profit_month', (v_x -> 'totals' ->> 'net_income')::numeric,
                                           'profit_month', jsonb_build_object('revenue', (v_x -> 'totals' ->> 'revenue')::numeric,
                                                                              'expense', (v_x -> 'totals' ->> 'expense')::numeric,
                                                                              'net_income', (v_x -> 'totals' ->> 'net_income')::numeric));
    exception when sqlstate 'P0001' then
      if sqlerrm <> 'INSUFFICIENT_PERMISSION' then
        raise;
      end if;
    end;

    v_x := public.report_cash_movement(p_company_id, v_sub || jsonb_build_object('from', v_a.o_today, 'to', v_a.o_today));
    v_res := v_res || jsonb_build_object('cash_balances', jsonb_build_object(
      'total', (v_x -> 'totals' ->> 'closing')::numeric,
      'boxes', coalesce((select jsonb_agg(jsonb_build_object('cash_account_id', b ->> 'cash_account_id', 'name', b ->> 'name', 'kind', b ->> 'kind',
                                                             'currency', b ->> 'currency', 'branch_name', b ->> 'branch_name',
                                                             'balance', (b ->> 'closing')::numeric)
                                          || case when b ? 'currency_amounts'
                                                  then jsonb_build_object('currency_balance', (b -> 'currency_amounts' ->> 'closing')::numeric)
                                                  else '{}'::jsonb end)
                           from jsonb_array_elements(v_x -> 'rows') b), '[]'::jsonb)));

    select a.code into v_ap from public.accounts a where a.company_id = p_company_id and a.system_key = 'ap';
    -- R20 (fix wave 1, E1 I-6): the AP lines of a RESTRICTED entry (an opening Dr inventory / Cr AP, a manual stock purchase) carry stock cost; for a
    -- caller without inventory.cost.view whose scan holds such a line the block is ABSENT (decision C), as report_balance_sheet refuses the same scan
    select coalesce(array_agg(a.id), '{}'::uuid[]) into v_ap_ids
      from public.accounts a where a.company_id = p_company_id and v_ap is not null and starts_with(a.code, v_ap);
    if not private.report_scope_restricted(p_company_id, v_a.o_branches, null, 'infinity'::date, v_ap_ids, null, false) then
      v_res := v_res || jsonb_build_object('payables', coalesce((
        select sum(l.credit - l.debit)
          from public.journal_lines l
         where l.company_id = p_company_id and l.account_id = any (v_ap_ids) and l.branch_id = any (v_a.o_branches)), 0));
    end if;
  end if;

  -- quantities (every member)
  v_x := public.report_low_stock(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  v_res := v_res || jsonb_build_object('low_stock_count', (select count(distinct x ->> 'item_id') from jsonb_array_elements(v_x -> 'rows') x));
  v_x := public.report_expiry(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  v_res := v_res || jsonb_build_object('expiring_count', jsonb_array_length(v_x -> 'rows'));

  -- alerts (decision D)
  v_age := private.rate_age_minutes(p_company_id, 'USD', now());
  if v_age is null or v_age > 1440 then
    v_alerts := v_alerts || jsonb_build_object('code', 'fx_stale', 'age_minutes', v_age);
  end if;
  select count(*)::int into v_n from public.sync_issues s
   where s.company_id = p_company_id and s.status = 'open' and s.branch_id = any (v_a.o_branches);
  if v_n > 0 then
    v_alerts := v_alerts || jsonb_build_object('code', 'sync_issues', 'count', v_n);
  end if;
  v_x := public.report_negative_stock(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  if jsonb_array_length(v_x -> 'rows') > 0 then
    v_alerts := v_alerts || jsonb_build_object('code', 'negative_stock', 'count', jsonb_array_length(v_x -> 'rows'));
  end if;
  select coalesce(c.subscription_ends_at, c.trial_ends_at) into v_ends from public.companies c where c.id = p_company_id;
  if v_ends is not null and v_ends < now() + interval '7 days' then
    v_alerts := v_alerts || jsonb_build_object('code', 'subscription_ending', 'ends_at', v_ends);
  end if;

  return v_res || jsonb_build_object('alerts', v_alerts);
end $mzdash$;
revoke execute on function public.report_owner_dashboard(uuid, jsonb) from public, anon;
grant execute on function public.report_owner_dashboard(uuid, jsonb) to authenticated;
