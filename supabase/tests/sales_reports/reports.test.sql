-- T004 Task 9: the sales reports and the owner dashboard (migration 20270112000007): report_owner_dashboard, report_sales_summary,
-- report_item_profitability, report_shift_z. PRD 07 §10: «sales today» = today's posted invoices - today's returns; the month's net profit = the
-- net income of report_income_statement for the same period. Helpers: invoices.test.sql (tests.sinv_*), returns.test.sql (tests.sret_*),
-- receipts.test.sql (tests.srcp_*), sync.test.sql / shifts.test.sql (tests.pos_*).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.srep_call(r jsonb, p_user text, p_fn text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare o jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  execute format('select public.%I(%L::uuid, %L::jsonb)', p_fn, tests.tr_k(r, 'company'), p_filters) into o;
  return o;
end $$;

create or replace function tests.srep_err(r jsonb, p_user text, p_fn text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format('select public.%I(%L::uuid, %L::jsonb)', p_fn, tests.tr_k(r, 'company'), p_filters));
end $$;

-- the row of a summary / profitability result whose key is p_key
create or replace function tests.srep_row(o jsonb, p_key text)
returns jsonb language sql immutable as $$
  select x from jsonb_array_elements(o -> 'rows') x where x ->> 'key' = p_key limit 1 $$;

-- today and the first day of its month in the company time zone
create or replace function tests.srep_today(p_company uuid)
returns date language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select (now() at time zone c.timezone)::date from public.companies c where c.id = p_company);
end $$;

-- the day's figures: a cash sale of 2 A at 25, a credit sale of 1 A at 1,000, a cancelled sale of 1 A at 500, a return of 1 A from the cash sale
create or replace function tests.srep_day(r jsonb)
returns jsonb language plpgsql as $$
declare v_cash jsonb; v_credit uuid; v_cancel jsonb; v_ret jsonb;
begin
  v_cash := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 2, 25)));
  v_credit := tests.srcp_credit(r, tests.tr_k(r, 'cc'), 1000);
  v_cancel := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 500)));
  perform tests.sinv_cancel(r, 'user', (v_cancel ->> 'id')::uuid);
  v_ret := tests.sret_post(r, 'user', tests.sret_pl((v_cash ->> 'id')::uuid, jsonb_build_array(tests.sret_l(tests.sret_lid((v_cash ->> 'id')::uuid), 1)),
                                                    jsonb_build_array(tests.sinv_p('cash', 25))));
  return jsonb_build_object('cash', v_cash ->> 'id', 'credit', v_credit, 'cancelled', v_cancel ->> 'id', 'return', v_ret ->> 'id');
end $$;

-- ------------------------------------------------------------------ 01 the dashboard: sales today = posted invoices - returns; net profit = the income statement
create or replace function tests.test_srep_01_dashboard_figures()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('srep01@x.test'); c uuid := tests.tr_k(r, 'company'); d date := tests.srep_today(c);
  o jsonb; e jsonb; v_is jsonb; v_expected numeric;
