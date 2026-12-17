-- T004 follow-ups Task 4 (S6), migration 20270113000018: the AR aging without nested loops over materialized CTEs, and the dashboard's lighter
-- call (report_ar_aging filter totals_only). Its own test group (supabase/tests/receivables_perf/, one bundle): the volume fixture is heavy and the
-- sales and receivables bundles keep their headroom.
--   agp_01 the bound: 4,000 customers / 160,000 customer journal lines; < 5 s, and the growth 2,000 -> 4,000 customers stays near linear (and
--          check_credit of one customer stays fast) - under the statistics of the CI order (see the test)
--   agp_02 Review Focus 5: totals_only totals = the full report's totals (a member scoped to 2 of 3 branches, USD and SDG customers, credit-only customers)
--   agp_03 totals_only with customer_id is refused (totals_only/invalid); a non-boolean totals_only too; unknown keys stay unknown_key
--   agp_04 the rows of 20 customers equal the rows RECORDED from the pre-S6 body (20270113000014) on the same fixture
-- The fixture is written straight into the tables as postgres (the direct-insert seeding of receipts_rules.test.sql rcp_11, faster still): every entry
-- is numbered 'T-…', so the ledger invariants (zzz_ledger_invariants.test.sql) leave them aside; each entry balances anyway. Dates are relative to the
-- company's today (tests.dd_today), so the buckets do not depend on the calendar.
-- Helpers: receipts_rules.test.sql (tests.rcp_*), invoices.test.sql (tests.sinv_*), catalog.test.sql (tests.inv_err), stock_vouchers_dates (tests.dd_*).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- Seeds customers P<from>..P<to> (codes 'P' || 5 digits), each with:
--   4 posted entries (dates today-10, -50, -90, -130; 'test_sales') of 10 customer lines (9 debits + 1 credit) and one balancing sales line = 40 lines;
--   2 posted open invoices (today-5 and today-50; balance 300 SDG / 30 USD) and one posted receipt allocating 120 / 12 to the first;
--   every 10th customer: a named settlement (customer_debit) of 60 / 6 on its oldest debit line.
-- p_mix: every 7th customer (i % 7 = 3) is a USD customer (rate 600); every 11th (i % 11 = 5) holds credits only (10 credit lines a entry, no invoice,
-- no receipt); every 13th (i % 13 = 4) is limited to the LAST branch of p_branches. Documents rotate over p_branches (default: MAIN only).
create or replace function tests.agp_seed(r jsonb, p_from int, p_to int, p_mix boolean default false, p_branches uuid[] default null)
returns void language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company');
  v_br uuid[] := coalesce(p_branches, array[tests.tr_k(r, 'main')]);
  n int;
  t date := tests.dd_today();
  v_lo text := 'P' || lpad(p_from::text, 5, '0');
  v_wh uuid[] := '{}';
  v_box uuid[] := '{}';
  v_ar uuid;
  v_sales uuid;
  v_ei uuid;
  v_er uuid;
