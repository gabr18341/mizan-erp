-- N5 items 1 and 2 (owner decision O37 and the POS ruling of 2026-12-10; migrations 20270113000001 and 20270113000002): negative stock is not allowed
-- by default (onboarding writes the key, the backfill fills every company whose key is absent), and a sale COMPLETED on a POS device of such a company
-- posts below zero with a NEGATIVE_STOCK_SOLD review instead of being rejected; back-office sales stay strict.
-- Helpers: accounts.test.sql (tests.acc_new_company), catalog.test.sql (tests.inv_*), stock_engine.test.sql (tests.stk_*), transfers.test.sql (tests.tr_*),
-- invoices.test.sql (tests.sinv_*), sync.test.sql (tests.pos_*), server_fixes.test.sql (tests.pos_rv).

-- the migration's backfill block (a copy; scripts/__tests__/nav-backfill-drift.test.mjs keeps the statement identical); returns the rows updated
-- ==== BEGIN BACKFILL N5-1 ====
create or replace function tests.n5_run_backfill()
returns bigint language plpgsql as $$
declare
  v bigint;
begin
update public.companies c
   set settings = c.settings || '{"allow_negative_stock": false}'::jsonb
 where not (c.settings ? 'allow_negative_stock');
  get diagnostics v = row_count;
  return v;
end $$;
-- ==== END BACKFILL N5-1 ====

-- the POS fixture with the company made strict (the owner's explicit false)
create or replace function tests.n5_pos_strict(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.pos_new(p_email);
begin
  perform tests.stk_neg_off(tests.tr_k(r, 'company'), 'false');
  return r;
end $$;

-- ------------------------------------------------------------------ 01 a new company: the key is written false, and the engine refuses below zero
create or replace function tests.test_n5_01_new_company_is_strict()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('n501@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); b uuid := tests.tr_k(r, 'branch');
  v_w uuid; v_i uuid; e jsonb;
begin
  perform tests.as_postgres();
  return next is((select settings -> 'allow_negative_stock' from public.companies where id = c), 'false'::jsonb,
                 'onboarding writes allow_negative_stock = false');
  return next is((select settings - 'allow_negative_stock' from public.companies where id = c), jsonb_build_object('tax_enabled', false),
                 '... next to the settings it wrote before');
  v_w := (select id from public.warehouses where company_id = c and branch_id = b and kind = 'normal');
  v_i := tests.stk_item(c, u, (select id from public.units where company_id = c and name_ar = 'حبة'), 'N501');
  perform tests.as_postgres();
  e := tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -1, null, 'write_off', 'test', %L, null, now())$q$,
                            c, b, v_w, v_i, gen_random_uuid()));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'an issue beyond the stock is refused with the existing error');
  return next is(e -> 'detail', jsonb_build_object('item_id', v_i, 'warehouse_id', v_w, 'available', 0, 'requested', 1), '... quantities only');
  return next is((select count(*)::int from public.stock_moves where company_id = c), 0, '... and nothing is written');
  -- the owner can still allow it
  perform tests.as_user(u);
  return next is(public.company_update_settings(c, '{"allow_negative_stock": true}'::jsonb) -> 'settings' -> 'allow_negative_stock', 'true'::jsonb,
                 'the owner turns it on');
end $$;

-- ------------------------------------------------------------------ 02 the backfill: only a company whose key is absent, once
create or replace function tests.test_n5_02_backfill()
returns setof text language plpgsql as $$
declare
  a uuid; t uuid; f uuid; n bigint;
begin
  a := tests.create_company_fixture(tests.create_user('n502a@x.test'), 1);
  t := tests.create_company_fixture(tests.create_user('n502t@x.test'), 1);
  f := tests.create_company_fixture(tests.create_user('n502f@x.test'), 1);
  perform tests.as_postgres();
  update public.companies set settings = '{"tax_enabled": true}'::jsonb where id = a;
  update public.companies set settings = '{"allow_negative_stock": true}'::jsonb where id = t;
  update public.companies set settings = '{"allow_negative_stock": false, "price_rounding_step": 5}'::jsonb where id = f;
  n := tests.n5_run_backfill();
  return next ok(n >= 1, 'the backfill updates the companies without the key');
  return next is((select settings from public.companies where id = a), '{"tax_enabled": true, "allow_negative_stock": false}'::jsonb,
                 'absent key: false is added, the other settings are kept');
  return next is((select settings from public.companies where id = t), '{"allow_negative_stock": true}'::jsonb, 'an explicit true is untouched');
  return next is((select settings from public.companies where id = f), '{"allow_negative_stock": false, "price_rounding_step": 5}'::jsonb,
                 'an explicit false is untouched');
  return next is(tests.n5_run_backfill(), 0::bigint, 'a second run updates no row');
  return next ok(not exists (select 1 from public.companies where not (settings ? 'allow_negative_stock')), 'no company is left without the key');
