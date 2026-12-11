-- T005 Task 2 (migration 20270120000001, decisions A and B): offline sales uploaded after the write window, and the support PIN reset.
-- Helpers: pos/sync.test.sql (tests.pos_*), sales/invoices.test.sql (tests.sinv_new), inventory (tests.tr_k, tests.inv_err).

-- the company is read-only: its write window W ended p_ago ago (subscription end + 3 days = now() - p_ago)
create or replace function tests.plg_expire(r jsonb, p_ago interval)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '3 days' - p_ago where id = tests.tr_k(r, 'company');
end $$;

-- a device sale of one service line made p_ago ago
create or replace function tests.plg_sale(r jsonb, p_n int, p_ago interval)
returns jsonb language plpgsql as $$
begin
  return tests.pos_inv(r, 't1', p_n, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 2000)), 2000)
         || jsonb_build_object('client_created_at', now() - p_ago);
end $$;

-- ------------------------------------------------------------------ plg_01 a sale made inside the window is uploaded after read_only: posted
create or replace function tests.test_plg_01_sale_in_window_posts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('plg01@x.test'); c uuid := tests.tr_k(r, 'company'); i1 jsonb; o jsonb;
begin
  perform tests.plg_expire(r, interval '2 hours');
  i1 := tests.plg_sale(r, 1, interval '3 hours');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i1));
  return next is(tests.pos_st(o), 'posted', 'a sale made before the window closed uploads after read_only: posted');
  return next is(o ->> 'read_only', 'true', 'the answer says the company is read-only');
  return next ok((o ->> 'window_ends_at')::timestamptz < now(), '... and when its window ended');
  perform tests.as_postgres();
  return next is((select status from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), 'posted', 'the invoice is on the server, posted');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'pos_sync_after_expiry'), 1, 'one pos_sync_after_expiry audit event');
  return next is((select (new_data ->> 'posted')::int || '/' || (new_data ->> 'held')::int from audit.log where company_id = c and action = 'pos_sync_after_expiry'),
                 '1/0', '... naming what posted and what was held');
  -- the online write paths stay closed
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.pos_shift_open(%L, %L, 0)$q$, c, tests.tr_k(r, 't1'))) ->> 'code', 'SUBSCRIPTION_READ_ONLY',
                 'an online shift open is still refused SUBSCRIPTION_READ_ONLY');
end $$;

-- ------------------------------------------------------------------ plg_02 a sale after the window is refused alone; the older one of the same batch posts
create or replace function tests.test_plg_02_late_sale_held_alone()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('plg02@x.test'); c uuid := tests.tr_k(r, 'company'); i_old jsonb; i_new jsonb; i3 jsonb; o jsonb;
begin
  perform tests.plg_expire(r, interval '2 hours');
  i_old := tests.plg_sale(r, 1, interval '3 hours');
  i_new := tests.plg_sale(r, 2, interval '1 hour');
  -- the later sale first: each document is judged on its own
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i_new, 'invoice', i_old));
  return next is(tests.pos_st(o), 'rejected posted', 'the sale after the window is refused, the older one in the same batch posts');
  return next is(o -> 'results' -> 0 ->> 'error_code', 'SUBSCRIPTION_READ_ONLY', 'the refusal is SUBSCRIPTION_READ_ONLY for that document');
  return next is(o -> 'results' -> 0 -> 'error_detail' ->> 'retryable', 'true', '... retryable (it stays in the device queue)');
  return next ok(not (o -> 'results' -> 0 ? 'issue_id'), '... with no issue');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where company_id = c), 0, 'no sync_issue is opened for the held sale');
  return next is((select count(*)::int from public.sales_invoices where id = (i_new ->> 'client_uuid')::uuid), 0, 'the held sale is not on the server');
  -- the same batch again (a lost reply): the posted one is a duplicate, the held one is still held
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i_new, 'invoice', i_old));
  return next is(tests.pos_st(o), 'rejected duplicate', 'sent again: still held, and the posted one is a duplicate');
  -- a device clock set back: the server last saw the device 10 hours ago, so nothing dated more than 3 days after that is taken... and the
  -- window bound is the tighter one here; a sale "made" before W but more than 3 days after the last contact is held
  perform tests.as_postgres();
  update public.pos_terminals set last_seen_at = now() - interval '4 days' where id = tests.tr_k(r, 't1');
  i3 := tests.plg_sale(r, 3, interval '3 hours');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i3));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 0 ->> 'error_code'), 'rejected:SUBSCRIPTION_READ_ONLY',
                 'a sale dated more than 3 days after the server last saw the device is held, even inside the window');
  -- renewed: the held sales upload
  perform tests.as_postgres();
  update public.companies set status = 'active', subscription_ends_at = now() + interval '30 days' where id = c;
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i_new, 'invoice', i3));
  return next is(tests.pos_st(o), 'posted posted', 'after a renewal the held sales post');
  return next ok(not (o ? 'read_only'), '... and the answer no longer says read_only');
end $$;

