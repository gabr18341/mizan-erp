-- T004 Task 6: the POS server (migration 20270112000006): pos_sync of invoices (idempotent by client_uuid, the device number, the posting date rules,
-- negative stock, rejected documents and sync_issues, unapproved discounts), terminal checks and sync_issue_resolve.
-- Helpers: invoices.test.sql (tests.sinv_*), transfers.test.sql (tests.tr_*).

-- a POS company: sinv_new + two active terminals on MAIN (MAIN1, MAIN2), a service item SV (no stock), MAIN's discount limit 10%. The cashier role is
-- granted pos.price.override by a company override (the items of the fixture have no list price; I6 is tested with the grant removed).
create or replace function tests.pos_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.sinv_new(p_email); c uuid := tests.tr_k(r, 'company'); v_main uuid := tests.tr_k(r, 'main');
  v_t1 uuid; v_t2 uuid; v_sv uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_sv := (public.item_upsert(c, tests.inv_item('SV', tests.tr_k(r, 'piece'), '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  perform tests.as_postgres();
  -- approved 60 days ago: a device time is never taken before the terminal's approval (E2-I9)
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (c, v_main, 'MAIN1', 'جهاز 1', 'active', now() - interval '60 days') returning id into v_t1;
  insert into public.pos_terminals (company_id, branch_id, code, name, status, approved_at) values (c, v_main, 'MAIN2', 'جهاز 2', 'active', now() - interval '60 days') returning id into v_t2;
  update public.branches set settings = settings || '{"max_discount_pct": 10}'::jsonb where id = v_main;
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'cashier', 'pos.price.override', true);
  return r || jsonb_build_object('t1', v_t1, 't2', v_t2, 'sv', v_sv,
    'cash_m', (select id from public.company_members where company_id = c and user_id = tests.tr_k(r, 'cash_u')),
    'exp', (select id from public.accounts where company_id = c and code = '5229'),                       -- an expense account (a drawer 'out')
    'bank_acc', (select account_id from public.cash_accounts where id = tests.tr_k(r, 'bank')));         -- the SDG bank box of MAIN (a drawer 'in')
end $$;

-- a member sets their own offline POS PIN (E2-C3)
create or replace function tests.pos_pin(r jsonb, p_user text, p_pin text, p_current text default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.pos_pin_set(tests.tr_k(r, 'company'), p_pin, p_current);
end $$;

create or replace function tests.pos_l(p_item uuid, p_qty numeric, p_price numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'qty', p_qty, 'unit_price', p_price) || coalesce(p_extra, '{}'::jsonb) $$;

-- a device invoice: number <terminal code>-<n, 6 digits>, cash customer, paid in cash unless p_pay says otherwise
create or replace function tests.pos_inv(r jsonb, p_term text, p_n int, p_lines jsonb, p_total numeric, p_pay jsonb default null, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare v_code text;
begin
  perform tests.as_postgres();
  select code into v_code from public.pos_terminals where id = tests.tr_k(r, p_term);
  return jsonb_build_object('client_uuid', gen_random_uuid(), 'number', v_code || '-' || lpad(p_n::text, 6, '0'),
           'cashier_member_id', r ->> 'cash_m', 'client_created_at', now(), 'customer_id', null, 'currency', 'SDG',
           'lines', p_lines, 'totals', jsonb_build_object('total', p_total),
           'payments', coalesce(p_pay, jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', p_total, 'currency', 'SDG'))))
         || coalesce(p_extra, '{}'::jsonb);
end $$;

-- the batch of the device (E2-C1): {docs:[{kind, seq, payload}]} in outbox order. A test may still write the four keyed lists of the first version for brevity:
-- they become ONE list in the order shifts, movements, invoices, closes (each test's documents are chronological in that order). Anything else is sent as is.
create or replace function tests.pos_docs(p_batch jsonb)
returns jsonb language sql immutable as $$
  select case when jsonb_typeof(p_batch) = 'object' and not (p_batch ? 'docs') and p_batch <> '{}'::jsonb
                   and not exists (select 1 from jsonb_object_keys(p_batch) k where k not in ('shifts', 'cash_movements', 'invoices', 'shift_closes'))
              then jsonb_build_object('docs', coalesce((select jsonb_agg(jsonb_build_object('kind', g.kind, 'seq', g.o * 1000 + e.n, 'payload', e.d) order by g.o, e.n)
                                                          from (values (1, 'shift', 'shifts'), (2, 'cash_movement', 'cash_movements'), (3, 'invoice', 'invoices'),
                                                                       (4, 'shift_close', 'shift_closes')) g(o, kind, k),
                                                               jsonb_array_elements(coalesce(p_batch -> g.k, '[]'::jsonb)) with ordinality e(d, n)), '[]'::jsonb))
              else p_batch end $$;

-- one document list in the order given: pos_seq('invoice', i1, 'shift', s, ...) (up to 8 documents)
create or replace function tests.pos_seq(k1 text, p1 jsonb, k2 text default null, p2 jsonb default null, k3 text default null, p3 jsonb default null,
                                         k4 text default null, p4 jsonb default null, k5 text default null, p5 jsonb default null, k6 text default null,
                                         p6 jsonb default null, k7 text default null, p7 jsonb default null, k8 text default null, p8 jsonb default null)
returns jsonb language sql immutable as $$
  select jsonb_build_object('docs', jsonb_agg(jsonb_build_object('kind', x.k, 'seq', x.n, 'payload', x.p) order by x.n))
    from (values (1, k1, p1), (2, k2, p2), (3, k3, p3), (4, k4, p4), (5, k5, p5), (6, k6, p6), (7, k7, p7), (8, k8, p8)) x(n, k, p)
   where x.k is not null $$;

create or replace function tests.pos_sync(r jsonb, p_user text, p_term text, p_batch jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.pos_sync(tests.tr_k(r, 'company'), tests.tr_k(r, p_term), tests.pos_docs(p_batch));
end $$;

create or replace function tests.pos_serr(r jsonb, p_user text, p_term text, p_batch jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.pos_sync(%L, %L, %L::jsonb)$q$, tests.tr_k(r, 'company'), tests.tr_k(r, p_term), tests.pos_docs(p_batch)));
end $$;

-- the statuses of a sync result, in order: 'posted posted duplicate ...'
create or replace function tests.pos_st(o jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg(x ->> 'status', ' ' order by n), '') from jsonb_array_elements(o -> 'results') with ordinality t(x, n) $$;

create or replace function tests.pos_qty(p_wh uuid, p_item uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(sum(qty), 0) from public.stock_balances where warehouse_id = p_wh and item_id = p_item);
end $$;

-- ------------------------------------------------------------------ 01 posted, the device number and id, idempotent replay, the terminal
create or replace function tests.test_pos_01_sync_and_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps01@x.test'); c uuid := tests.tr_k(r, 'company');
  i1 jsonb; i2 jsonb; b jsonb; o jsonb; o2 jsonb; v_je int; e jsonb;
begin
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 2, 5000), tests.pos_l(tests.tr_k(r, 'bi'), 1, 3000)), 13000);
  i2 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 2000)), 2000);
  b := jsonb_build_object('invoices', jsonb_build_array(i1, i2));
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'posted posted', 'a cashier syncs two device invoices: both posted');
  return next is(o -> 'results' -> 0 ->> 'number', 'MAIN1-000001', 'the invoice keeps the device number');
  return next is(o -> 'results' -> 0 ->> 'id', i1 ->> 'client_uuid', 'the invoice id is the device client_uuid');
  return next ok(o ? 'server_time', 'the answer carries server_time');
  perform tests.as_postgres();
  return next is((select origin || ':' || status from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), 'pos:posted', 'origin pos, posted');
  return next is((select terminal_id from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), tests.tr_k(r, 't1'), 'the terminal is recorded');
  return next is((select cashier_member_id from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), tests.tr_k(r, 'cash_m'), '... and the cashier');
  return next is(tests.pos_qty(tests.tr_k(r, 'w'), tests.tr_k(r, 'a')), 98::numeric, 'the stock left the branch sales warehouse');
  return next is(tests.sinv_lines((select journal_entry_id from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid)), 'cash:D:13000 sales:C:13000',
                 'the revenue entry: Dr cash / Cr sales');
  return next is((select count(*)::int from public.sync_batches where terminal_id = tests.tr_k(r, 't1')), 1, 'the batch is logged');
  return next ok((select last_sync_at from public.pos_terminals where id = tests.tr_k(r, 't1')) is not null, 'the terminal last_sync_at is set');

  v_je := (select count(*)::int from public.journal_entries where company_id = c);
  o2 := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o2), 'duplicate duplicate', 'the same batch again: every invoice is a duplicate');
  return next is(o2 -> 'results' -> 0 ->> 'number', 'MAIN1-000001', '... with its number');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c), v_je, '... and no entry is added');
  return next is(tests.pos_qty(tests.tr_k(r, 'w'), tests.tr_k(r, 'a')), 98::numeric, '... and no stock moves');

  -- the terminal
  e := tests.pos_serr(r, 'cash_u', 'user', b);
  return next is(e ->> 'code', 'TERMINAL_NOT_ACTIVE', 'an unknown terminal: TERMINAL_NOT_ACTIVE');
  perform tests.as_postgres();
  update public.pos_terminals set status = 'revoked' where id = tests.tr_k(r, 't2');
  e := tests.pos_serr(r, 'cash_u', 't2', b);
  return next is(e ->> 'code', 'TERMINAL_NOT_ACTIVE', 'a revoked terminal: TERMINAL_NOT_ACTIVE');
  e := tests.pos_serr(r, 'km_u', 't1', b);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a member without pos.use cannot sync');
  e := tests.pos_serr(r, 'cash_u', 't1', jsonb_build_object('invoices', (select jsonb_agg(i1) from generate_series(1, 51))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"batch","code":"too_large"}]'::jsonb, 'more than 50 documents in one batch');
  e := tests.pos_serr(r, 'cash_u', 't1', '{"docs": [], "other": []}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"other","code":"unknown"}]'::jsonb, 'an unknown batch key');
  -- E2-C1: the four keyed lists of the first version are gone (they reordered a batch by type); docs must be ordered by seq and well formed
  e := tests.pos_serr(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1), 'other', '[]'::jsonb));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"invoices","code":"unknown"},{"field":"docs","code":"required"}]'::jsonb,
                 'the old keyed lists are refused (invoices/unknown, docs/required)');
  e := tests.pos_serr(r, 'cash_u', 't1', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind', 'invoice', 'seq', 5, 'payload', i1),
                                                                                       jsonb_build_object('kind', 'invoice', 'seq', 5, 'payload', i2))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"docs","line":2,"code":"not_ordered"}]'::jsonb, 'seq must increase strictly');
  e := tests.pos_serr(r, 'cash_u', 't1', jsonb_build_object('docs', jsonb_build_array(jsonb_build_object('kind', 'return', 'seq', 1, 'payload', i1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"docs","line":1,"code":"invalid"}]'::jsonb, 'an unknown kind refuses the envelope');
end $$;

-- ------------------------------------------------------------------ 02 500 invoices in 10 batches
create or replace function tests.test_pos_02_five_hundred()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps02@x.test'); c uuid := tests.tr_k(r, 'company'); b jsonb; o jsonb; v_posted int := 0; k int;
begin
  for k in 0 .. 9 loop
    b := jsonb_build_object('invoices', (select jsonb_agg(tests.pos_inv(r, 't1', k * 50 + n, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000) order by n)
                                           from generate_series(1, 50) n));
    o := tests.pos_sync(r, 'cash_u', 't1', b);
    v_posted := v_posted + (select count(*)::int from jsonb_array_elements(o -> 'results') x where x ->> 'status' = 'posted');
  end loop;
  return next is(v_posted, 500, '500 device invoices in 10 batches: 500 posted');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where company_id = c and origin = 'pos' and status = 'posted'), 500, '500 invoices, none twice');
  return next is((select count(distinct number)::int from public.sales_invoices where company_id = c and origin = 'pos'), 500, '500 numbers');
