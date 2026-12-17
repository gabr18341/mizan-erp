-- T005 Task 2 (migration 20270120000001, decisions A and B): offline sales uploaded after the write window, and the support PIN reset.
-- Helpers: pos/sync.test.sql (tests.pos_*), sales/invoices.test.sql (tests.sinv_new), inventory (tests.tr_k, tests.inv_err).

-- the company is read-only: its write window W ended p_ago ago (subscription end + 3 days = now() - p_ago). The till T1 last uploaded
-- p_contact before W (an honest till uploads after every sale while it is online: the reference of the clock bound, fix round 1 I2)
create or replace function tests.plg_expire(r jsonb, p_ago interval, p_contact interval default interval '2 hours')
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '3 days' - p_ago where id = tests.tr_k(r, 'company');
  perform tests.plg_contact(r, now() - p_ago - p_contact);
end $$;

-- an earlier upload of T1 (a sync_batches row) received at p_at
create or replace function tests.plg_contact(r jsonb, p_at timestamptz)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  insert into public.sync_batches (company_id, branch_id, terminal_id, member_id, documents, received_at)
  values (tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, 't1'), tests.tr_k(r, 'cash_m'), 0, p_at);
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
  return next is(tests.pos_st(o), 'posted', 'the sale after the window is refused, the older one in the same batch posts');
  return next is(o -> 'results' -> 0 ->> 'seq', '2', '... (the posted one is the older sale)');
  -- fix round 1 (I1): the held document is NOT in `results` (an older till keeps it in place as unanswered) but in `held`
  return next is(jsonb_array_length(o -> 'held'), 1, 'the held sale is listed in `held`, not in `results`');
  return next is((o -> 'held' -> 0 ->> 'seq') || ':' || (o -> 'held' -> 0 ->> 'client_uuid') || ':' || (o -> 'held' -> 0 ->> 'error_code'),
                 '1:' || (i_new ->> 'client_uuid') || ':SUBSCRIPTION_READ_ONLY', 'the refusal is SUBSCRIPTION_READ_ONLY for that document');
  return next is(o -> 'held' -> 0 -> 'error_detail' ->> 'retryable', 'true', '... retryable (it stays in the device queue)');
  return next ok(not (o -> 'held' -> 0 ? 'issue_id'), '... with no issue');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where company_id = c), 0, 'no sync_issue is opened for the held sale');
  return next is((select count(*)::int from public.sales_invoices where id = (i_new ->> 'client_uuid')::uuid), 0, 'the held sale is not on the server');
  -- the same batch again (a lost reply): the posted one is a duplicate, the held one is still held
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i_new, 'invoice', i_old));
  return next is(tests.pos_st(o) || ' / held ' || (o -> 'held' -> 0 ->> 'seq'), 'duplicate / held 1', 'sent again: still held, and the posted one is a duplicate');
  -- fix round 1 (I2): a device clock set back. The till's last upload at or before W was 4 days before W, so a sale "made" before W but
  -- more than 3 days after that upload is held, even though a delta just refreshed last_seen_at to now (a read, allowed when read-only)
  perform tests.as_postgres();
  delete from public.sync_batches where terminal_id = tests.tr_k(r, 't1') and received_at <= now() - interval '2 hours';
  perform tests.plg_contact(r, now() - interval '2 hours' - interval '4 days');
  update public.pos_terminals set last_seen_at = clock_timestamp() where id = tests.tr_k(r, 't1');
  i3 := tests.plg_sale(r, 3, interval '3 hours');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i3));
  return next is(jsonb_array_length(o -> 'results') || ':' || (o -> 'held' -> 0 ->> 'error_code'), '0:SUBSCRIPTION_READ_ONLY',
                 'a sale dated more than 3 days after the till''s last upload before W is held, even with last_seen_at = now');
  return next ok((o ->> 'accepted_until')::timestamptz < now() - interval '2 hours' - interval '23 hours',
                 '... the accepted limit is that upload + 3 days, not the window end');
  -- renewed: the held sales upload
  perform tests.as_postgres();
  update public.companies set status = 'active', subscription_ends_at = now() + interval '30 days' where id = c;
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i_new, 'invoice', i3));
  return next is(tests.pos_st(o), 'posted posted', 'after a renewal the held sales post');
  return next ok(not (o ? 'read_only') and not (o ? 'held'), '... and the answer no longer says read_only');