-- ------------------------------------------------------------------ plg_03 more than 30 days after the window: refused whole
create or replace function tests.test_plg_03_after_30_days_refused()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('plg03@x.test'); c uuid := tests.tr_k(r, 'company'); i1 jsonb; e jsonb;
begin
  perform tests.plg_expire(r, interval '31 days');
  i1 := tests.plg_sale(r, 1, interval '32 days');
  e := tests.pos_serr(r, 'cash_u', 't1', tests.pos_seq('invoice', i1));
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', '31 days after the window: the upload is refused SUBSCRIPTION_READ_ONLY');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where id = (i1 ->> 'client_uuid')::uuid), 0, '... nothing posted');
  -- suspended (a platform decision): refused whole, even inside the 30 days
  update public.companies set status = 'suspended', subscription_ends_at = now() - interval '3 days' - interval '2 hours' where id = c;
  i1 := tests.plg_sale(r, 2, interval '3 hours');
  e := tests.pos_serr(r, 'cash_u', 't1', tests.pos_seq('invoice', i1));
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a suspended company: refused whole');
end $$;

-- ------------------------------------------------------------------ plg_04 a new shift after the window: refused; the empty probe stays refused
create or replace function tests.test_plg_04_new_shift_refused()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('plg04@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; o jsonb; e jsonb;
begin
  perform tests.plg_expire(r, interval '2 hours');
  s := jsonb_build_object('client_uuid', gen_random_uuid(), 'cashier_member_id', r ->> 'cash_m', 'opened_at', now() - interval '1 hour', 'opening_cash', 0);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 0 ->> 'error_code'), 'rejected:SUBSCRIPTION_READ_ONLY', 'a shift opened after the window is refused');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.pos_shifts where company_id = c), 0, '... no shift is opened');
  e := tests.pos_serr(r, 'cash_u', 't1', '{"docs":[]}'::jsonb);
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'the empty probe of a blocked till is refused whole (it stays blocked)');
  -- a shift opened inside the window posts, and its close after the window is taken (the tail of earlier sales)
  s := jsonb_build_object('client_uuid', gen_random_uuid(), 'cashier_member_id', r ->> 'cash_m', 'opened_at', now() - interval '4 hours', 'opening_cash', 0);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'shift_close',
         jsonb_build_object('shift_client_uuid', s ->> 'client_uuid', 'closed_at', now() - interval '1 hour', 'counted_cash', 0, 'expected_cash', 0)));
  return next is(tests.pos_st(o), 'posted posted', 'a shift opened inside the window posts, and its later close is taken');
end $$;

-- ------------------------------------------------------------------ plg_05 admin_member_clear_pins: platform admins only
create or replace function tests.test_plg_05_clear_pins_platform_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('plg05@x.test'); c uuid := tests.tr_k(r, 'company'); m uuid := tests.tr_k(r, 'owner_m'); a uuid; e jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.admin_member_clear_pins(%L, %L, 'نسي الرمز')$q$, c, m));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'the company owner is not a platform admin: INSUFFICIENT_PERMISSION');
  perform tests.as_postgres();
  return next ok((select pin_hash is not null from public.company_members where id = m), '... and the PIN is untouched');
  a := tests.create_user('admin.plg05@x.test');
  insert into public.platform_admins (user_id) values (a);
  perform tests.as_user(a);
  e := tests.inv_err(format($q$select public.admin_member_clear_pins(%L, %L, '   ')$q$, c, m));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'required', 'a platform admin must give a reason');
  e := tests.inv_err(format($q$select public.admin_member_clear_pins(%L, %L, %L)$q$, c, m, repeat('x', 401)));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'too_long', '... of at most 400 characters');
  e := tests.inv_err(format($q$select public.admin_member_clear_pins(%L, %L, 'x')$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown member: NOT_FOUND');
  e := tests.inv_err(format($q$select public.admin_member_clear_pins(%L, %L, 'x')$q$, gen_random_uuid(), m));
  return next is(e ->> 'code', 'NOT_FOUND', 'a member of another company: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ plg_06 the reset: both PINs cleared, one audit row, nothing financial
create or replace function tests.test_plg_06_clear_pins_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('plg06@x.test'); c uuid := tests.tr_k(r, 'company'); m uuid := tests.tr_k(r, 'owner_m'); a uuid; o jsonb;
begin
  perform tests.as_postgres();
  update public.company_members set pos_pin_hash = extensions.crypt('2468', extensions.gen_salt('bf')), pin_failed_count = 3,
         pin_locked_until = now() + interval '5 minutes' where id = m;
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '40 days' where id = c;
  a := tests.create_user('admin.plg06@x.test');
  insert into public.platform_admins (user_id) values (a);
  perform tests.as_user(a);
  o := public.admin_member_clear_pins(c, m, '  المالك الوحيد نسي رموزه  ');
  return next is(o, jsonb_build_object('ok', true, 'member_id', m, 'had_pin', true, 'had_pos_pin', true),
                 'the result names the member and what was cleared, nothing financial (and a read-only company is served)');
  perform tests.as_postgres();
  return next is((select (pin_hash is null and pos_pin_hash is null and pin_failed_count = 0 and pin_locked_until is null and pos_pin_failed_count = 0)
                    from public.company_members where id = m), true, 'both PINs and the lock are cleared');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'support_pin_clear'), 1, 'one support_pin_clear audit row');
  return next is((select new_data ->> 'reason' from audit.log where company_id = c and action = 'support_pin_clear'), 'المالك الوحيد نسي رموزه',
                 '... with the trimmed reason');
  return next is((select user_id from audit.log where company_id = c and action = 'support_pin_clear'), a, '... and the platform admin as its user');
  return next ok(not exists (select 1 from audit.log where company_id = c and new_data::text ~ '\$2[aby]\$'), 'no PIN hash in the audit log');
end $$;