end $$;

-- ------------------------------------------------------------------ 03 two terminals sell the last piece
create or replace function tests.test_pos_03_last_piece_negative_allowed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps03@x.test'); o1 jsonb; o2 jsonb;
begin
  o1 := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(
          tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'bi'), 50, 100)), 5000))));
  o2 := tests.pos_sync(r, 'cash_u', 't2', jsonb_build_object('invoices', jsonb_build_array(
          tests.pos_inv(r, 't2', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'bi'), 1, 100)), 100))));
  return next is(tests.pos_st(o1) || ' ' || tests.pos_st(o2), 'posted posted', 'negative stock allowed: both terminals post');
  return next is(tests.pos_qty(tests.tr_k(r, 'w'), tests.tr_k(r, 'bi')), -1::numeric, 'the balance is -1');
  return next ok(o2 -> 'results' -> 0 -> 'warnings' @> '[{"code":"NEGATIVE_STOCK"}]'::jsonb, '... with NEGATIVE_STOCK');
end $$;

create or replace function tests.test_pos_04_last_piece_strict()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps04@x.test'); c uuid := tests.tr_k(r, 'company'); o1 jsonb; o2 jsonb;
begin
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"allow_negative_stock": false}'::jsonb where id = c;
  o1 := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(
          tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'bi'), 50, 100)), 5000))));
  o2 := tests.pos_sync(r, 'cash_u', 't2', jsonb_build_object('invoices', jsonb_build_array(
          tests.pos_inv(r, 't2', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'bi'), 1, 100)), 100))));
  -- N5 ruling (2026-12-10; migration 20270113000002): a sale completed on a device is never refused for stock. Until then the second sale was
  -- 'rejected' with INSUFFICIENT_STOCK and no invoice; now it posts below zero and is reviewed (NEGATIVE_STOCK_SOLD). Back-office sales stay strict.
  return next is(tests.pos_st(o1) || ' ' || tests.pos_st(o2), 'posted posted', 'negative stock refused for the company: the device sale still posts');
  return next ok(o2 -> 'results' -> 0 -> 'warnings' @> '[{"code":"NEGATIVE_STOCK_SOLD"}]'::jsonb, '... with NEGATIVE_STOCK_SOLD');
  return next is(tests.pos_qty(tests.tr_k(r, 'w'), tests.tr_k(r, 'bi')), -1::numeric, 'the balance is -1');
  perform tests.as_postgres();
  return next is((select kind || ':' || status || ':' || error_code from public.sync_issues where id = (o2 -> 'results' -> 0 ->> 'issue_id')::uuid),
                 'review:open:NEGATIVE_STOCK_SOLD', 'a review issue is opened');
  return next ok(exists (select 1 from public.sales_invoices where id = (o2 -> 'results' -> 0 ->> 'client_uuid')::uuid and status = 'posted'), 'the invoice is posted');
  o2 := tests.pos_sync(r, 'cash_u', 't2', jsonb_build_object('invoices', jsonb_build_array(
          (select payload from public.sync_issues where id = (o2 -> 'results' -> 0 ->> 'issue_id')::uuid))));
  return next is(tests.pos_st(o2), 'duplicate', 'the invoice sent again is a duplicate');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where company_id = c), 1, '... with the same issue (no second one)');
