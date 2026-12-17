-- T005 Task 13: performance on a year of data (plan-T005 task-13 brief + carry). Measured on the local harness with supabase/perf/seed_large.sql
-- (100,000 sales invoices, 5,201 purchase invoices, 1,031,100 stock moves, 10,000 items, 3 branches, 50 employees, 12 payroll runs) by
-- scripts/perf-check.ts over the 30 paths of supabase/perf/explain_checks.sql; every plan and time, before and after, is in
-- .superpowers/sdd/plan-T005/task-13-report.md. Every index here answers a plan that was measured; none is speculative.
-- Decisions:
--  A. sales_invoices (company_id, posted_at desc nulls last): the sales invoices list (src/features/sales/repository.ts: posted and cancelled,
--     newest posted first, limit 100) read the company's 100,000 invoices through an unrelated index, ran the RLS helpers on every one of
--     them (SubPlans x 100,000) and sorted: 5,413 ms (perf-check median; EXPLAIN ANALYZE 5,504 ms). In index order the limit stops after
--     100 rows: 6.3 ms.
--  B. purchase_invoices (company_id, created_at desc): the purchase invoices list (src/features/purchases/repository.ts: newest created first,
--     limit 100), the same shape over 5,201 invoices: 492 ms -> 10 ms.
--  C. stock_moves_source_idx (company_id, source_type, source_id) gets INCLUDE (move_type, item_id, id): report_item_profitability and
--     report_owner_dashboard join a year's invoices to their sale moves by source (901,100 moves), and the plain index visited the heap
--     for every move (1,331 ms of the profitability's 4,002 ms, over the 3 s budget). Covering, the join is an index-only scan (147 ms):
--     profitability 4,002 -> 2,030 ms, dashboard 1,628 -> 1,568 ms. The index is REPLACED (same name, same keys), not added: every
--     lookup by source keeps it, and stock_moves keeps one index on these keys. Locks (fix round 1, I1): the apply runs the file in one
--     transaction, so `create index concurrently` is impossible. The covering index is therefore BUILT FIRST under a new name
--     (stock_moves_source_cov_idx): `create index` takes a SHARE lock, so reads of stock_moves go on during the build and writes (a
--     sale, a receipt, a POS sync) wait for it; then the old index is dropped and the new one renamed to stock_moves_source_idx, which
--     takes ACCESS EXCLUSIVE from the drop until the commit (moments, no rebuild under it). Expect the build to take about as long as
--     the table's size needs (1,031,100 moves built in ~1 s locally) and run the apply in a quiet hour; lock_timeout 5 s makes the apply
--     fail fast, not queue behind a long transaction, if the lock cannot be had.
--  D. The cost-confidentiality probe (20261218000005, O5): "lines of an entry that touches a cost-sensitive account are left out for a
--     caller without inventory.cost.view" was written `not exists (... where c.company_id = l.company_id and c.entry_id = l.entry_id ...)`.
--     In the planner's own plans on a year of data (income statement, balance sheet, cash movement, dashboard, general ledger) it is a
--     HASHED subplan whose inner query has no restriction at all: "Seq Scan on journal_lines c" with no filter, i.e. EVERY company's
--     lines. It is executed only for a restricted caller (the branch manager or external accountant whose cost view the owner revoked)
--     whose scope holds a restricted entry, but then it reads the whole table, whatever the company. Bound to the company PARAMETER
--     instead (equal, since every one of these statements has l.company_id = the parameter), the subplan's scan carries
--     "company_id = $1", which an index serves as soon as the company is not the whole table. Same rows, same result (pgTAP
--     accounting/cost_confidentiality and perf_t005/pf_05).
--  E. NOT changed, measured: the cash-privacy filter of Task 8b (private.hr_cash_hidden_ids) is an InitPlan, computed once per statement
--     (92 ids for a member without payroll rights on this data, 3-5 ms), and the per-row test `<> ALL` costs ~1.7 us a row (a year of the
--     main box, 34,599 lines: 2,047 ms for the branch manager vs 1,987 ms for the accountant through the table's RLS; the GL RPC itself
--     635 ms vs 1,066 ms for the owner). No index or rewrite is needed; Task 8b's tests are untouched.
--  F. Members' two-step verification in the database: evaluated, NOT shipped (report). Nothing here.
--  G. private.report_scope_restricted (does the scope of a report hold a restricted entry? asked once per statement by the ledger, four
--     times per general ledger) started from the cost-sensitive side: every cost line of the window (205,201 on a year) probed for a line
--     of the requested account. For a report on given accounts (the general ledger, the inter-branch report) it now starts from the
--     lines of those accounts in scope (34,615 for the main box) and probes each entry for a cost line, by the (company_id, entry_id)
--     index: the same condition in the other join order; the every-account branch (trial balance and statements, which refuse a
--     restricted caller before asking) is the earlier body unchanged. A cost-restricted reader's box ledger: 2,367 -> 1,005 ms
--     (EXPLAIN ANALYZE: four probes of ~650 ms -> ~200 ms).
--  H. (fix round 1) private.report_ledger keeps CUSTOM plans: `set plan_cache_mode = force_custom_plan` on the function (an attribute; the
--     body, signature and grants are those of D). PL/pgSQL caches its RETURN QUERY and, after five calls in one session (a pooled
--     PostgREST connection serves many), switches to a GENERIC plan built without the parameter values; for this query (branches,
--     dates, accounts, types and the with-open / ex-close switches all as parameters) that plan sorted every line of the company: the
--     balance sheet took 2,727-2,788 ms (budget 3 s) after a trial balance and an income statement in the same session, and 542-581 ms
--     with custom plans; the income statement 1,586 -> 687-792 ms. Planning the one statement per call costs about a millisecond.
-- Redefined (same signatures, volatility, security definer, search_path and grants; the one change marked "T13: CHANGED (perf)"):
--   private.report_scope_restricted(uuid, uuid[], date, date, uuid[], text[], boolean)        latest earlier body: 20261218000005_acc_cost_confidentiality.sql
--   private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean)  latest earlier body: 20261218000005_acc_cost_confidentiality.sql
--   public.report_interbranch(uuid, jsonb)                                                       latest earlier body: 20261218000005_acc_cost_confidentiality.sql
--   public.report_general_ledger(uuid, jsonb)                                                    latest earlier body: 20270120000010_hr_cash_privacy.sql
-- No new function, table, column, policy, permission or backfill; rpc-signatures.json unchanged.
set local lock_timeout = '5s';

