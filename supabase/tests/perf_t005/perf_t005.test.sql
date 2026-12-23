-- T005 Task 13 (migration 20270120000014_perf_t005_indexes): what the year of data (supabase/perf/seed_large.sql, scripts/perf-check.ts) showed,
-- proved on a small fixture. Plans: EXPLAIN (FORMAT JSON) as postgres with enable_seqscan and enable_sort off, so the planner must take an
-- index that serves the filter AND the order when one exists (on a handful of rows it would otherwise scan and sort): the test fails when
-- the index is missing or no longer serves the query.
--   pf_01 the indexes of 000014: sales_invoices (company_id, posted_at desc nulls last), purchase_invoices (company_id, created_at desc), and
--         stock_moves_source_idx widened with include (move_type, item_id, id); no second index on the same stock_moves keys
--   pf_02 the sales invoices list (src/features/sales/repository.ts: posted, newest posted first, limit) is read in index order, no sort
--   pf_03 the purchase invoices list (src/features/purchases/repository.ts: newest created first, limit) likewise
--   pf_04 the sale moves of a set of invoices (report_item_profitability, report_owner_dashboard) come from the source index alone
--   pf_05 the cost-confidentiality probe of report_general_ledger / private.report_ledger / report_interbranch reads the journal lines of
--         the caller's company only (it read every company's lines whole in a hashed subplan); a restricted member's ledger is unchanged
--   pf_07 (fix round 1) private.report_ledger plans each call with its values (plan_cache_mode = force_custom_plan), and a sixth call in a
--         session (past PL/pgSQL's switch to a generic plan) returns what the first did
--   pf_06 TRD 07 §2.2 and §3.2 cover the T005 tables: RLS enabled and forced, a company_id-led index, every foreign key indexed
-- Helpers: tests.create_company_fixture / give_chart (_helpers.sql), tests.cc_* (accounting/cost_confidentiality.test.sql).

-- the JSON plan of p_sql (as postgres, the planner kept off sequential scans and explicit sorts)
create or replace function tests.pf_plan(p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  set local enable_seqscan = off;
  set local enable_sort = off;
  execute 'explain (format json, costs off) ' || p_sql into v;
  reset enable_seqscan;
  reset enable_sort;
  return v;
end $$;

-- the node types and index names of a plan, flattened ("Limit", "Index Scan:sales_invoices_posted_idx", ...)
create or replace function tests.pf_nodes(p_plan jsonb)
returns text[] language sql immutable as $$
  with recursive n(x) as (
    select p_plan -> 0 -> 'Plan'
    union all
    select c from n cross join lateral jsonb_array_elements(coalesce(n.x -> 'Plans', '[]'::jsonb)) c)
  select array_agg((x ->> 'Node Type') || coalesce(':' || (x ->> 'Index Name'), '')) from n
$$;

-- ------------------------------------------------------------------ 01 the indexes
create or replace function tests.test_pf_01_indexes()
returns setof text language plpgsql as $$
begin
  return next is((select pg_get_indexdef(indexrelid) from pg_index where indexrelid = to_regclass('public.sales_invoices_posted_idx')),
    'CREATE INDEX sales_invoices_posted_idx ON public.sales_invoices USING btree (company_id, posted_at DESC NULLS LAST)',
    'sales_invoices (company_id, posted_at desc nulls last): the list''s order');
  return next is((select pg_get_indexdef(indexrelid) from pg_index where indexrelid = to_regclass('public.purchase_invoices_created_idx')),
    'CREATE INDEX purchase_invoices_created_idx ON public.purchase_invoices USING btree (company_id, created_at DESC)',
    'purchase_invoices (company_id, created_at desc): the list''s order');
  return next is((select pg_get_indexdef(indexrelid) from pg_index where indexrelid = to_regclass('public.stock_moves_source_idx')),
    'CREATE INDEX stock_moves_source_idx ON public.stock_moves USING btree (company_id, source_type, source_id) INCLUDE (move_type, item_id, id)',
    'stock_moves_source_idx keeps its keys and covers move_type, item_id and id');
  return next is((select count(*)::int from pg_index i where i.indrelid = 'public.stock_moves'::regclass
                     and (select array_agg(a.attname::text order by k.o) from unnest(i.indkey) with ordinality k(n, o)
                           join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.n where k.o <= i.indnkeyatts)
                         = array['company_id', 'source_type', 'source_id']),
    1, 'one index on the stock_moves source keys (the covering one replaced the plain one)');
end $$;

-- ------------------------------------------------------------------ 02 / 03 the document lists
create or replace function tests.test_pf_02_sales_list_in_index_order()
returns setof text language plpgsql as $$
declare c uuid := tests.create_company_fixture(tests.create_user('pf02@x.test'), 1); v text[];
begin
  v := tests.pf_nodes(tests.pf_plan(format($q$select id, number, status, customer_id, invoice_date, total, balance_due from public.sales_invoices
         where company_id = %L and status <> 'draft' order by posted_at desc nulls last limit 100$q$, c)));
  return next ok('Index Scan:sales_invoices_posted_idx' = any (v), 'the sales list reads sales_invoices_posted_idx: ' || array_to_string(v, ', '));
  return next ok(not ('Sort' = any (v)), 'no sort of the company''s invoices before the limit');
end $$;

create or replace function tests.test_pf_03_purchase_list_in_index_order()
returns setof text language plpgsql as $$
declare c uuid := tests.create_company_fixture(tests.create_user('pf03@x.test'), 1); v text[];
begin
  v := tests.pf_nodes(tests.pf_plan(format($q$select id, number, status, supplier_id, supplier_invoice_no, invoice_date, currency, total, balance_due,
         created_at from public.purchase_invoices where company_id = %L and status <> 'draft' order by created_at desc limit 100$q$, c)));
  return next ok('Index Scan:purchase_invoices_created_idx' = any (v), 'the purchase list reads purchase_invoices_created_idx: ' || array_to_string(v, ', '));
  return next ok(not ('Sort' = any (v)), 'no sort of the company''s invoices before the limit');
end $$;

-- ------------------------------------------------------------------ 04 the sale moves of a set of invoices
create or replace function tests.test_pf_04_sale_moves_from_the_index()
returns setof text language plpgsql as $$
declare c uuid := tests.create_company_fixture(tests.create_user('pf04@x.test'), 1); v text[];
begin
  -- what report_item_profitability's third arm (and the dashboard's month) reads of the moves of its invoices: the move type it filters
  -- on, the item it groups by and the id it joins the costs on. (The move_type filter itself is left out here: on an empty table the
  -- planner prefers the small partial stock_moves_sale_idx, which on a year of data it does not.)
  -- The table is made new for this test (undone with it): the choice between this index and a plain scan of another rests on how many of the
  -- table's pages are known to be all-visible, and what earlier bundles left there changes when autovacuum passes. Analyzed and not yet
  -- vacuumed, the test failed by chance (T008).
  truncate public.stock_moves cascade;
  v := tests.pf_nodes(tests.pf_plan(format($q$select m.item_id, m.id, m.move_type from public.stock_moves m
         where m.company_id = %L and m.source_type = 'sales_invoice' and m.source_id = any (array[gen_random_uuid(), gen_random_uuid()])$q$, c)));
  return next ok('Index Only Scan:stock_moves_source_idx' = any (v), 'read from stock_moves_source_idx alone (no heap visit per move): ' || array_to_string(v, ', '));
end $$;

-- ------------------------------------------------------------------ 05 the cost-confidentiality probe stays inside the company
create or replace function tests.test_pf_05_cc_probe_company_scoped()
returns setof text language plpgsql as $$
declare f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; r jsonb; v_flt text; fn text;
begin
  -- the rows are the same either way (the assertions below), so the only regression guard for the company-bound form is the text:
  -- every probe of restricted entries in these bodies names the company parameter, none the outer line's company (fix round 1, m8:
  -- a pattern over the probe, not one exact string)
  foreach fn in array array['public.report_general_ledger(uuid,jsonb)', 'private.report_ledger(uuid,uuid[],date,date,boolean,uuid[],text[],boolean,boolean)',
                            'public.report_interbranch(uuid,jsonb)'] loop
    return next ok(pg_get_functiondef(fn::regprocedure) ~ 'c\.company_id = p_company(_id)?\M[^;]*c\.entry_id = l\.entry_id'
                   and pg_get_functiondef(fn::regprocedure) !~ 'c\.company_id = l\.company_id\s+and\s+c\.entry_id = l\.entry_id',
      fn || ': the probe of restricted entries is bound to the company parameter');
  end loop;
  -- the ledger a restricted member reads is the one test_cc_07 proves (plain 200 and 5119 -31 visible; the mixed entry omitted)
  v_flt := format($q$jsonb_build_object('account_id', %L, 'from', %L, 'to', %L)$q$, f ->> 'cash', tests.cc_year('jan1'), tests.cc_year('dec31'));
  r := tests.cc_rpc(tests.cc_u(f, 'bm'), format('select public.report_general_ledger(%L, %s)', c, v_flt));
  return next is(r -> 'closing_balance', '169'::jsonb, 'restricted branch manager: cash closes at 200 - 31 (the restricted entry stays out)');
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, '... and is told lines were omitted');
  r := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.report_general_ledger(%L, %s)', c, v_flt));
  return next is(r -> 'closing_balance', '269'::jsonb, 'owner: every line (200 - 31 + 100)');
  -- the trial-balance / statements helper, as the owner and as the restricted branch manager (claims only: private is not callable by
  -- authenticated): the restricted entry's cash debit (100) is in the owner's sum only
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  return next is((select sum(x.mov_dr) from private.report_ledger(c, array[(f ->> 'b')::uuid], tests.cc_year('jan1'), tests.cc_year('dec31'), false,
                   array[(f ->> 'cash')::uuid], null, false, false) x), 300::numeric, 'report_ledger, owner: cash debits 200 + 100');
  perform tests.set_claims(tests.cc_u(f, 'bm'));
  return next is((select sum(x.mov_dr) from private.report_ledger(c, array[(f ->> 'b')::uuid], tests.cc_year('jan1'), tests.cc_year('dec31'), false,
                   array[(f ->> 'cash')::uuid], null, false, false) x), 200::numeric, 'report_ledger, restricted manager: 200 (the restricted entry out)');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 06 TRD 07 §2.2 / §3.2 cover the T005 tables