end $$;

-- ------------------------------------------------------------------ 05 one bad invoice does not stop the batch; resolve
create or replace function tests.test_pos_05_rejected_and_resolve()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps05@x.test'); c uuid := tests.tr_k(r, 'company'); i1 jsonb; i2 jsonb; i3 jsonb; o jsonb; v_issue uuid; e jsonb;
begin
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000);
  i2 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 4000)), 4000);
  i3 := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000);
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');      -- stopped after the device sold it
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1, i2, i3)));
  return next is(tests.pos_st(o), 'posted rejected posted', 'an item stopped after the sale: that invoice is rejected, the rest posts');
  return next is(o -> 'results' -> 1 ->> 'error_code', 'VALIDATION_FAILED', '... VALIDATION_FAILED');
  v_issue := (o -> 'results' -> 1 ->> 'issue_id')::uuid;

  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, v_issue)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 '... INSUFFICIENT_PERMISSION (pos.sync.resolve)');
  perform tests.as_postgres();
  update public.items set is_active = true where id = tests.tr_k(r, 'ci');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sync_issue_resolve(c, v_issue, 'retry');
  return next is(o ->> 'status', 'resolved', 'retry after the fix: resolved');
  return next is(o ->> 'invoice_number', 'MAIN1-000002', '... the invoice is posted with its device number');
  perform tests.as_postgres();
  return next is((select status from public.sales_invoices where id = (i2 ->> 'client_uuid')::uuid), 'posted', '... under the device id');
  return next is(tests.pos_st(tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i2)))), 'duplicate',
                 'the device sending it again gets duplicate');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, v_issue)) -> 'detail' -> 'errors',
                 '[{"field":"issue_id","code":"not_open"}]'::jsonb, 'a resolved issue cannot be resolved again');

  -- discard
  i2 := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 4000)), 4000);
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i2)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'discard')$q$, c, (o -> 'results' -> 0 ->> 'issue_id')::uuid)) -> 'detail' -> 'errors',
                 '[{"field":"reason","code":"required"}]'::jsonb, 'discarding a rejected invoice needs a reason (E2-I7: the money was taken)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sync_issue_resolve(c, (o -> 'results' -> 0 ->> 'issue_id')::uuid, 'discard', null, 'الصنف أُعيد للمخزن والنقد رُدّ للزبون');
  return next is(o ->> 'status', 'discarded', 'discard closes the issue without posting');
  perform tests.as_postgres();
  return next is((select resolution_note from public.sync_issues where client_uuid = (i2 ->> 'client_uuid')::uuid), 'الصنف أُعيد للمخزن والنقد رُدّ للزبون', '... and keeps the reason');

  -- the cashier member of the invoice must be the uploader (N6, owner O41; before: CASHIER_NOT_ALLOWED for a named member without pos.use, whom the
  -- uploader can no longer name at all). CASHIER_NOT_ALLOWED stays for an uploader who lost pos.use before a retry: nav_pos/n6_cashier.test.sql.
  i3 := tests.pos_inv(r, 't1', 5, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000, null, jsonb_build_object('cashier_member_id', r ->> 'km_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i3)));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'CASHIER_NOT_UPLOADER', 'an invoice naming another member (without pos.use) as cashier is rejected');
  -- the device total must be the server's arithmetic
  i3 := tests.pos_inv(r, 't1', 6, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1100);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i3)));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'TOTAL_MISMATCH', 'a device total that differs from the lines is rejected');
  -- a number that is not this terminal's
  i3 := tests.pos_inv(r, 't1', 7, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000, null, '{"number":"MAIN2-000007"}'::jsonb);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i3)));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'VALIDATION_FAILED', 'a number of another terminal is rejected');