-- ================================================================ indexes (A, B, C)
create index sales_invoices_posted_idx on public.sales_invoices (company_id, posted_at desc nulls last);
create index purchase_invoices_created_idx on public.purchase_invoices (company_id, created_at desc);
-- C: build the covering index beside the old one (SHARE lock: reads go on), then swap the names (ACCESS EXCLUSIVE only from here to commit)
create index stock_moves_source_cov_idx on public.stock_moves (company_id, source_type, source_id) include (move_type, item_id, id);
drop index public.stock_moves_source_idx;
alter index public.stock_moves_source_cov_idx rename to stock_moves_source_idx;

-- ================================================================ private.report_scope_restricted (G; latest earlier body: 20261218000005_acc_cost_confidentiality.sql)
create or replace function private.report_scope_restricted(
  p_company uuid, p_branches uuid[], p_from date, p_to date, p_accounts uuid[], p_types text[], p_ex_close boolean)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select not private.has_permission(p_company, 'inventory.cost.view')
         and case
           -- T13: CHANGED (perf) a report on given accounts (the general ledger, the inter-branch report) starts from the lines of those
           -- accounts in scope and asks, per entry, whether it has a cost-sensitive line in the window: the same condition as below, in
           -- the other join order. From the cost-sensitive side it read every cost line of the year (205,201 on a year of data) for each
           -- of the ledger's four calls: 650 ms each, 3.9 s for a restricted manager's box ledger.
           when p_accounts is not null then
             exists (select 1
                       from public.journal_lines l
                       join public.accounts la on la.company_id = l.company_id and la.id = l.account_id
                      where l.company_id = p_company and l.account_id = any (p_accounts)
                        and l.branch_id = any (p_branches)
                        and (p_types is null or la.type = any (p_types))
                        and (not p_ex_close or not exists (select 1 from public.journal_entries e
                                                            where e.company_id = l.company_id and e.id = l.entry_id
                                                              and e.source_type = 'year_close'))
                        and exists (select 1
                                      from public.journal_lines c
                                      join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                                     where c.company_id = p_company and c.entry_id = l.entry_id and ca.is_cost_sensitive
                                       and c.entry_date <= p_to and (p_from is null or c.entry_date >= p_from)))
           else   -- the earlier body, unchanged (every account: the trial balance and the statements, which refuse a restricted caller first)
             exists (select 1
                       from public.accounts ca
                       join public.journal_lines c on c.company_id = ca.company_id and c.account_id = ca.id
                       join public.journal_lines l on l.company_id = c.company_id and l.entry_id = c.entry_id
                       join public.accounts la on la.company_id = l.company_id and la.id = l.account_id
                      where ca.company_id = p_company and ca.is_cost_sensitive
                        and c.entry_date <= p_to and (p_from is null or c.entry_date >= p_from)
                        and l.branch_id = any (p_branches)
                        and (p_accounts is null or l.account_id = any (p_accounts))
                        and (p_types is null or la.type = any (p_types))
                        and (not p_ex_close or not exists (select 1 from public.journal_entries e
                                                            where e.company_id = l.company_id and e.id = l.entry_id
                                                              and e.source_type = 'year_close')))
         end;
