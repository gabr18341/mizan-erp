-- T7-D (migration 20270122000006): public.alerts_counts(company, {branch_ids?}) - the counts behind the in-app alerts bell, each gated by
-- the right of the page it links to and scoped to the caller's branches (narrowed, never widened, by branch_ids). Counts only: no amount, no
-- cost, no name.
--   alr_00 the function: volatile, security definer, search_path '', not for anon; the rate rule; a non-member is refused
--   alr_01 the counts equal the reports' rows in the same scope: report_low_stock, report_expiry (each item's own expiry_alert_days), and
--          the rows of report_ar_aging / report_ap_aging whose overdue > 0
--   alr_02 a cashier (pos.use only): low_stock and expiry, no ar_overdue and no ap_overdue
--   alr_03 a branch manager given purchases.payment.post reads ap_overdue; once inventory.cost.view is taken from the role: no ap_overdue
--   alr_04 a member limited to branch B counts B only; branch_ids naming a branch he does not cover never widens his scope
--   alr_05 no amount key; only the known keys
--   alr_06 an unknown filter key or a bad branch_ids => VALIDATION_FAILED; the 31st call in a minute => RATE_LIMITED
-- Helpers: purchases_orders/orders.test.sql (tests.po_new = tests.sinv_new + suppliers s1, s2), inventory (tests.tr_*, tests.stk_batch,
-- tests.inv_err, tests.inv_item), inventory/stock_vouchers_dates.test.sql (tests.dd_today, tests.dd_cover).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- The fixture, t = today (company time):
--   low stock: A1 min 1000 company-wide (about 100 in W) => an 'item' row for a whole-company caller; C1 min 5 in WB (none there) => a
--              'warehouse' row in branch B
--   expiry:    T1 batch E1 in W expiring t + 3 (within the default 30 days), batch E2 in WB expired t - 2
--   AR:        cc (30 days) owes an invoice of t - 40 in the main branch (overdue); cb (30 days) one of t - 40 in WB (overdue);
--              cn owes one of today (not due)
--   AP:        s1 (30 days) is owed an invoice of t - 40 in W (overdue); s3 (30 days) one of t - 40 in WB (overdue); s4 one of today
create or replace function tests.alr_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.po_new(p_email); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); t date := tests.dd_today();
  v_s uuid; v_cb uuid; v_cn uuid; v_s3 uuid; v_s4 uuid; v_e1 uuid; v_e2 uuid; v_acc uuid;