end $$;

-- ------------------------------------------------------------------ 06 dates: a closed period, a device clock in the future
create or replace function tests.test_pos_06_dates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps06@x.test'); c uuid := tests.tr_k(r, 'company'); i1 jsonb; o jsonb; v_old date; v_tz text;
begin
  perform tests.as_postgres();
  select timezone into v_tz from public.companies where id = c;
  v_old := date_trunc('month', (now() at time zone v_tz))::date - 1;            -- the last day of last month
  perform private.ensure_fiscal_year(c, v_old);
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and v_old between start_date and end_date;
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000, null,
                      jsonb_build_object('client_created_at', (v_old + time '12:00') at time zone v_tz));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'an invoice of a closed period is posted');
  perform tests.as_postgres();
  return next is((select invoice_date from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), v_old + 1, '... on the first open day');
  return next ok(o -> 'results' -> 0 -> 'warnings' @> '[{"code":"POSTED_IN_LATER_PERIOD"}]'::jsonb, '... with POSTED_IN_LATER_PERIOD');

  i1 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000, null,
                      jsonb_build_object('client_created_at', now() + interval '3 days'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'a device clock 3 days ahead: posted');
  perform tests.as_postgres();
  return next is((select invoice_date from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), (now() at time zone v_tz)::date, '... dated today (server)');
  return next ok(o -> 'results' -> 0 -> 'warnings' @> '[{"code":"CLOCK_SKEW"}]'::jsonb, '... with CLOCK_SKEW');