$$;

-- ================================================================ private.report_ledger (D; latest earlier body: 20261218000005_acc_cost_confidentiality.sql)
create or replace function private.report_ledger(
  p_company uuid, p_branches uuid[], p_from date, p_to date, p_by_branch boolean,
  p_accounts uuid[], p_types text[], p_with_open boolean, p_ex_close boolean)
returns table (a_id uuid, br_id uuid, open_dr numeric, open_cr numeric, mov_dr numeric, mov_cr numeric,
               cur_open numeric, cur_in numeric, cur_out numeric)
language plpgsql security definer set search_path = ''
as $$
begin
  return query
  select l.account_id,
         case when p_by_branch then l.branch_id end,
         coalesce(sum(l.debit) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= p_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= p_from), 0),
         -- the same in the line currency (amount_currency is positive; the side says the sign): only meaningful for a
         -- non-SDG account, where every line is in that currency
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.amount_currency) filter (where l.debit > 0 and l.entry_date >= p_from), 0),
         coalesce(sum(l.amount_currency) filter (where l.credit > 0 and l.entry_date >= p_from), 0)
    from public.journal_lines l
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company
     and l.branch_id = any (p_branches)
     and l.entry_date <= p_to
     and (p_with_open or l.entry_date >= p_from)
     and (p_accounts is null or l.account_id = any (p_accounts))
     and (p_types is null or a.type = any (p_types))
     -- CC: lines of restricted entries are left out for a caller without inventory.cost.view. The probe is an uncorrelated (select ...)
     -- so it runs once per execution, inside this statement's snapshot (a restricted entry committed meanwhile cannot slip in)
     and (not (select private.report_scope_restricted(p_company, p_branches, case when p_with_open then null else p_from end, p_to,
                                                      p_accounts, p_types, p_ex_close))
          or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = p_company /* T13: CHANGED (perf) was l.company_id */ and c.entry_id = l.entry_id and ca.is_cost_sensitive))
     and (not p_ex_close or not exists (select 1 from public.journal_entries e
                                         where e.company_id = l.company_id and e.id = l.entry_id
                                           and e.source_type = 'year_close'))
   group by l.account_id, 2;
end $$;

-- H: custom plans for the ledger query (create or replace above set the function's options to its own SET clause)
alter function private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean) set plan_cache_mode = force_custom_plan;