end $$;

-- ------------------------------------------------------------------ plg_03 more than 30 days after the window: refused whole
create or replace function tests.test_plg_03_after_30_days_refused()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('plg03@x.test'); c uuid := tests.tr_k(r, 'company'); i1 jsonb; e jsonb; o jsonb;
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
  -- fix round 1 (m2): read_only with a subscription end set in the future by hand: W is capped at now, so a future-dated sale is held
  perform tests.as_postgres();
  update public.companies set status = 'read_only', subscription_ends_at = now() + interval '10 days' where id = c;
  perform tests.plg_contact(r, now() - interval '1 hour');
  i1 := tests.plg_sale(r, 3, interval '-1 hour');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i1));
  return next is(jsonb_array_length(o -> 'results') || ':' || (o -> 'held' -> 0 ->> 'error_code'), '0:SUBSCRIPTION_READ_ONLY',
                 'read_only with a future subscription end: a sale dated after now is held (W is capped at now)');
  return next ok((o ->> 'window_ends_at')::timestamptz <= now(), '... and the window end reported is now at the latest');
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
  return next is(jsonb_array_length(o -> 'results') || ':' || (o -> 'held' -> 0 ->> 'kind') || ':' || (o -> 'held' -> 0 ->> 'error_code'),
                 '0:shift:SUBSCRIPTION_READ_ONLY', 'a shift opened after the window is refused');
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
  perform tests.as_admin(a);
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
  perform tests.as_admin(a);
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

-- ------------------------------------------------------------------ plg_07 admin_member_find (fix round 1, I4): exact e-mail or phone, platform admins, audited
create or replace function tests.test_plg_07_member_lookup()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('plg07@x.test'); c uuid := tests.tr_k(r, 'company'); m uuid := tests.tr_k(r, 'owner_m'); a uuid; o jsonb; e jsonb;
begin
  perform tests.as_postgres();
  update public.profiles set phone = '+249 912 345 678' where user_id = tests.tr_k(r, 'user');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.admin_member_find(%L, 'plg07@x.test')$q$, c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'the company owner is not a platform admin: INSUFFICIENT_PERMISSION');
  perform tests.as_postgres();
  a := tests.create_user('admin.plg07@x.test');
  insert into public.platform_admins (user_id) values (a);
  perform tests.as_admin(a);
  o := public.admin_member_find(c, '  PLG07@X.TEST ');
  return next is(o, jsonb_build_object('members', jsonb_build_array(jsonb_build_object('member_id', m, 'role', 'owner', 'status', 'active',
                   'full_name', 'plg07', 'email', 'plg07@x.test', 'has_pin', true, 'has_pos_pin', false))),
                 'a platform admin finds the owner by the exact e-mail (any case): id, role, PIN state, nothing financial');
  return next is(public.admin_member_find(c, '٢٤٩٩١٢٣٤٥٦٧٨') -> 'members' -> 0 ->> 'member_id', m::text, '... and by the phone''s digits (Arabic-Indic too)');
  return next is(jsonb_array_length(public.admin_member_find(c, 'nobody@x.test') -> 'members'), 0, 'an unknown e-mail: no member');
  e := tests.inv_err(format($q$select public.admin_member_find(%L, 'plg07')$q$, c));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'invalid', 'a partial query is refused (no listing of a company''s members)');
  e := tests.inv_err(format($q$select public.admin_member_find(%L, 'plg07@x.test')$q$, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown company: NOT_FOUND');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'support_member_lookup'), 3, 'each lookup is one audited read');
  return next is((select string_agg(new_data ->> 'query_kind', ',' order by id) from audit.log where company_id = c and action = 'support_member_lookup'),
                 'email,phone,email', '... naming what was searched');
end $$;