begin
  perform tests.dd_cover(c, t - 60);
  -- low stock
  update public.items set min_stock = 1000 where id = tests.tr_k(r, 'a');
  insert into public.item_warehouse_settings (company_id, item_id, warehouse_id, min_stock) values (c, tests.tr_k(r, 'ci'), tests.tr_k(r, 'wb'), 5);
  -- expiry
  v_e1 := tests.stk_batch(c, tests.tr_k(r, 't'), 'E1', t + 3);
  v_e2 := tests.stk_batch(c, tests.tr_k(r, 't'), 'E2', t - 2);
  perform tests.tr_stock(r, 'w', 't', 4, 10, v_e1);
  perform tests.tr_stock(r, 'wb', 't', 2, 10, v_e2);
  -- AR / AP parties, a service item to sell
  perform tests.as_user(o);
  v_s := (public.item_upsert(c, tests.inv_item('S1', tests.tr_k(r, 'piece'), '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  v_cb := (public.customer_upsert(c, '{"name":"عميل ب","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_cn := (public.customer_upsert(c, '{"name":"عميل جديد","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  perform public.supplier_upsert(c, jsonb_build_object('id', r ->> 's1', 'payment_terms_days', 30));
  v_s3 := (public.supplier_upsert(c, '{"name":"مورد ب","currency":"SDG","payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_s4 := (public.supplier_upsert(c, '{"name":"مورد جديد","currency":"SDG","payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  r := r || jsonb_build_object('s', v_s, 'cb', v_cb, 'cn', v_cn, 's3', v_s3, 's4', v_s4);
  perform tests.alr_sell(r, 'cc', 'w', t - 40);
  perform tests.alr_sell(r, 'cb', 'wb', t - 40);
  perform tests.alr_sell(r, 'cn', 'w', t);
  perform tests.alr_buy(r, 's1', 'w', t - 40);
  perform tests.alr_buy(r, 's3', 'wb', t - 40);
  perform tests.alr_buy(r, 's4', 'w', t);
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.' || p_email);
  perform tests.add_member(c, v_acc, 'accountant', null);
  return r || jsonb_build_object('acc_u', v_acc);
end $$;

-- a posted credit sale of one service unit (100) to customer key p_cust from warehouse key p_wh, dated p_date
create or replace function tests.alr_sell(r jsonb, p_cust text, p_wh text, p_date date)
returns void language plpgsql as $$
begin
  perform tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', jsonb_build_object('warehouse_id', r ->> p_wh, 'customer_id', r ->> p_cust,
            'invoice_date', p_date, 'lines', jsonb_build_array(tests.sinv_l(tests.tr_k(r, 's'), 1, 100)),
            'payments', jsonb_build_array(tests.sinv_p('credit', 100)))));
end $$;

-- a posted purchase invoice of one A1 at 10 from supplier key p_sup into warehouse key p_wh, dated p_date (due: + the supplier's 30 days)
create or replace function tests.alr_buy(r jsonb, p_sup text, p_wh text, p_date date)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v_id uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_id := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> p_wh, 'supplier_id', r ->> p_sup, 'invoice_date', p_date,
            'lines', jsonb_build_array(jsonb_build_object('item_id', r ->> 'a', 'qty', 1, 'unit_cost', 10)))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v_id, gen_random_uuid());
end $$;

-- alerts_counts as the member of key p_user
create or replace function tests.alr(r jsonb, p_user text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.alerts_counts(tests.tr_k(r, 'company'), p_filters);
end $$;

-- the counts of a result, without as_of
create or replace function tests.alr_c(p jsonb)
returns jsonb language sql immutable as $$ select p - 'as_of' $$;

-- the rows of an aging report whose overdue > 0
create or replace function tests.alr_overdue(p_report jsonb)
returns int language sql immutable as $$
  select count(*)::int from jsonb_array_elements(p_report -> 'rows') x where (x ->> 'overdue')::numeric > 0 $$;

-- ------------------------------------------------------------------ 00 the function
create or replace function tests.test_alr_00_function()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr00@x.test'); v_out uuid := tests.create_user('alr00.out@x.test'); e jsonb;
begin
  return next is((select p.provolatile::text from pg_proc p where p.oid = 'public.alerts_counts(uuid, jsonb)'::regprocedure), 'v',
                 'volatile (the rate-limit hook counts it)');
  return next ok((select p.prosecdef from pg_proc p where p.oid = 'public.alerts_counts(uuid, jsonb)'::regprocedure), 'security definer');
  return next ok((select p.proconfig @> array['search_path=""'] and p.proconfig @> array['statement_timeout=10s']
                    from pg_proc p where p.oid = 'public.alerts_counts(uuid, jsonb)'::regprocedure), 'search_path empty, statement_timeout 10s');
  return next ok(not has_function_privilege('anon', 'public.alerts_counts(uuid, jsonb)', 'execute'), 'anon cannot execute it');
  return next ok(has_function_privilege('authenticated', 'public.alerts_counts(uuid, jsonb)', 'execute'), 'authenticated can');
  return next is((select row(r2.key_type, r2.max_hits, r2.window_seconds)::text from private.rate_limit_rules r2 where r2.scope = 'rpc:alerts_counts'),
                 '(user,30,60)', 'the rule rpc:alerts_counts: 30 a minute per user');
  perform tests.as_user(v_out);
  e := tests.inv_err(format($q$select public.alerts_counts(%L, '{}'::jsonb)$q$, tests.tr_k(r, 'company')));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a non-member is refused');
end $$;

-- ------------------------------------------------------------------ 01 the counts are the reports' rows
create or replace function tests.test_alr_01_same_as_reports()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr01@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; f jsonb;
begin
  o := tests.alr(r, 'user');
  return next is(tests.alr_c(o), '{"low_stock":2,"expiry":2,"ar_overdue":2,"ap_overdue":2}'::jsonb, 'the owner: every key, the whole company');
  return next ok((o ->> 'as_of')::timestamptz is not null, 'as_of is a timestamp');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((o ->> 'low_stock')::int, jsonb_array_length(public.report_low_stock(c) -> 'rows'), 'low_stock = report_low_stock rows (both levels)');
  return next is((o ->> 'expiry')::int, jsonb_array_length(public.report_expiry(c) -> 'rows'), 'expiry = report_expiry rows (own days, expired included)');
  return next is((o ->> 'ar_overdue')::int, tests.alr_overdue(public.report_ar_aging(c)), 'ar_overdue = report_ar_aging rows with overdue > 0');
  return next is((o ->> 'ap_overdue')::int, tests.alr_overdue(public.report_ap_aging(c)), 'ap_overdue = report_ap_aging rows with overdue > 0');
  -- the same equalities for one branch, through branch_ids
  f := jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b'));
  o := tests.alr(r, 'user', f);
  return next is(tests.alr_c(o), '{"low_stock":1,"expiry":1,"ar_overdue":1,"ap_overdue":1}'::jsonb, 'branch_ids [B]: B only');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((o ->> 'low_stock')::int, jsonb_array_length(public.report_low_stock(c, f) -> 'rows'), '... low_stock = the report for B');
  return next is((o ->> 'expiry')::int, jsonb_array_length(public.report_expiry(c, f) -> 'rows'), '... expiry = the report for B');
  return next is((o ->> 'ar_overdue')::int, tests.alr_overdue(public.report_ar_aging(c, f)), '... ar_overdue = the aging for B');
  return next is((o ->> 'ap_overdue')::int, tests.alr_overdue(public.report_ap_aging(c, f)), '... ap_overdue = the aging for B');
  -- a debt paid: the count follows
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc',
            'cash_account_id', r ->> 'box', 'amount', 100, 'currency', 'SDG'));
  o := tests.alr(r, 'user');
  return next is((o ->> 'ar_overdue')::int, 1, 'cc pays his debt: ar_overdue 1');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((o ->> 'ar_overdue')::int, tests.alr_overdue(public.report_ar_aging(c)), '... still the aging''s count');
end $$;

-- ------------------------------------------------------------------ 02 a cashier
create or replace function tests.test_alr_02_cashier()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr02@x.test'); o jsonb;
begin
  o := tests.alr(r, 'cash_u');
  return next is(tests.alr_c(o), '{"low_stock":2,"expiry":2}'::jsonb, 'a cashier (pos.use): the stock counts only');
  return next ok(not (o ? 'ar_overdue'), '... no ar_overdue (no sales.customers.view)');
  return next ok(not (o ? 'ap_overdue'), '... no ap_overdue');
  -- a role with nothing of the four: as_of alone
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (tests.tr_k(r, 'company'), 'cashier', 'pos.use', false);
  o := tests.alr(r, 'cash_u');
  return next is(tests.alr_c(o), '{}'::jsonb, 'pos.use taken from the cashiers: no key at all');
end $$;

-- ------------------------------------------------------------------ 03 ap_overdue needs a purchases right AND inventory.cost.view
create or replace function tests.test_alr_03_ap_needs_cost()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr03@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb;
begin
  o := tests.alr(r, 'mgr_u');
  return next ok(not (o ? 'ap_overdue'), 'a branch manager (no purchases.payment.post, no purchases.suppliers.manage): no ap_overdue');
  return next ok(o ? 'ar_overdue', '... ar_overdue (sales.customers.view)');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.payment.post', true);
  o := tests.alr(r, 'mgr_u');
  return next is((o ->> 'ap_overdue')::int, 2, 'given purchases.payment.post: ap_overdue');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  o := tests.alr(r, 'mgr_u');
  return next ok(not (o ? 'ap_overdue'), 'inventory.cost.view taken from the role: no ap_overdue');
  return next ok(o ? 'low_stock' and o ? 'ar_overdue', '... the other keys stay');
  -- the accountant (both rights) reads it
  o := tests.alr(r, 'acc_u');
  return next is(tests.alr_c(o), '{"low_stock":2,"expiry":2,"ar_overdue":2,"ap_overdue":2}'::jsonb, 'an accountant of every branch: every key');
end $$;

-- ------------------------------------------------------------------ 04 branch scope
create or replace function tests.test_alr_04_branch_scope()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr04@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb;
begin
  o := tests.alr(r, 'bm_u');
  return next is(tests.alr_c(o), '{"low_stock":1,"expiry":1,"ar_overdue":1}'::jsonb,
                 'a branch manager of B: C1 in WB (no company-level row), E2 in WB, cb''s debt in B');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((o ->> 'low_stock')::int, jsonb_array_length(public.report_low_stock(c) -> 'rows'), '... = his report_low_stock');
  return next is((o ->> 'expiry')::int, jsonb_array_length(public.report_expiry(c) -> 'rows'), '... = his report_expiry');
  return next is((o ->> 'ar_overdue')::int, tests.alr_overdue(public.report_ar_aging(c)), '... = his aging');
  o := tests.alr(r, 'bm_u', jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'main')));
  return next is(tests.alr_c(o), '{"low_stock":0,"expiry":0,"ar_overdue":0}'::jsonb, 'branch_ids [main] (not his): nothing, never the main branch''s');
  o := tests.alr(r, 'bm_u', jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'main', r ->> 'b')));
  return next is(tests.alr_c(o), '{"low_stock":1,"expiry":1,"ar_overdue":1}'::jsonb, 'branch_ids [main, B]: B only');
  o := tests.alr(r, 'bm_u', '{"branch_ids":[]}'::jsonb);
  return next is(tests.alr_c(o), '{"low_stock":1,"expiry":1,"ar_overdue":1}'::jsonb, 'branch_ids [] = his branches');