end $$;

-- ------------------------------------------------------------------ 03 a strict company: the device sale posts below zero with NEGATIVE_STOCK_SOLD
create or replace function tests.test_n5_03_pos_sale_below_zero_posts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5_pos_strict('n503@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  i1 jsonb; i2 jsonb; o1 jsonb; o2 jsonb; v_iss public.sync_issues%rowtype; v_inv public.sales_invoices%rowtype; v_id uuid; e jsonb;
begin
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(bi, 49, 100)), 4900);
  i2 := tests.pos_inv(r, 't2', 1, jsonb_build_array(tests.pos_l(bi, 3, 100)), 300);
  o1 := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  o2 := tests.pos_sync(r, 'cash_u', 't2', jsonb_build_object('invoices', jsonb_build_array(i2)));
  return next is(tests.pos_st(o1) || ' ' || tests.pos_st(o2), 'posted posted', 'strict company: 49 of the 50, then 3 more on another device: both post');
  return next is(tests.pos_qty(w, bi), -2::numeric, 'the balance goes to -2');
  return next ok(o1 -> 'results' -> 0 -> 'warnings' = '[]'::jsonb and not (o1 -> 'results' -> 0 ? 'issue_id'),
                 'the sale within the stock: no warning, no issue');
  return next ok(o2 -> 'results' -> 0 -> 'warnings' @> '[{"code":"NEGATIVE_STOCK"}]'::jsonb, 'the engine warning NEGATIVE_STOCK');
  return next is(o2 -> 'results' -> 0 -> 'warnings' -> -1,
                 jsonb_build_object('code', 'NEGATIVE_STOCK_SOLD', 'detail', jsonb_build_object('lines', jsonb_build_array(
                   jsonb_build_object('line', 1, 'item_id', bi, 'warehouse_id', w, 'balance', -2)))),
                 'and NEGATIVE_STOCK_SOLD naming the line, item, warehouse and balance');
  return next ok((o2 -> 'results' -> 0 -> 'warnings')::text !~* 'cost', '... no cost figure');
  perform tests.as_postgres();
  select * into v_iss from public.sync_issues where id = (o2 -> 'results' -> 0 ->> 'issue_id')::uuid;
  return next is(v_iss.kind || ':' || v_iss.status || ':' || v_iss.error_code || ':' || v_iss.doc_type, 'review:open:NEGATIVE_STOCK_SOLD:invoice',
                 'ONE open review issue NEGATIVE_STOCK_SOLD');
  return next is(v_iss.invoice_id, (i2 ->> 'client_uuid')::uuid, '... on the posted invoice');
  return next is(v_iss.error_detail -> 'warnings', jsonb_build_array(o2 -> 'results' -> 0 -> 'warnings' -> -1), '... holding the warning');
  return next is((select count(*)::int from public.sync_issues where company_id = c), 1, 'no other issue (no rejection)');
  select * into v_inv from public.sales_invoices where id = (i2 ->> 'client_uuid')::uuid;
  return next is(v_inv.status || ':' || v_inv.origin, 'posted:pos', 'the invoice is posted');
  -- cost effect (decision D): costed at the current average (20) like any sale below zero; the cogs entry posts it
  return next is(tests.sinv_lines(v_inv.cogs_entry_id), 'cogs:D:60 inventory:C:60', 'COGS at the average cost: 3 x 20');
  -- the override does not leak: a back-office sale beyond the stock in the SAME transaction is still refused
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 1, 100)), jsonb_build_array(tests.sinv_p('cash', 100))));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'a back-office sale stays strict right after a device sale');
  perform tests.as_postgres();
  return next is(current_setting('mizan.pos_sale_override', true), '', 'the override setting is cleared after the document');
  -- the sale is a duplicate when sent again
  o2 := tests.pos_sync(r, 'cash_u', 't2', jsonb_build_object('invoices', jsonb_build_array(i2)));
  return next is(tests.pos_st(o2), 'duplicate', 'sent again: a duplicate, the stock and the issue unchanged');
  return next is(tests.pos_qty(w, bi), -2::numeric, '... balance still -2');
end $$;

-- ------------------------------------------------------------------ 04 batch-tracked items (FEFO), one review for two reasons, a non-strict company
create or replace function tests.test_n5_04_fefo_merge_and_lenient()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5_pos_strict('n504@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w');
  bi uuid := tests.tr_k(r, 'bi'); v_b uuid; i1 jsonb; i2 jsonb; o jsonb; r2 jsonb;