-- ================================================================ public.report_interbranch (D; latest earlier body: 20261218000005_acc_cost_confidentiality.sql)
create or replace function public.report_interbranch(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_ib uuid;
  v_all boolean;
  v_res jsonb;
  v_omit boolean;   -- CC
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'bs');
  select a.id into v_ib from public.accounts a where a.company_id = p_company_id and a.system_key = 'interbranch';
  select count(*) = cardinality(v_a.o_branches) into v_all from public.branches b where b.company_id = p_company_id;
  -- CC (R20 rule 5): the 1155 lines of a stock transfer carry its cost; lines of restricted entries are left out below
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, array[v_ib], null, false);

  with bal as (
    select l.branch_id as br, l.counterparty_branch_id as cp, sum(l.debit) - sum(l.credit) as b
      from public.journal_lines l
     where l.company_id = p_company_id and l.account_id = v_ib
       and l.branch_id = any (v_a.o_branches) and l.entry_date <= v_a.o_to
       and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, array[v_ib], null, false))
            or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = p_company_id /* T13: CHANGED (perf) was l.company_id */ and c.entry_id = l.entry_id and ca.is_cost_sensitive))
     group by l.branch_id, l.counterparty_branch_id
    having sum(l.debit) - sum(l.credit) <> 0),
  rws as (
    select x.br, x.cp, x.b, b1.name_ar as bn, b1.code as bc, b2.name_ar as cn, b2.code as cc
      from bal x
      join public.branches b1 on b1.company_id = p_company_id and b1.id = x.br
      join public.branches b2 on b2.company_id = p_company_id and b2.id = x.cp),
  -- unordered pairs of in-scope branches with a balance in either direction, branch_a = the lower code
  pk as (
    select distinct case when x.bc < x.cc then x.br else x.cp end as pa, case when x.bc < x.cc then x.cp else x.br end as pb,
           least(x.bc, x.cc) as pc, greatest(x.bc, x.cc) as qc
      from rws x
     where x.cp = any (v_a.o_branches)),
  prs as (
    select k.pa, k.pb, k.pc, k.qc,
           coalesce((select y.b from bal y where y.br = k.pa and y.cp = k.pb), 0) as ab,
           coalesce((select y.b from bal y where y.br = k.pb and y.cp = k.pa), 0) as ba
      from pk k)
  select jsonb_build_object(
           'as_of', v_a.o_to,
           'rows', coalesce((select jsonb_agg(jsonb_build_object(
                       'branch_id', r.br, 'branch_name', r.bn, 'counterparty_branch_id', r.cp, 'counterparty_name', r.cn,
                       'balance', r.b, 'side', case when r.b > 0 then 'debit' else 'credit' end)
                       order by r.bc collate "C", r.cc collate "C") from rws r), '[]'::jsonb),
           'pairs', coalesce((select jsonb_agg(jsonb_build_object(
                       'branch_a', p.pa, 'branch_b', p.pb, 'a_toward_b', p.ab, 'b_toward_a', p.ba, 'matched', p.ab + p.ba = 0)
                       order by p.pc collate "C", p.qc collate "C") from prs p), '[]'::jsonb),
           'totals', jsonb_build_object('company_balance', t.tb),
           'warnings', case when v_all and t.tb <> 0
                            then jsonb_build_array(jsonb_build_object('code', 'INTERBRANCH_NOT_ZERO', 'balance', t.tb,
                                   'side', case when t.tb > 0 then 'debit' else 'credit' end))
                            else '[]'::jsonb end)
    into v_res
    from (select coalesce(sum(z.b), 0) as tb from bal z) t;
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  return v_res;
end $$;