begin
  perform tests.as_postgres();
  n := cardinality(v_br);
  for q in 1 .. n loop
    v_wh := v_wh || coalesce((select w.id from public.warehouses w where w.company_id = c and w.branch_id = v_br[q] order by w.created_at, w.id limit 1),
                             tests.tr_k(r, 'w'));
    v_box := v_box || coalesce((select b.id from public.cash_accounts b where b.company_id = c and b.branch_id = v_br[q] and b.kind = 'cash'
                                   and b.currency = 'SDG' order by b.created_at, b.id limit 1), tests.tr_k(r, 'box'));
  end loop;
  v_ei := gen_random_uuid();
  v_er := gen_random_uuid();
  v_ar := private.mapped_account(c, v_br[1], 'ar');
  v_sales := private.mapped_account(c, v_br[1], 'sales');

  -- T005 Task 3: the customers are written FIRST, in their own statements (a temp table carries their generated ids): the journal_lines trigger
  -- checks that a line's party exists, and the sub-statements of one WITH do not see each other's rows. The rest stays ONE statement: every id
  -- is generated up front and carried (no join back by number), so the seeding's plan does not depend on the statistics.
  drop table if exists pg_temp.agp_cs;
  create temp table agp_cs as
    select gen_random_uuid() as cid, i, 'P' || lpad(i::text, 5, '0') as code,
           case when p_mix and i % 7 = 3 then 'USD' else 'SDG' end as cur, (p_mix and i % 11 = 5) as cronly, not (p_mix and i % 13 = 4) as allb
      from generate_series(p_from, p_to) i;
  insert into public.customers (id, company_id, code, name, currency, payment_terms_days, all_branches)
  select cs.cid, c, cs.code, 'عميل أداء ' || cs.i, cs.cur, 30, cs.allb from pg_temp.agp_cs cs;
  insert into public.customer_branches (company_id, customer_id, branch_id)
  select c, cs.cid, v_br[n] from pg_temp.agp_cs cs where not cs.allb;
  with cs as (select * from pg_temp.agp_cs),
  -- 4 entries a customer
  es as (
    select gen_random_uuid() as eid, cs.*, k, v_br[1 + (cs.i + k) % n] as br, t - 10 - 40 * k as d
      from cs cross join generate_series(0, 3) k),
  ins_e as (
    insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, description, posted_at)
    select es.eid, c, es.br, es.d, 'T-AGP-' || es.code || '-' || es.k, 'posted', 'test_sales', gen_random_uuid(), 'aging volume', now() from es),
  -- 10 customer lines an entry (9 debits + 1 credit; credit-only customers: 10 credits) + line 11 on sales, which balances the entry
  ls as (
    select gen_random_uuid() as lid, es.eid, es.cid, es.i, es.k, es.br, es.d, es.cur, j, (j = 10 or es.cronly) as cr, es.cronly
      from es cross join generate_series(1, 10) j),
  ins_l as (
    insert into public.journal_lines (id, company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit, currency, amount_currency,
                                      exchange_rate, party_type, party_id)
    select ls.lid, c, ls.eid, ls.j, v_ar, ls.br, ls.d,
           case when ls.cr then 0 when ls.cur = 'USD' then 6000 else 100 end,
           case when not ls.cr then 0 when ls.cur = 'USD' then 3000 else 50 end,
           ls.cur, case when ls.cur = 'USD' then (case when ls.cr then 5 else 10 end) else (case when ls.cr then 50 else 100 end) end,
           case when ls.cur = 'USD' then 600 else 1 end, 'customer', ls.cid
      from ls
    union all
    -- the sales line: 9 x 100 - 50 = 850 (USD: 9 x 6,000 - 3,000 = 51,000) credit; credit-only: 10 x 50 = 500 (USD 30,000) debit
    select gen_random_uuid(), c, es.eid, 11, v_sales, es.br, es.d,
           case when not es.cronly then 0 when es.cur = 'USD' then 30000 else 500 end,
           case when es.cronly then 0 when es.cur = 'USD' then 51000 else 850 end,
           'SDG', case when es.cur = 'USD' then (case when es.cronly then 30000 else 51000 end) else (case when es.cronly then 500 else 850 end) end, 1,
           null, null
      from es),
  -- the shared entries the invoices and receipts point at (no customer line: the customer side of the volume is in the lines above)
  ins_shared as (
    insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, description, posted_at)
    values (v_ei, c, v_br[1], t, 'T-AGPI-' || v_lo, 'posted', 'sales_invoice', gen_random_uuid(), 'aging volume invoices', now()),
           (v_er, c, v_br[1], t, 'T-AGPR-' || v_lo, 'posted', 'test_receipt', gen_random_uuid(), 'aging volume receipts', now())),
  -- 2 open invoices a customer (not credit-only)
  iv as (
    select gen_random_uuid() as iid, cs.cid, cs.i, cs.code, cs.cur, m, 1 + (cs.i + m) % n as bx,
           case when cs.cur = 'USD' then 30 else 300 end::numeric as amt, case when cs.cur = 'USD' then 600 else 1 end::numeric as rate
      from cs cross join generate_series(1, 2) m where not cs.cronly),
  ins_i as (
    insert into public.sales_invoices (id, company_id, branch_id, warehouse_id, number, invoice_date, customer_id, currency, exchange_rate, subtotal,
                                       total, total_base, paid_amount, balance_due, status, journal_entry_id, posted_at)
    select iv.iid, c, v_br[iv.bx], v_wh[iv.bx], 'T-AGP-I-' || iv.code || '-' || iv.m, t - 5 - 45 * (iv.m - 1), iv.cid, iv.cur, iv.rate,
           iv.amt, iv.amt, iv.amt * iv.rate, 0, iv.amt, 'posted', v_ei, now()
      from iv),
  -- one posted receipt a customer, in the branch of its first invoice: 120 (USD 12) on that invoice
  vs as (
    select gen_random_uuid() as vid, iv.* from iv where iv.m = 1),
  ins_v as (
    insert into public.vouchers (id, company_id, branch_id, type, number, voucher_date, status, cash_account_id, party_type, party_id, currency,
                                 exchange_rate, amount, amount_base, journal_entry_id, posted_at)
    select vs.vid, c, v_br[vs.bx], 'receipt', 'T-AGP-V-' || vs.code, t - 3, 'posted', v_box[vs.bx], 'customer', vs.cid, 'SDG', 1, 1000, 1000, v_er, now()
      from vs)
  insert into public.voucher_allocations (company_id, voucher_id, branch_id, document_type, document_id, currency, amount, rate_doc, rate_pay, amount_base)
  select c, vs.vid, v_br[vs.bx], 'sales_invoice', vs.iid, vs.cur, vs.amt * 0.4, vs.rate, vs.rate, vs.amt * 0.4 * vs.rate
    from vs
  union all
  -- every 10th customer: a named settlement of 60 (USD 6) on its oldest debit line (entry k = 3, line 1)
  select c, vs.vid, v_br[vs.bx], 'customer_debit', ls.lid, vs.cur, vs.amt * 0.2, vs.rate, vs.rate, vs.amt * 0.2 * vs.rate
    from vs join ls on ls.cid = vs.cid and ls.k = 3 and ls.j = 1
   where vs.i % 10 = 0;