begin
  v_b := tests.stk_batch(c, t, 'L1', null);
  perform tests.tr_stock(r, 'w', 't', 2, 10, v_b);
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(t, 5, 100)), 500);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'a batch-tracked item: FEFO allocates the shortage below zero (D2) for the device sale');
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where warehouse_id = w and item_id = t and batch_id = v_b), -3::numeric,
                 'the last batch takes the shortage: -3');
  return next is(tests.pos_rv(i1), 'NEGATIVE_STOCK_SOLD', 'reviewed as NEGATIVE_STOCK_SOLD');
  -- the same sale in the back office: refused by allocate_fefo
  return next is(tests.inv_err(format($q$select private.allocate_fefo(%L, %L, %L, 1, current_date)$q$, c, w, t)) ->> 'code', 'INSUFFICIENT_STOCK',
                 'outside the device path allocate_fefo stays strict');
  -- a discount above the branch limit AND below zero: ONE review issue with both warnings
  i2 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(bi, 51, 100, '{"discount": 1100}'::jsonb)), 4000);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i2)));
  return next is(tests.pos_st(o), 'posted', 'discount and shortage: posted');
  return next is(tests.pos_rv(i2), 'DISCOUNT_UNAPPROVED NEGATIVE_STOCK_SOLD', 'one review issue lists both');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where company_id = c and client_uuid = (i2 ->> 'client_uuid')::uuid), 1, '... one issue');
  return next is((select error_code from public.sync_issues where company_id = c and client_uuid = (i2 ->> 'client_uuid')::uuid), 'DISCOUNT_UNAPPROVED',
                 '... whose code stays the first review');
  -- a company that allows negative stock: no review for it (unchanged behaviour)
  r2 := tests.pos_new('n504b@x.test');
  o := tests.pos_sync(r2, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(
         tests.pos_inv(r2, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r2, 'bi'), 60, 100)), 6000))));
  return next ok(tests.pos_st(o) = 'posted' and o -> 'results' -> 0 -> 'warnings' @> '[{"code":"NEGATIVE_STOCK"}]'::jsonb
                 and not (o -> 'results' -> 0 -> 'warnings' @> '[{"code":"NEGATIVE_STOCK_SOLD"}]'::jsonb), 'negative stock allowed: the warning only');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where company_id = tests.tr_k(r2, 'company')), 0, '... and no review issue');
end $$;

-- ------------------------------------------------------------------ 05 accepting the review needs inventory.adjust; a rejection of the released code is retried
create or replace function tests.test_n5_05_accept_and_retry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5_pos_strict('n505@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi');
  v_acc uuid; i1 jsonb; i2 jsonb; o jsonb; v_iss uuid; v_rej uuid; e jsonb; v_term public.pos_terminals%rowtype;
begin
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.n505@x.test');
  perform tests.add_member(c, v_acc, 'accountant', null);
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(bi, 51, 100)), 5100);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  v_iss := (o -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(v_acc);
  e := tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'accept')$q$, c, v_iss));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.adjust',
                 'an accountant (pos.sync.resolve without inventory.adjust) cannot accept NEGATIVE_STOCK_SOLD');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.sync_issue_resolve(c, v_iss, 'accept', null, 'جرد غداً');
  return next is(o ->> 'status' || ':' || (o ->> 'resolution'), 'resolved:reviewed', 'a branch manager (inventory.adjust) accepts it');
  -- an INSUFFICIENT_STOCK rejection left by the released code (as it would be in production) posts on retry, with the review
  perform tests.as_postgres();
  select * into v_term from public.pos_terminals where id = tests.tr_k(r, 't2');
  i2 := tests.pos_inv(r, 't2', 1, jsonb_build_array(tests.pos_l(bi, 2, 100)), 200);
  v_rej := private.pos_issue_open(c, v_term.branch_id, v_term.id, null, 'invoice', (i2 ->> 'client_uuid')::uuid, 'rejected', 'INSUFFICIENT_STOCK',
                                  jsonb_build_object('item_id', bi), i2, null, tests.tr_k(r, 'cash_m'));
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.sync_issue_resolve(c, v_rej, 'retry');
  return next is(o ->> 'status' || ':' || (o ->> 'resolution'), 'resolved:retry', 'the old rejected sale is retried and posts');
  return next ok(o ? 'review_issue_id' and o -> 'warnings' @> '[{"code":"NEGATIVE_STOCK_SOLD"}]'::jsonb, '... with its NEGATIVE_STOCK_SOLD review');
  return next is(tests.pos_qty(tests.tr_k(r, 'w'), bi), -3::numeric, '... and the stock below zero');
end $$;