begin
  perform tests.srep_day(r);
  perform tests.as_postgres();
  v_expected := (select coalesce(sum(total_base), 0) from public.sales_invoices where company_id = c and status = 'posted' and invoice_date = d)
              - (select coalesce(sum(total_base), 0) from public.sales_returns where company_id = c and return_date = d);

  o := tests.srep_call(r, 'user', 'report_owner_dashboard');
  return next is((o ->> 'sales_today')::numeric, v_expected, 'sales today = the day''s posted invoices - the day''s returns');
  return next is((o ->> 'sales_today')::numeric, 1025::numeric, '... 50 + 1,000 - 25 (the cancelled invoice is not a sale)');
  return next is((o ->> 'invoices_today')::int, 2, 'two posted invoices today');

  v_is := tests.srep_call(r, 'user', 'report_income_statement', jsonb_build_object('from', date_trunc('month', d)::date, 'to', d));
  return next is((o ->> 'net_profit_month')::numeric, (v_is -> 'totals' ->> 'net_income')::numeric,
                 'net profit of the month = the net income of the income statement for the same period');
  return next is((o -> 'profit_month' ->> 'revenue')::numeric, (v_is -> 'totals' ->> 'revenue')::numeric, '... with its revenue');
  return next is((o -> 'profit_month' ->> 'expense')::numeric, (v_is -> 'totals' ->> 'expense')::numeric, '... and its expenses');

  return next is((select (x ->> 'balance')::numeric from jsonb_array_elements(o -> 'receivables') x where x ->> 'currency' = 'SDG'), 1000::numeric,
                 'receivables: the credit invoice');
  return next is((select (x ->> 'today')::numeric from jsonb_array_elements(o -> 'branch_sales') x where x ->> 'branch_id' = r ->> 'main'), 1025::numeric,
                 'branch sales: the main branch sold 1,025 today');
  return next ok(jsonb_array_length(o -> 'recent') >= 3, 'the latest operations are listed');
  return next is((select string_agg(distinct x ->> 'kind', ' ') from jsonb_array_elements(o -> 'recent') x), 'sales_invoice sales_return',
                 '... invoices and returns (newest first; one transaction here, so one instant)');
  return next ok(o ? 'cash_balances' and o ? 'payables' and o ? 'low_stock_count' and o ? 'expiring_count' and o ? 'alerts', 'every block for the owner');
  return next ok(not (o::text ~ 'cost'), 'no cost key anywhere on the dashboard');

  -- the cashier: no sales, receivables, profit or cash; quantities only
  o := tests.srep_call(r, 'cash_u', 'report_owner_dashboard');
  return next ok(not (o ? 'sales_today') and not (o ? 'net_profit_month') and not (o ? 'receivables') and not (o ? 'cash_balances') and not (o ? 'recent'),
                 'a cashier sees no sales, profit, debts or cash figure (keys absent)');
  return next ok(o ? 'low_stock_count', '... the quantity counts only');

  -- a branch manager of B: his branch only
  o := tests.srep_call(r, 'bm_u', 'report_owner_dashboard');
  return next is((o ->> 'sales_today')::numeric, 0::numeric, 'a manager of branch B sees only B (nothing sold there)');
  return next is((o ->> 'net_profit_month')::numeric, 0::numeric, '... and the profit of B only (nothing there)');

  e := tests.srep_err(r, 'user', 'report_owner_dashboard', '{"foo": 1}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"unknown_key","key":"foo"}]'::jsonb, 'an unknown filter key');
end $$;