end $$;

-- the fixture of agp_02 / agp_04: rcp_new + a third branch C (with a box) + a member scoped to MAIN and B (branch manager) + 300 mixed customers
create or replace function tests.agp_mixed(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.rcp_new(p_email); c uuid := tests.tr_k(r, 'company'); v_c uuid; v_main_code text; v_sm uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_c := (public.branch_upsert(c, '{"code":"C","name_ar":"فرع ج"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  select code into v_main_code from public.branches where id = tests.tr_k(r, 'main');
  v_sm := tests.add_member(c, tests.create_user('sc.' || p_email), 'branch_manager', array[v_main_code, 'B']);
  r := r || jsonb_build_object('c', v_c, 'sc_u', (select user_id from public.company_members where id = v_sm));
  perform tests.agp_seed(r, 1, 300, true, array[tests.tr_k(r, 'main'), tests.tr_k(r, 'b'), v_c]);
  analyze public.customers;
  analyze public.journal_lines;
  analyze public.journal_entries;
  analyze public.sales_invoices;
  analyze public.voucher_allocations;
  return r;
end $$;

-- the rows of an aging result for the given customer codes, without customer_id (ids are random; everything else is deterministic), keyed by code
create or replace function tests.agp_rows(g jsonb, p_codes text[])
returns jsonb language sql immutable as $$
  select coalesce(jsonb_object_agg(x ->> 'code', x - 'customer_id'), '{}'::jsonb)
    from jsonb_array_elements(g -> 'rows') x where x ->> 'code' = any (p_codes) $$;

-- best of three company-wide runs (ms), as the owner, every customer listed
create or replace function tests.agp_time(r jsonb, p_runs int default 3)
returns numeric language plpgsql as $$
declare v_t0 timestamptz; v_ms numeric; g jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  for j in 1 .. p_runs loop
    v_t0 := clock_timestamp();
    g := public.report_ar_aging(tests.tr_k(r, 'company'), '{"limit": 5000}'::jsonb);
    v_ms := least(coalesce(v_ms, 1e9), extract(epoch from clock_timestamp() - v_t0) * 1000);
  end loop;
  return v_ms;
end $$;

-- ------------------------------------------------------------------ 01 the bound: 4,000 customers, 160,000 customer lines, near-linear growth
create or replace function tests.test_agp_01_volume_bound()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.rcp_new('agp01@x.test'); c uuid := tests.tr_k(r, 'company'); g jsonb; v_t2 numeric; v_t4 numeric; v_t0 timestamptz; v_ms numeric;
  v_cust uuid;
begin
  -- analyze as rcp_11 does (customers and journal_lines): journal_entries, sales_invoices, vouchers and voucher_allocations keep the statistics
  -- they had before the fixture, which do not know this company (every "company_id = c" is estimated at about one row). That is the CI-order
  -- condition the S6 diagnosis found: the pre-S6 body took 3.4 s at 2,000 customers and 28.8 s at 4,000 (x8.4) there, against 2.4 s / 3.0 s with
  -- every table analyzed. The bound must hold in that condition.
  perform tests.agp_seed(r, 1, 2000);
  analyze public.customers; analyze public.journal_lines;
  v_t2 := tests.agp_time(r);
  perform tests.agp_seed(r, 2001, 4000);
  analyze public.customers; analyze public.journal_lines;
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_lines l join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                   where l.company_id = c and l.party_type = 'customer' and e.number like 'T-AGP-%'), 160000, 'the fixture: 160,000 customer journal lines');
  return next is((select count(*)::int from public.sales_invoices i where i.company_id = c and i.number like 'T-AGP-I-%' and i.status = 'posted'
                     and i.balance_due > 0), 8000, '... 8,000 open invoices');
  return next is((select count(*)::int from public.voucher_allocations a join public.vouchers v on v.id = a.voucher_id
                   where a.company_id = c and v.number like 'T-AGP-V-%' and a.document_type = 'sales_invoice'), 4000, '... 4,000 receipt allocations');
  return next is((select count(*)::int from public.voucher_allocations a join public.vouchers v on v.id = a.voucher_id
                   where a.company_id = c and v.number like 'T-AGP-V-%' and a.document_type = 'customer_debit'), 400, '... 400 named customer_debit allocations');
  v_t4 := tests.agp_time(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  g := public.report_ar_aging(c, '{"limit": 5000}'::jsonb);
  return next is((tests.rcp_tot(g, 'SDG') ->> 'customers')::int, 4000, '4,000 customers aged');
  return next diag(format('aging S6: 2,000 customers %s ms, 4,000 customers / 160,000 lines %s ms (x%s)', round(v_t2), round(v_t4),
                          round(v_t4 / greatest(v_t2, 1), 2)));
  return next ok(v_t4 < 5000, format('4,000 customers / 160,000 customer lines aged in %s ms (< 5,000, best of 3)', round(v_t4)));
  return next ok(v_t4 < 3.0 * v_t2 + 250, format('growth 2,000 -> 4,000 customers: %s ms -> %s ms (< 3 x t2k + 250 ms)', round(v_t2), round(v_t4)));
  -- the owner dashboard at this size (S6: its receivables block reads totals_only)
  v_t0 := clock_timestamp();
  g := public.report_owner_dashboard(c, '{}'::jsonb);
  v_ms := extract(epoch from clock_timestamp() - v_t0) * 1000;
  return next diag(format('owner dashboard at 4,000 customers: %s ms', round(v_ms)));
  return next is((select (x ->> 'customers')::int from jsonb_array_elements(g -> 'receivables') x where x ->> 'currency' = 'SDG'), 4000,
                 '... its receivables count the same 4,000 customers');
  -- the single-customer path (check_credit) stays on journal_lines_party_idx
  perform tests.as_postgres();
  select id into v_cust from public.customers where company_id = c and code = 'P02000';
  v_t0 := clock_timestamp();
  perform private.check_credit(c, v_cust, 0);
  v_ms := extract(epoch from clock_timestamp() - v_t0) * 1000;
  return next diag(format('check_credit of one customer at 4,000 customers: %s ms', round(v_ms)));
  return next ok(v_ms < 2000, format('check_credit of one customer in %s ms (< 2000)', round(v_ms)));
end $$;

-- ------------------------------------------------------------------ 02 Review Focus 5: totals_only = the full report, scoped member, USD, credits only
create or replace function tests.test_agp_02_totals_only_equals_full()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.agp_mixed('agp02@x.test'); c uuid := tests.tr_k(r, 'company'); f jsonb; o jsonb; d jsonb; u text; v_sub jsonb; v_l text;
begin
  foreach u in array array['sc_u', 'user'] loop
    foreach v_sub in array array['{}'::jsonb, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b'))] loop
      v_l := u || case when v_sub ? 'branch_ids' then ', branch_ids [B]' else ', no filter' end;
      perform tests.as_user(tests.tr_k(r, u));
      f := public.report_ar_aging(c, v_sub || '{"limit": 5000}'::jsonb);
      o := public.report_ar_aging(c, v_sub || '{"totals_only": true}'::jsonb);
      return next ok(jsonb_array_length(f -> 'totals') = 2 and jsonb_array_length(f -> 'rows') > 0,
                     format('%s: the full report has rows and two currencies', v_l));
      return next is(o -> 'totals', f -> 'totals', format('%s: totals_only totals = the full totals', v_l));
      return next is(o -> 'rows', '[]'::jsonb, format('%s: ... rows = []', v_l));
      return next is(o -> 'truncated', 'false'::jsonb, format('%s: ... truncated = false', v_l));
      return next is(array[o -> 'as_of', o -> 'branch_scoped'], array[f -> 'as_of', f -> 'branch_scoped'], format('%s: ... same as_of and branch_scoped', v_l));
    end loop;
  end loop;
  -- the scoped member: his view is branch_scoped, holds credit-only customers (negative balances) and leaves the customers of branch C out
  perform tests.as_user(tests.tr_k(r, 'sc_u'));
  f := public.report_ar_aging(c, '{"limit": 5000}'::jsonb);
  return next is(f ->> 'branch_scoped', 'true', 'the member of MAIN and B: branch_scoped');
  return next ok(exists (select 1 from jsonb_array_elements(f -> 'rows') x where (x ->> 'credit')::numeric > 0 and (x ->> 'balance')::numeric < 0),
                 '... credit-only customers are in his rows');
  return next ok(not exists (select 1 from jsonb_array_elements(f -> 'rows') x where x ->> 'code' = 'P00004'), '... a customer of branch C only is not');
  -- the dashboard reads the same totals (its receivables block is the totals per currency)
  d := public.report_owner_dashboard(c, '{}'::jsonb);
  return next is(d -> 'receivables',
                 (select jsonb_agg(jsonb_build_object('currency', t ->> 'currency', 'balance', (t ->> 'balance')::numeric, 'overdue', (t ->> 'overdue')::numeric,
                                                      'not_due', (t ->> 'not_due')::numeric, 'customers', (t ->> 'customers')::int) order by t ->> 'currency')
                    from jsonb_array_elements(f -> 'totals') t),
                 'the dashboard of the scoped member = the full report''s totals');
end $$;

-- ------------------------------------------------------------------ 03 validation of totals_only
create or replace function tests.test_agp_03_totals_only_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.rcp_new('agp03@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid := tests.tr_k(r, 'n'); e jsonb; g jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.report_ar_aging(%L, %L::jsonb)', c, jsonb_build_object('customer_id', n, 'totals_only', true)));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'totals_only with customer_id: VALIDATION_FAILED');
  return next is(e -> 'detail' -> 'errors', '[{"field":"totals_only","code":"invalid"}]'::jsonb, '... totals_only/invalid');
  e := tests.inv_err(format('select public.report_ar_aging(%L, %L::jsonb)', c, '{"totals_only":"yes"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"totals_only","code":"invalid"}]'::jsonb, 'a non-boolean totals_only: invalid');
  e := tests.inv_err(format('select public.report_ar_aging(%L, %L::jsonb)', c, '{"totals_only":true,"totals":true}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"totals"}]'::jsonb, 'unknown keys stay unknown_key');
  g := public.report_ar_aging(c, jsonb_build_object('customer_id', n, 'totals_only', false));
  return next is(g -> 'rows', '[]'::jsonb, 'totals_only false with customer_id is the ordinary report (no balance: no row)');
  g := public.report_ar_aging(c, '{"totals_only": null}'::jsonb);
  return next is(g -> 'truncated', 'false'::jsonb, 'totals_only null = absent');
end $$;

-- ------------------------------------------------------------------ 04 the rows equal the rows recorded from the pre-S6 body on the same fixture
-- RECORDED by running tests.agp_mixed + report_ar_aging '{"limit":5000}' against 20270113000014's bodies (before this migration), owner and the member
-- scoped to MAIN and B. 20 customers picked at random once (setseed 0.4) from P00001..P00300, then fixed here.
create or replace function tests.agp_recorded()
returns jsonb language sql immutable as $$
  select $rec${
  "user": {
    "P00031": {"balance": 400.0000, "code": "P00031", "credit": 0, "currency": "USD", "d0_30": 120.0000, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 82.0000, "name": "عميل أداء 31", "not_due": 108.0000, "overdue": 292.0000},
    "P00052": {"balance": 400.0000, "code": "P00052", "credit": 0, "currency": "USD", "d0_30": 120.0000, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 82.0000, "name": "عميل أداء 52", "not_due": 108.0000, "overdue": 292.0000},
    "P00072": {"balance": 4000.0000, "code": "P00072", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 72", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00080": {"balance": 400.0000, "code": "P00080", "credit": 0, "currency": "USD", "d0_30": 120.0000, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 82.0000, "name": "عميل أداء 80", "not_due": 108.0000, "overdue": 292.0000},
    "P00082": {"balance": -2000.0000, "code": "P00082", "credit": 2000.0000, "currency": "SDG", "d0_30": 0, "d31_60": 0, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 82", "not_due": 0, "overdue": 0},
    "P00091": {"balance": 4000.0000, "code": "P00091", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 91", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00111": {"balance": 4000.0000, "code": "P00111", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 111", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00113": {"balance": 4000.0000, "code": "P00113", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 113", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00148": {"balance": -2000.0000, "code": "P00148", "credit": 2000.0000, "currency": "SDG", "d0_30": 0, "d31_60": 0, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 148", "not_due": 0, "overdue": 0},
    "P00156": {"balance": 4000.0000, "code": "P00156", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 156", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00161": {"balance": 4000.0000, "code": "P00161", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 161", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00163": {"balance": 4000.0000, "code": "P00163", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 163", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00176": {"balance": 4000.0000, "code": "P00176", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 176", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00209": {"balance": 4000.0000, "code": "P00209", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 209", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00220": {"balance": 400.0000, "code": "P00220", "credit": 0, "currency": "USD", "d0_30": 120.0000, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 82.0000, "name": "عميل أداء 220", "not_due": 108.0000, "overdue": 292.0000},
    "P00272": {"balance": 4000.0000, "code": "P00272", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 272", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00276": {"balance": 400.0000, "code": "P00276", "credit": 0, "currency": "USD", "d0_30": 120.0000, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 82.0000, "name": "عميل أداء 276", "not_due": 108.0000, "overdue": 292.0000},
    "P00279": {"balance": 4000.0000, "code": "P00279", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 279", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00286": {"balance": 4000.0000, "code": "P00286", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 286", "not_due": 1080.0000, "overdue": 2920.0000},
    "P00292": {"balance": 4000.0000, "code": "P00292", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 820.0000, "name": "عميل أداء 292", "not_due": 1080.0000, "overdue": 2920.0000}
  },
  "sc_u": {
    "P00031": {"balance": 285.0000, "code": "P00031", "credit": 0, "currency": "USD", "d0_30": 30.00, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 75.0000, "name": "عميل أداء 31", "not_due": 90.0000, "overdue": 195.0000},
    "P00052": {"balance": 285.0000, "code": "P00052", "credit": 0, "currency": "USD", "d0_30": 30.00, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 75.0000, "name": "عميل أداء 52", "not_due": 90.0000, "overdue": 195.0000},
    "P00072": {"balance": 2850.0000, "code": "P00072", "credit": 0, "currency": "SDG", "d0_30": 900.0000, "d31_60": 0, "d61_90": 0, "d90_plus": 870.0000, "name": "عميل أداء 72", "not_due": 1080.0000, "overdue": 1770.0000},
    "P00080": {"balance": 228.0000, "code": "P00080", "credit": 0, "currency": "USD", "d0_30": 120.0000, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 80", "not_due": 18.0000, "overdue": 210.0000},
    "P00091": {"balance": 2850.0000, "code": "P00091", "credit": 0, "currency": "SDG", "d0_30": 300.00, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 750.0000, "name": "عميل أداء 91", "not_due": 900.0000, "overdue": 1950.0000},
    "P00111": {"balance": 2850.0000, "code": "P00111", "credit": 0, "currency": "SDG", "d0_30": 900.0000, "d31_60": 0, "d61_90": 0, "d90_plus": 870.0000, "name": "عميل أداء 111", "not_due": 1080.0000, "overdue": 1770.0000},
    "P00113": {"balance": 2280.0000, "code": "P00113", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 113", "not_due": 180.0000, "overdue": 2100.0000},
    "P00148": {"balance": -1500.0000, "code": "P00148", "credit": 1500.0000, "currency": "SDG", "d0_30": 0, "d31_60": 0, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 148", "not_due": 0, "overdue": 0},
    "P00156": {"balance": 2850.0000, "code": "P00156", "credit": 0, "currency": "SDG", "d0_30": 900.0000, "d31_60": 0, "d61_90": 0, "d90_plus": 870.0000, "name": "عميل أداء 156", "not_due": 1080.0000, "overdue": 1770.0000},
    "P00161": {"balance": 2280.0000, "code": "P00161", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 161", "not_due": 180.0000, "overdue": 2100.0000},
    "P00163": {"balance": 2850.0000, "code": "P00163", "credit": 0, "currency": "SDG", "d0_30": 300.00, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 750.0000, "name": "عميل أداء 163", "not_due": 900.0000, "overdue": 1950.0000},
    "P00176": {"balance": 2280.0000, "code": "P00176", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 176", "not_due": 180.0000, "overdue": 2100.0000},
    "P00209": {"balance": 2280.0000, "code": "P00209", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 209", "not_due": 180.0000, "overdue": 2100.0000},
    "P00220": {"balance": 285.0000, "code": "P00220", "credit": 0, "currency": "USD", "d0_30": 30.00, "d31_60": 90.0000, "d61_90": 0, "d90_plus": 75.0000, "name": "عميل أداء 220", "not_due": 90.0000, "overdue": 195.0000},
    "P00272": {"balance": 2280.0000, "code": "P00272", "credit": 0, "currency": "SDG", "d0_30": 1200.0000, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 0, "name": "عميل أداء 272", "not_due": 180.0000, "overdue": 2100.0000},
    "P00276": {"balance": 285.0000, "code": "P00276", "credit": 0, "currency": "USD", "d0_30": 90.0000, "d31_60": 0, "d61_90": 0, "d90_plus": 87.0000, "name": "عميل أداء 276", "not_due": 108.0000, "overdue": 177.0000},
    "P00279": {"balance": 2850.0000, "code": "P00279", "credit": 0, "currency": "SDG", "d0_30": 900.0000, "d31_60": 0, "d61_90": 0, "d90_plus": 870.0000, "name": "عميل أداء 279", "not_due": 1080.0000, "overdue": 1770.0000},
    "P00286": {"balance": 2850.0000, "code": "P00286", "credit": 0, "currency": "SDG", "d0_30": 300.00, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 750.0000, "name": "عميل أداء 286", "not_due": 900.0000, "overdue": 1950.0000},
    "P00292": {"balance": 2850.0000, "code": "P00292", "credit": 0, "currency": "SDG", "d0_30": 300.00, "d31_60": 900.0000, "d61_90": 0, "d90_plus": 750.0000, "name": "عميل أداء 292", "not_due": 900.0000, "overdue": 1950.0000}
  }
}$rec$::jsonb $$;

create or replace function tests.test_agp_04_rows_unchanged()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.agp_mixed('agp04@x.test'); c uuid := tests.tr_k(r, 'company'); v_codes text[]; g jsonb; u text;
begin
  select array_agg(k order by k collate "C") into v_codes from jsonb_object_keys(tests.agp_recorded() -> 'user') k;
  return next is(cardinality(v_codes), 20, '20 recorded customers');
  foreach u in array array['user', 'sc_u'] loop
    perform tests.as_user(tests.tr_k(r, u));
    g := public.report_ar_aging(c, '{"limit": 5000}'::jsonb);
    return next is(tests.agp_rows(g, v_codes), tests.agp_recorded() -> u, format('%s: the 20 rows equal the rows recorded before S6', u));
  end loop;
end $$;

-- ------------------------------------------------------------------ 05 the two heads of customer_open_items stay in step (fix round 1)
-- 20270113000018 writes the first part of the statement (cust, inv, led) twice: joins for the company pass, keyed lookups for one customer. The rule
-- must be the same: the company-wide rows = the rows of every customer asked alone, as multisets (except all, both ways), with no branch filter and
-- with MAIN + B. The fixture is agp_mixed (300 customers: USD, credit-only, branch-limited, named debits on SDG and USD customers) plus the shapes the
-- rewrite touched: opening lines with and without their own due date (N5, the company head's left join), a customer without payment terms (O38: a
-- null due date, sorted last), SDG lines on a USD customer (dr 0), a named settlement of an SDG opening line through the RPC, invoices in two branches.

-- rows of the company pass that the per-customer calls do not give, plus the reverse (0 = in step)
create or replace function tests.agp_drift(p_company uuid, p_branches uuid[])
returns int language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select count(*)::int from (
    (select o.* from private.customer_open_items(p_company, null, p_branches) o
     except all
     select o.* from public.customers cu cross join lateral private.customer_open_items(p_company, cu.id, p_branches) o where cu.company_id = p_company)
    union all
    (select o.* from public.customers cu cross join lateral private.customer_open_items(p_company, cu.id, p_branches) o where cu.company_id = p_company
     except all
     select o.* from private.customer_open_items(p_company, null, p_branches) o)) d);
end $$;

create or replace function tests.test_agp_05_heads_in_step()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.agp_mixed('agp05@x.test'); c uuid := tests.tr_k(r, 'company'); n uuid := tests.tr_k(r, 'n'); nu uuid := tests.tr_k(r, 'nu');
  v_main uuid := tests.tr_k(r, 'main'); v_b uuid := tests.tr_k(r, 'b'); v_acc uuid; od date; v_free uuid; op jsonb; l uuid[]; rc jsonb;
  v_mb uuid[]; pd date := tests.dd_pd();
begin
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.agp05@x.test');
  perform tests.add_member(c, v_acc, 'accountant', null);
  select f.start_date into od from public.fiscal_years f join public.companies co on co.id = f.company_id
   where f.company_id = c and f.start_date <= (now() at time zone co.timezone)::date and f.end_date >= (now() at time zone co.timezone)::date;
  v_mb := array[v_main, v_b];
  -- N5: an opening of the SDG customer n (terms 30): one line due on its own date, one without (opening date + 30)
  perform tests.as_user(v_acc);
  op := public.customer_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', n, 'branch_id', v_main,
          'lines', jsonb_build_array(jsonb_build_object('amount', 1000), jsonb_build_object('amount', 500, 'due_date', od + 60))));
  perform tests.as_postgres();
  select array_agg(x.id order by x.line_no) into l from public.journal_lines x where x.entry_id = (op ->> 'entry_id')::uuid and x.party_type = 'customer';
  -- O38: a customer without payment terms: an opening line and a ledger debit, both without a due date, and a credit on account
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_free := (public.customer_upsert(c, '{"name":"عميل بلا مدة أداء","currency":"SDG"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_user(v_acc);
  perform public.customer_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', v_free, 'branch_id', v_main,
                                                            'lines', '[{"amount": 700}]'::jsonb));
  perform tests.sal_post(c, v_b, v_free, pd, 200);
  perform tests.sal_post(c, v_main, v_free, pd, -150);
  -- a USD customer with SDG lines (dr 0, cr 0 in his currency) beside USD ones
  perform tests.sal_post(c, v_main, nu, pd, 100);
  perform tests.sal_post(c, v_b, nu, pd, -40);
  perform tests.sal_post_usd(c, v_main, nu, pd, 50);
  perform tests.sal_post_usd(c, v_b, nu, pd, -20);
  -- invoices of n in MAIN and B, then a receipt that NAMES the opening line due od + 60 (an SDG named debit through the RPC)
  perform tests.rcp_inv(r, n, 400);
  perform tests.rcp_inv_b(r, n, 250);
  rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, n, 300, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('debit_id', l[2], 'amount', 200)))));
  perform tests.as_postgres();
  -- the shapes are really there, on the company pass
  return next ok(exists (select 1 from private.customer_open_items(c, null, null) o where o.customer_id = n and o.kind = 'debit' and o.doc_id = l[2]
                                                                                 and o.due_date = od + 60 and o.amount = 500 and o.owed <= 300),
                 'company pass: the opening line due on its own date (N5, the left join), less its named 200');
  return next ok(exists (select 1 from private.customer_open_items(c, null, null) o where o.customer_id = n and o.doc_id = l[1] and o.due_date = od + 30),
                 '... and the line without one: opening date + 30');
  return next is((select count(*)::int from private.customer_open_items(c, null, null) o where o.customer_id = v_free and o.kind = 'debit' and o.due_date is null), 2,
                 'company pass: the customer without terms has two debits without a due date (O38)');
  return next ok(exists (select 1 from private.customer_open_items(c, null, null) o where o.customer_id = nu), 'company pass: the USD customer with SDG lines has items');
  -- the two heads agree
  return next is(tests.agp_drift(c, null), 0, 'company-wide rows = the per-customer rows combined (no branch filter)');
  return next is(tests.agp_drift(c, v_mb), 0, '... and with MAIN + B');
  return next is(tests.agp_drift(c, array[v_b]), 0, '... and with B alone');
end $$;