-- ================================================================ public.report_general_ledger (D; latest earlier body: 20270120000010_hr_cash_privacy.sql)
create or replace function public.report_general_ledger(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_acc public.accounts%rowtype;
  v_ids uuid[];
  v_sg int;
  v_cur boolean;
  v_pre numeric;
  v_dr numeric;
  v_cr numeric;
  v_cursor numeric;
  v_cpre numeric;
  v_crng numeric;
  v_ccur numeric;
  v_open numeric;
  v_copen numeric;
  v_rows jsonb;
  v_pnet numeric;
  v_pcs numeric;
  v_next jsonb;
  v_res jsonb;
  v_omit boolean;   -- CC
  v_hid uuid[];                                -- T5-8b: the payroll / advance vouchers the caller may not read, their entries and reversals
  v_agg jsonb := '[]'::jsonb;                  -- T5-8b: their lines in the range, one aggregated line per (day, account, branch, currency)
  v_hcur numeric := 0;                         -- T5-8b: the aggregated lines up to the cursor
  v_hccur numeric := 0;                        -- T5-8b
  v_lbl constant text := 'رواتب وسلف';         -- T5-8b: the label (and the number used to order the aggregated line)
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'gl');
  if v_a.o_account is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'required')))::text;
  end if;
  select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_a.o_account;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- CC (R20 rule 5): the ledger of a cost-sensitive account is refused for a caller without inventory.cost.view
  if v_acc.is_cost_sensitive and not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  v_sg := case when v_acc.type in ('asset', 'expense') then 1 else -1 end;
  v_cur := v_acc.currency <> 'SDG';
  v_ids := array(select a.id from public.accounts a
                  where a.company_id = p_company_id and starts_with(a.code, v_acc.code));
  -- CC: lines of restricted entries are left out of both queries below (opening balance, totals, page, running balance); v_omit
  -- says whether any such line exists in the scan (the same account / branch / date scan as query 1): the flag of the result
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false);
  -- T5-8b (owner decision 3): the lines of the hidden payroll / advance vouchers stay in every sum (opening, totals, balances), but the
  -- page lists them as ONE line per day, account, branch and currency, labelled «رواتب وسلف», without entry, number, memo or party.
  -- That line is ordered as (its date, the label, its rank in the day) - the key the cursor carries - so query 1 counts it up to the
  -- cursor by that key, not by the hidden lines' own numbers.
  v_hid := private.hr_cash_hidden_ids(p_company_id);
  if cardinality(v_hid) > 0 then
    select coalesce(jsonb_agg(jsonb_build_object('entry_date', g.entry_date, 'rn', g.rn, 'account_id', g.account_id, 'code', g.code,
                                                 'branch_id', g.branch_id, 'currency', g.currency,
                                                 'debit', g.debit, 'credit', g.credit, 'cs', g.cs)
                              order by g.entry_date, g.rn), '[]'::jsonb)
      into v_agg
      from (select l.entry_date, l.account_id, a.code, l.branch_id, l.currency,
                   sum(l.debit) as debit, sum(l.credit) as credit,
                   sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end) as cs,
                   row_number() over (partition by l.entry_date order by a.code collate "C", l.branch_id, l.currency) as rn
              from public.journal_lines l
              join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
             where l.company_id = p_company_id and l.entry_id = any (v_hid) and l.account_id = any (v_ids)
               and l.branch_id = any (v_a.o_branches) and l.entry_date >= v_a.o_from and l.entry_date <= v_a.o_to
               and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
                    or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                                    where c.company_id = p_company_id /* T13: CHANGED (perf) was l.company_id */ and c.entry_id = l.entry_id and ca.is_cost_sensitive))
             group by l.entry_date, l.account_id, a.code, l.branch_id, l.currency) g;
    if v_a.o_after_date is not null then
      select coalesce(sum(g.debit - g.credit), 0), coalesce(sum(g.cs), 0) into v_hcur, v_hccur
        from jsonb_to_recordset(v_agg) as g(entry_date date, rn int, debit numeric, credit numeric, cs numeric)
       where (g.entry_date, v_lbl, g.rn) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line);
    end if;
  end if;

  -- query 1: opening before `from`, the whole range, and everything up to the cursor
  select coalesce(sum(l.debit - l.credit) filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.entry_date >= v_a.o_from
                    and not (l.entry_id = any (v_hid))   -- T5-8b
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from
                    and not (l.entry_id = any (v_hid))   -- T5-8b
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0)
    into v_pre, v_dr, v_cr, v_cursor, v_cpre, v_crng, v_ccur
    from public.journal_lines l
    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
   where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
     and l.entry_date <= v_a.o_to
     and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
          or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = p_company_id /* T13: CHANGED (perf) was l.company_id */ and c.entry_id = l.entry_id and ca.is_cost_sensitive));

  v_open := v_pre + v_cursor + v_hcur;     -- T5-8b
  v_copen := v_cpre + v_ccur + v_hccur;    -- T5-8b

  -- query 2: the page (one probe row more than the limit tells whether there is a next page)
  -- T5-8b: the page is the visible lines (without the hidden ones) and the aggregated lines, each side limited, then merged by the key
  with p as (
   select u.* from (
   (select l.entry_id, e.number, l.entry_date, l.line_no, l.account_id, a.code, l.branch_id, e.source_type,
           e.description, l.memo, l.party_type, l.party_id, l.currency, l.amount_currency, l.debit, l.credit,
           l.counterparty_branch_id,
           case when l.debit > 0 then l.amount_currency else - l.amount_currency end as cs,
           false as agg   -- T5-8b
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
      join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
     where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
       and l.entry_date >= v_a.o_from and l.entry_date <= v_a.o_to
       and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
            or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = p_company_id /* T13: CHANGED (perf) was l.company_id */ and c.entry_id = l.entry_id and ca.is_cost_sensitive))
       and not (l.entry_id = any (v_hid))   -- T5-8b
       and (v_a.o_after_date is null
            or (l.entry_date, e.number, l.line_no) > (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line))
     order by l.entry_date, e.number, l.line_no
     limit v_a.o_limit + 1)
   union all   -- T5-8b: the aggregated lines «رواتب وسلف» (no entry, number, memo or party)
   (select null::uuid, v_lbl, g.entry_date, g.rn, g.account_id, g.code, g.branch_id, 'payroll_cash'::text,
           v_lbl, null::text, null::text, null::uuid, g.currency, g.cs, g.debit, g.credit,   -- fix round 1 (m3): the NET in the currency
           null::uuid, g.cs, true
      from jsonb_to_recordset(v_agg) as g(entry_date date, rn int, account_id uuid, code text, branch_id uuid, currency text,
                                          debit numeric, credit numeric, cs numeric)
     where v_a.o_after_date is null or (g.entry_date, v_lbl, g.rn) > (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)
     order by g.entry_date, g.rn
     limit v_a.o_limit + 1)) u
   order by u.entry_date, u.number, u.line_no
   limit v_a.o_limit + 1),
  w as (
    select p.*, row_number() over (order by p.entry_date, p.number, p.line_no) as rn,
           sum(p.debit - p.credit) over (order by p.entry_date, p.number, p.line_no) as run,
           sum(p.cs) over (order by p.entry_date, p.number, p.line_no) as crun
      from p)
  select coalesce(jsonb_agg(jsonb_build_object(
           'entry_id', t.entry_id, 'number', case when t.agg then null else t.number end, 'entry_date', t.entry_date, 'line_no', t.line_no,   -- T5-8b
           'account_id', t.account_id, 'account_code', t.code, 'branch_id', t.branch_id,
           'source_type', t.source_type, 'description', t.description, 'memo', t.memo,
           'party_type', t.party_type, 'party_id', t.party_id, 'currency', t.currency,
           'amount_currency', t.amount_currency, 'debit', t.debit, 'credit', t.credit,
           'balance', v_sg * (v_open + t.run), 'counterparty_branch_id', t.counterparty_branch_id)
           || case when v_cur then jsonb_build_object('balance_currency', v_sg * (v_copen + t.crun)) else '{}'::jsonb end
           || case when t.agg then jsonb_build_object('aggregated', true) else '{}'::jsonb end   -- T5-8b
           order by t.rn) filter (where t.rn <= v_a.o_limit), '[]'::jsonb),
         coalesce(sum(t.debit - t.credit) filter (where t.rn <= v_a.o_limit), 0),
         coalesce(sum(t.cs) filter (where t.rn <= v_a.o_limit), 0),
         case when count(*) > v_a.o_limit
              then (select jsonb_build_object('entry_date', x.entry_date, 'number', x.number, 'line_no', x.line_no)
                      from w x where x.rn = v_a.o_limit) end
    into v_rows, v_pnet, v_pcs, v_next
    from w t;

  v_res := jsonb_build_object(
    'from', v_a.o_from, 'to', v_a.o_to, 'limit', v_a.o_limit,
    'account', jsonb_build_object('id', v_acc.id, 'code', v_acc.code, 'name_ar', v_acc.name_ar, 'name_en', v_acc.name_en,
                                  'type', v_acc.type, 'is_group', v_acc.is_group),
    'opening_balance', v_sg * v_open,
    'closing_balance', v_sg * (v_open + v_pnet),
    'rows', v_rows,
    'next', v_next,
    'totals', jsonb_build_object('opening', v_sg * v_pre, 'debit', v_dr, 'credit', v_cr, 'closing', v_sg * (v_pre + v_dr - v_cr)));
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  if v_cur then
    v_res := v_res || jsonb_build_object('currency', v_acc.currency,
                                         'opening_balance_currency', v_sg * v_copen,
                                         'closing_balance_currency', v_sg * (v_copen + v_pcs))
                   || jsonb_build_object('totals', v_res -> 'totals' || jsonb_build_object(
                        'opening_currency', v_sg * v_cpre, 'closing_currency', v_sg * (v_cpre + v_crng)));
  end if;
  return v_res;
end $$;