end $$;

-- ------------------------------------------------------------------ 05 counts only
create or replace function tests.test_alr_05_counts_only()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr05@x.test'); o jsonb;
begin
  o := tests.alr(r, 'user');
  return next ok(not (o ?| array['amount', 'total', 'balance', 'overdue', 'cost', 'rows', 'name']), 'no amount, total, balance, cost, row or name key');
  return next ok((select bool_and(k in ('as_of', 'low_stock', 'expiry', 'ar_overdue', 'ap_overdue')) from jsonb_object_keys(o) k), 'only the known keys');
  return next ok((select bool_and(jsonb_typeof(o -> k) = 'number') from jsonb_object_keys(o - 'as_of') k), 'every count is a number');
end $$;

-- ------------------------------------------------------------------ 06 filters and rate
create or replace function tests.test_alr_06_filters_and_rate()
returns setof text language plpgsql as $$
declare r jsonb := tests.alr_new('alr06@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; i int;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.alerts_counts(%L, '{"branch_ids":[],"days":3}'::jsonb)$q$, c));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors',
                   jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', 'days')))), 'an unknown key: VALIDATION_FAILED unknown_key');
  e := tests.inv_err(format($q$select public.alerts_counts(%L, '{"branch_ids":"x"}'::jsonb)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_ids","code":"invalid"}]'::jsonb, 'branch_ids not an array of ids: invalid');
  e := tests.inv_err(format($q$select public.alerts_counts(%L, '{"branch_ids":["not-a-uuid"]}'::jsonb)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_ids","code":"invalid"}]'::jsonb, 'a branch id that is not a uuid: invalid');
  e := tests.inv_err(format($q$select public.alerts_counts(%L, '[]'::jsonb)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"filters","code":"invalid"}]'::jsonb, 'filters not an object: invalid');
  return next is(tests.alr_c(public.alerts_counts(c, null)), tests.alr_c(public.alerts_counts(c)), 'null filters = none');
  -- the rate: 30 a minute per user, through the request hook
  perform tests.set_claims(tests.tr_k(r, 'user'));
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/alerts_counts', true);
  perform set_config('request.headers', '{}', true);
  for i in 1..30 loop perform private.check_request(); end loop;
  return next is((select count(*) from private.rate_hits where key = 'u:' || tests.tr_k(r, 'user') || ':alerts_counts'), 30::bigint, '30 calls counted');
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', 'the 31st call in a minute: RATE_LIMITED');
end $$;