-- ------------------------------------------------------------------ 02 low stock, expiry and alerts on the dashboard
create or replace function tests.test_srep_02_dashboard_counts_and_alerts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('srep02@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb;
begin
  o := tests.srep_call(r, 'user', 'report_owner_dashboard');
  return next is((o ->> 'low_stock_count')::int, 0, 'no item under its minimum');
  perform tests.as_postgres();
  update public.items set min_stock = 1000 where id = tests.tr_k(r, 'a');
  update public.exchange_rates set effective_at = now() - interval '3 days' where company_id = c;
  o := tests.srep_call(r, 'user', 'report_owner_dashboard');
  return next is((o ->> 'low_stock_count')::int, 1, 'A (100 < 1,000) is short');
  return next ok(exists (select 1 from jsonb_array_elements(o -> 'alerts') x where x ->> 'code' = 'fx_stale'), 'a rate older than a day is an alert');
end $$;

-- ------------------------------------------------------------------ 03 the sales summary by every dimension
create or replace function tests.test_srep_03_sales_summary()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('srep03@x.test'); c uuid := tests.tr_k(r, 'company'); d date := tests.srep_today(c); o jsonb; e jsonb; g text;
begin
  perform tests.srep_day(r);
  o := tests.srep_call(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', 'day'));
  return next is(o -> 'totals', '{"invoices": 2, "sales": 1050, "returns": 25, "net": 1025}'::jsonb, 'totals: 2 invoices, 1,050 sold, 25 returned, 1,025 net');
  return next is((tests.srep_row(o, d::text) ->> 'net')::numeric, 1025::numeric, 'by day: today''s net');

  foreach g in array array['branch', 'cashier', 'item', 'category', 'customer', 'payment_method'] loop
    o := tests.srep_call(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', g));
    return next is((select sum((x ->> 'net')::numeric) from jsonb_array_elements(o -> 'rows') x), 1025::numeric, 'by ' || g || ': the rows add up to the net');
  end loop;

  o := tests.srep_call(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', 'item'));
  return next is(tests.srep_row(o, r ->> 'a') - 'label' - 'key' - 'code', '{"qty": 2, "invoices": 2, "sales": 1050, "returns": 25, "net": 1025}'::jsonb,
                 'by item: A sold 3, returned 1 (qty net of returns), 1,025 net');
  o := tests.srep_call(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', 'payment_method'));
  return next is((tests.srep_row(o, 'credit') ->> 'net')::numeric, 1000::numeric, 'by payment method: 1,000 on credit');
  return next is((tests.srep_row(o, 'cash') ->> 'net')::numeric, 25::numeric, '... 50 cash less the 25 refunded');
  o := tests.srep_call(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', 'customer'));
  return next is((tests.srep_row(o, r ->> 'cc') ->> 'sales')::numeric, 1000::numeric, 'by customer: the credit customer bought 1,000');

  o := tests.srep_call(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', 'day', 'from', d + 1, 'to', d + 1));
  return next is(o -> 'rows', '[]'::jsonb, 'another day: nothing');

  e := tests.srep_err(r, 'cash_u', 'report_sales_summary', jsonb_build_object('group_by', 'day'));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier does not read the sales summary');
  e := tests.srep_err(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', 'colour'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"group_by","code":"invalid"}]'::jsonb, 'an unknown grouping');
  e := tests.srep_err(r, 'user', 'report_sales_summary', jsonb_build_object('from', d, 'to', d - 1));
  return next is(e -> 'detail' -> 'errors', '[{"field":"from","code":"after_to"}]'::jsonb, 'from after to');
  o := tests.srep_call(r, 'bm_u', 'report_sales_summary', jsonb_build_object('group_by', 'day'));
  return next is((o -> 'totals' ->> 'net')::numeric, 0::numeric, 'a manager of branch B: nothing sold in B');
end $$;

-- ------------------------------------------------------------------ 04 item profitability: reports.profit.view, cost of the moves
create or replace function tests.test_srep_04_item_profitability()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('srep04@x.test'); o jsonb; e jsonb; x jsonb;
begin
  perform tests.srep_day(r);
  o := tests.srep_call(r, 'user', 'report_item_profitability');
  x := tests.srep_row(o, r ->> 'a');
  return next is((x ->> 'qty')::numeric, 2::numeric, 'A: 3 sold - 1 returned');
  return next is((x ->> 'sales')::numeric, 1025::numeric, '... net sales 1,025');
  return next is((x ->> 'cost')::numeric, 20::numeric, '... cost 2 x 10 (the return brought one back at its cost)');
  return next is((x ->> 'margin')::numeric, 1005::numeric, '... margin 1,005');
  return next is((x ->> 'margin_pct')::numeric, 98.05::numeric, '... 98.05%');
  return next is((o -> 'totals') - 'margin_pct', '{"sales": 1025, "cost": 20, "margin": 1005}'::jsonb, 'totals');

  e := tests.srep_err(r, 'cash_u', 'report_item_profitability');
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier sees no profitability');
  o := tests.srep_call(r, 'bm_u', 'report_item_profitability');
  return next is(o -> 'rows', '[]'::jsonb, 'a manager of branch B: nothing sold in B');
end $$;

-- ------------------------------------------------------------------ 05 the Z report of a POS shift on the server
create or replace function tests.test_srep_05_shift_z()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('srep05@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; v_shift uuid; o jsonb; e jsonb;
begin
  s := tests.pos_shift(r, 't1', 10000);
  v_shift := (s ->> 'client_uuid')::uuid;
  perform tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object(
    'shifts', jsonb_build_array(s),
    'cash_movements', jsonb_build_array(
       jsonb_build_object('client_uuid', gen_random_uuid(), 'shift_client_uuid', v_shift, 'kind', 'in', 'amount', 1000, 'reason', 'فكة', 'created_at', now(),
                          'counter_account_id', r ->> 'bank_acc'),                                   -- fix wave 2 (E2-I3): a movement names its counter account
       jsonb_build_object('client_uuid', gen_random_uuid(), 'shift_client_uuid', v_shift, 'kind', 'out', 'amount', 500, 'reason', 'مصروف', 'created_at', now(),
                          'counter_account_id', r ->> 'exp')),
    'invoices', jsonb_build_array(
       tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 5000)), 5000, null, jsonb_build_object('shift_client_uuid', v_shift)),
       tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 4000)), 4000,
                     jsonb_build_array(jsonb_build_object('method', 'bank', 'amount', 4000, 'currency', 'SDG', 'reference', 'TRX-1')),
                     jsonb_build_object('shift_client_uuid', v_shift))),
    'shift_closes', jsonb_build_array(jsonb_build_object('shift_client_uuid', v_shift, 'closed_at', now(), 'counted_cash', 15000, 'expected_cash', 15500))));

  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.report_shift_z(c, v_shift);
  return next is(o ->> 'status', 'closed', 'the shift is closed');
  return next is((o ->> 'invoices')::int, 2, 'two invoices');
  return next is((o ->> 'total')::numeric, 9000::numeric, 'total 9,000');
  return next is((select (x ->> 'amount')::numeric from jsonb_array_elements(o -> 'by_method') x where x ->> 'method' = 'bank'), 4000::numeric, 'bank 4,000');
  return next is((o ->> 'opening')::numeric, 10000::numeric, 'opening 10,000');
  return next is(((o ->> 'cash_in')::numeric, (o ->> 'cash_out')::numeric), (1000::numeric, 500::numeric), 'cash in 1,000, out 500');
  return next is((o ->> 'expected_cash')::numeric, 15500::numeric, 'expected 10,000 + 5,000 + 1,000 - 500');
  return next is((o ->> 'counted_cash')::numeric, 15000::numeric, 'counted 15,000');
  return next is((o ->> 'difference')::numeric, -500::numeric, 'short by 500');
  perform tests.as_postgres();
  return next is((o ->> 'expected_cash')::numeric, (select expected_cash from public.pos_shifts where id = v_shift), '... the figure the close stored');

  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((public.report_shift_z(c, v_shift) ->> 'total')::numeric, 9000::numeric, 'the owner reads it too');
  e := tests.inv_err(format('select public.report_shift_z(%L, %L)', c, v_shift));
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  e := tests.inv_err(format('select public.report_shift_z(%L, %L)', c, v_shift));
  return next is(e ->> 'code', 'NOT_FOUND', 'a manager of another branch does not see the shift');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.report_shift_z(%L, %L)', c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown shift');