create or replace function tests.test_pf_06_trd07_covers_t005_tables()
returns setof text language plpgsql as $$
declare
  t text;
  v_tables text[] := array['suppliers', 'supplier_openings', 'supplier_opening_lines', 'purchase_orders', 'purchase_order_lines', 'purchase_invoices',
    'purchase_invoice_lines', 'purchase_invoice_extra_costs', 'purchase_returns', 'purchase_return_lines', 'departments', 'employees',
    'employee_salary', 'employee_components', 'pay_components', 'attendance_days', 'leave_types', 'leave_balances', 'employee_advances',
    'advance_installments', 'hr_settings', 'payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines',
    'subscription_requests', 'company_credit_movements'];
begin
  foreach t in array v_tables loop
    return next ok((select c.relrowsecurity and c.relforcerowsecurity from pg_class c where c.oid = ('public.' || t)::regclass),
                   t || ': RLS enabled and forced (invariant 01)');
    return next ok(exists (select 1 from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
                            where i.indrelid = ('public.' || t)::regclass and i.indpred is null and a.attname = 'company_id'),
                   t || ': an index led by company_id (invariant 04)');
    return next is((select string_agg(con.conname, ', ') from pg_constraint con
                     where con.conrelid = ('public.' || t)::regclass and con.contype = 'f'
                       and not exists (select 1 from pg_index i where i.indrelid = con.conrelid and i.indpred is null
                                         and (string_to_array(i.indkey::text, ' ')::int2[])[1:cardinality(con.conkey)] = con.conkey)),
                   null, t || ': every foreign key has an index led by its columns (invariant 03)');
  end loop;
end $$;

-- ------------------------------------------------------------------ 07 the ledger keeps custom plans
create or replace function tests.test_pf_07_report_ledger_custom_plans()
returns setof text language plpgsql as $$
declare f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; v_first numeric; v numeric;
begin
  return next ok((select 'plan_cache_mode=force_custom_plan' = any (p.proconfig) and 'search_path=""' = any (p.proconfig)
                    from pg_proc p where p.oid = 'private.report_ledger(uuid,uuid[],date,date,boolean,uuid[],text[],boolean,boolean)'::regprocedure),
    'private.report_ledger: plan_cache_mode = force_custom_plan, search_path kept');
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  for i in 1 .. 7 loop
    select sum(x.mov_dr) into v from private.report_ledger(c, array[(f ->> 'b')::uuid], tests.cc_year('jan1'), tests.cc_year('dec31'), false,
                                                             array[(f ->> 'cash')::uuid], null, false, false) x;
    v_first := coalesce(v_first, v);
  end loop;
  perform tests.as_postgres();
  return next is(v, v_first, 'the seventh call in the session returns what the first did');
end $$;