end $$;

-- ------------------------------------------------------------------ 07 discounts above the limit; credit; the share token
create or replace function tests.test_pos_07_discount_credit_token()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ps07@x.test'); c uuid := tests.tr_k(r, 'company'); i1 jsonb; o jsonb; v_tok text := repeat('Q', 43);
begin
  -- 20% off with a 10% limit and no approver: the sale happened, so it posts and opens an issue
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 200}'::jsonb)), 800);
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'a discount above the cashier limit without approval: posted');
  return next ok(o -> 'results' -> 0 ? 'issue_id', '... with an issue');
  perform tests.as_postgres();
  return next is((select status || ':' || error_code from public.sync_issues where id = (o -> 'results' -> 0 ->> 'issue_id')::uuid), 'open:DISCOUNT_UNAPPROVED',
                 '... DISCOUNT_UNAPPROVED, open for review');
  return next is((select approved_by from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), null::uuid, '... and no approver');

  -- E2-C2 (this assertion was the opposite before the fix): a branch manager named by the DEVICE is recorded, but the invoice is always reviewed
  i1 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 200}'::jsonb)), 800, null,
                      jsonb_build_object('approver_member_id', r ->> 'mgr_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'a manager without a POS PIN named as approver: posted');
  perform tests.as_postgres();
  return next is((select error_code from public.sync_issues where id = (o -> 'results' -> 0 ->> 'issue_id')::uuid), 'DISCOUNT_UNAPPROVED',
                 '... but the approval is not taken (no POS PIN = cannot approve offline): DISCOUNT_UNAPPROVED');
  perform tests.pos_pin(r, 'mgr_u', '2468');
  i1 := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 200}'::jsonb)), 800, null,
                      jsonb_build_object('approver_member_id', r ->> 'mgr_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'the manager with a POS PIN as the device approver: posted');
  perform tests.as_postgres();
  return next is((select approved_by from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), tests.tr_k(r, 'mgr_m'), '... approved_by the manager');
  return next is((select status || ':' || kind || ':' || error_code from public.sync_issues where id = (o -> 'results' -> 0 ->> 'issue_id')::uuid),
                 'open:review:DISCOUNT_DEVICE_APPROVED', '... and ALWAYS a review issue DISCOUNT_DEVICE_APPROVED (the server cannot verify a device PIN)');
  return next is((select new_data ->> 'approved_via' from audit.log where action = 'sales_invoice_post' and record_id = (i1 ->> 'client_uuid')::uuid), 'device_pin',
                 '... the audit says approved_via device_pin');

  -- credit above the limit (100,000) for the credit customer: posted + CREDIT_UNAPPROVED
  i1 := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 150000)), 150000,
                      jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 150000, 'currency', 'SDG')),
                      jsonb_build_object('customer_id', r ->> 'cc', 'share_token', v_tok));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1)));
  return next is(tests.pos_st(o), 'posted', 'credit above the limit sold offline: posted');
  perform tests.as_postgres();
  return next is((select error_code from public.sync_issues where id = (o -> 'results' -> 0 ->> 'issue_id')::uuid), 'CREDIT_UNAPPROVED', '... CREDIT_UNAPPROVED');
  return next is((select balance_due from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), 150000.00::numeric(20, 2), '... on the customer account');
  return next is(tests.shr_view(v_tok) -> 'document' ->> 'number', 'MAIN1-000003', 'the device share token works once the invoice is synced');
end $$;