end $$;

-- ------------------------------------------------------------------ 07 payables and cost confidentiality R20 (fix wave 1, E1 I-6)
create or replace function tests.test_srep_07_payables_cost_restricted()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('srep07@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb;
begin
  -- the branch manager keeps reports.profit.view but loses inventory.cost.view (a company role override)
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false)
  on conflict do nothing;
  -- a plain AP entry in branch B (no cost-sensitive line, not restricted): Dr sales / Cr ap 1,000
  perform private.post_journal(c, tests.tr_k(r, 'b'), tests.srep_today(c), 'test_sales', gen_random_uuid(), 'ap plain',
    jsonb_build_array(jsonb_build_object('account_key', 'sales', 'debit', 1000),
                      jsonb_build_object('account_key', 'ap', 'credit', 1000, 'party_type', 'supplier', 'party_id', tests.party(c, 'supplier'))));
  o := tests.srep_call(r, 'bm_u', 'report_owner_dashboard');
  return next is((o ->> 'payables')::numeric, 1000::numeric, 'a profit viewer without cost.view sees payables while no AP line carries cost');
  -- an opening-style stock purchase in B: Dr inventory / Cr ap 5,000 (a RESTRICTED entry: it carries stock cost)
  perform tests.as_postgres();
  perform private.post_journal(c, tests.tr_k(r, 'b'), tests.srep_today(c), 'test_sales', gen_random_uuid(), 'stock on credit',
    jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', 5000),
                      jsonb_build_object('account_key', 'ap', 'credit', 5000, 'party_type', 'supplier', 'party_id', tests.party(c, 'supplier'))));
  o := tests.srep_call(r, 'bm_u', 'report_owner_dashboard');
  return next ok(not (o ? 'payables'), 'with a restricted AP line in his branches the payables block is ABSENT (it would show the stock value)');
  return next ok(o ? 'net_profit_month', '... the rest of his profit blocks stay');
  o := tests.srep_call(r, 'user', 'report_owner_dashboard');
  return next is((o ->> 'payables')::numeric, 6000::numeric, 'the owner (cost.view) sees every payable: 6,000');
end $$;
