-- T005 Task 10b (migration 20270120000011): subscription requests, prices, approval, limits. Tests run as postgres; identity via
-- tests.set_claims (definer RPCs) or tests.as_user (RLS). Helpers are tests.sub_* (not test_-prefixed).

-- a world: owner + company (onboarding: trial, 3 branches / 10 users), a platform admin, an accountant member, one active Bankak method,
-- dukkan priced: 12 / month, 100 / year, extra branch 5, extra user 2 (USD)
create or replace function tests.sub_world(p_tag text)
returns jsonb language plpgsql as $$
declare
  v_o uuid := tests.create_user('sub-o-' || p_tag || '@x.test');
  v_a uuid := tests.create_user('sub-a-' || p_tag || '@x.test');
  v_acc uuid := tests.create_user('sub-acc-' || p_tag || '@x.test');
  v_c uuid; v_m jsonb; r jsonb;
begin
  perform tests.as_postgres();
  insert into public.platform_admins (user_id) values (v_a);
  perform tests.set_claims(v_o);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_tag, 'branch_name', 'الرئيسي'));
  v_c := (r ->> 'company_id')::uuid;
  perform tests.as_postgres();
  perform tests.add_member(v_c, v_acc, 'accountant');
  perform tests.set_claims(v_a);
  perform public.admin_plan_upsert(jsonb_build_object('code', 'dukkan', 'price_monthly', 12, 'price_yearly', 100,
                                                      'extra_branch_monthly', 5, 'extra_user_monthly', 2));
  v_m := public.admin_payment_method_upsert(jsonb_build_object('name_ar', 'بنكك', 'bank_name', 'بنك الخرطوم',
                                                               'account_holder', 'ميزان', 'account_number', '000-TEST'));
  perform tests.as_postgres();
  return jsonb_build_object('owner', v_o, 'admin', v_a, 'acc', v_acc, 'company', v_c, 'method', v_m ->> 'id');
end $$;

-- an uploaded receipt object of the company (as the Storage API would write it)
create or replace function tests.sub_obj(p_company uuid)
returns text language plpgsql as $$
declare v_path text := p_company::text || '/' || gen_random_uuid() || '.jpg';
begin
  perform tests.as_postgres();
  insert into storage.objects (bucket_id, name) values ('subscription-receipts', v_path);
  return v_path;
end $$;

create or replace function tests.sub_payload(w jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  return jsonb_build_object('request_id', gen_random_uuid(), 'plan_code', 'dukkan', 'period', 'month', 'extra_branches', 0,
    'extra_users', 0, 'payment_method_id', w ->> 'method', 'transaction_no', 'TX-1', 'transfer_date', to_char(current_date, 'YYYY-MM-DD'),
    'amount', 12, 'receipt_path', tests.sub_obj((w ->> 'company')::uuid)) || p_extra;
end $$;

create or replace function tests.sub_submit(w jsonb, p_payload jsonb)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform tests.set_claims((w ->> 'owner')::uuid);
  r := public.subscription_request_submit((w ->> 'company')::uuid, p_payload);
  perform tests.as_postgres();
  return r;
end $$;

-- the error {code, detail} of a statement run as p_user (definer identity)
create or replace function tests.sub_err(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  perform tests.set_claims(p_user);
  execute p_sql;
  perform tests.as_postgres();
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  perform tests.as_postgres();
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

-- ------------------------------------------------------------------ sub_01 price: plan + add-ons, month and year, frozen on the row
create or replace function tests.test_sub_01_price_month_year()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('01'); c uuid := (w ->> 'company')::uuid; r jsonb;
begin
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 2, "extra_users": 3}'));
  -- month: 12 + 2 x 5 + 3 x 2 = 28
  return next is((r ->> 'total')::numeric, 28.00, 'month: plan 12 + 2 extra branches x 5 + 3 extra users x 2 = 28');
  return next is(r ->> 'number', (select number from public.subscription_requests where id = (r ->> 'id')::uuid), 'the number is returned');
  return next ok((r ->> 'number') ~ '^SR-[0-9]{6}$', 'the request number is SR-nnnnnn');
  return next is((select plan_price || '|' || extra_branch_price || '|' || extra_user_price || '|' || max_branches || '|' || max_users || '|' || max_terminals
                    from public.subscription_requests where id = (r ->> 'id')::uuid),
                 '12.0000|5.0000|2.0000|3|6|3', 'prices and the limits granted (1+2 branches, 3+3 users, 1+2 terminals) are frozen on the request');
  -- reject it so a second (yearly) one may be submitted
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_reject((r ->> 'id')::uuid, 'test');
  r := tests.sub_submit(w, tests.sub_payload(w, '{"period": "year", "extra_branches": 1, "extra_users": 1}'));
  -- year: 100 + (5 + 2) x 12 = 184
  return next is((r ->> 'total')::numeric, 184.00, 'year: yearly price 100 + (1 x 5 + 1 x 2) x 12 = 184');
  -- a plan with no yearly price: 12 x monthly
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_reject((r ->> 'id')::uuid, 'test');
  perform public.admin_plan_upsert('{"code": "dukkan", "price_yearly": null}');
  r := tests.sub_submit(w, tests.sub_payload(w, '{"period": "year"}'));
  return next is((r ->> 'total')::numeric, 144.00, 'no yearly price: 12 x 12 = 144');
  return next is(r ->> 'currency', 'USD', 'in the plan currency');
end $$;

-- ------------------------------------------------------------------ sub_02 one pending request per company; a replay writes nothing
create or replace function tests.test_sub_02_one_pending()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('02'); c uuid := (w ->> 'company')::uuid; p jsonb; r jsonb; r2 jsonb; e jsonb;
begin
  p := tests.sub_payload(w);
  r := tests.sub_submit(w, p);
  return next is(r ->> 'status', 'pending', 'the request is pending');
  r2 := tests.sub_submit(w, p);
  return next is(r2 ->> 'id', r ->> 'id', 'the same request_id again returns the stored request');
  return next is(r2 ->> 'replayed', 'true', '... marked replayed');
  return next is((select count(*)::int from public.subscription_requests where company_id = c), 1, '... and writes nothing');
  e := tests.sub_err((w ->> 'owner')::uuid, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w)));
  return next is(e ->> 'code', 'DUPLICATE', 'a second request while one is pending: DUPLICATE');
  return next is(e -> 'detail' ->> 'reason', 'pending_exists', '... reason pending_exists');
  return next is(e -> 'detail' ->> 'number', r ->> 'number', '... naming the pending request');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'subscription_request_submit'), 1, 'the submit is audited once');
  return next throws_ok(format($q$insert into public.subscription_requests (company_id, number, request_id, plan_code, period, currency, plan_price,
      total, max_branches, payment_method_id, payment_method_name, transaction_no, transfer_date, amount_paid, receipt_path)
      values (%L, 'SR-X', gen_random_uuid(), 'dukkan', 'month', 'USD', 1, 1, 1, %L, 'b', 't', current_date, 1, 'p')$q$, c, w ->> 'method'),
    '23505', null, 'the database itself refuses a second pending row');
end $$;

-- ------------------------------------------------------------------ sub_03 approve: from the current end (or now), event, receipt, limits
create or replace function tests.test_sub_03_approve_extends()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('03'); c uuid := (w ->> 'company')::uuid; r jsonb; a jsonb; v_end timestamptz;
begin
  -- an active company whose subscription ends in 10 days
  update public.companies set status = 'active', plan_code = 'dukkan', subscription_ends_at = now() + interval '10 days' where id = c;
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 17}'));
  perform tests.set_claims((w ->> 'admin')::uuid);
  a := public.admin_subscription_request_approve((r ->> 'id')::uuid, 'ok');
  perform tests.as_postgres();
  v_end := (select subscription_ends_at from public.companies where id = c);
  return next ok(v_end between now() + interval '10 days' + interval '1 month' - interval '1 minute'
                         and now() + interval '10 days' + interval '1 month' + interval '1 minute',
                 'an active subscription is extended from its current end (+1 month)');
  return next is(a ->> 'event', 'extended', 'same plan, not expired: the event is extended');
  return next ok((a ->> 'receipt_number') ~ '^SUBR-[0-9]{6}$', 'a receipt number is issued');
  return next is((select status || '|' || plan_code || '|' || max_branches || '|' || max_users || '|' || max_terminals from public.companies where id = c),
                 'active|dukkan|2|3|2', 'the company is active with plan + add-on limits (1+1 branches, 3 users, 1+1 terminals)');
  return next is((select event || '|' || amount::numeric(20,2) || '|' || (request_id = (r ->> 'id')::uuid)
                    from public.subscription_events where company_id = c and request_id is not null),
                 'extended|17.00|true', 'subscription_events records the amount paid and the request');
  return next is((select status || '|' || receipt_number from public.subscription_requests where id = (r ->> 'id')::uuid),
                 'approved|' || (a ->> 'receipt_number'), 'the request is approved with its receipt number');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'subscription_request_approve'), 1, 'the approval is audited');
  return next is(tests.sub_err((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'not_pending', 'approving twice: status/not_pending');

  -- an expired company (read-only for days): from now
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '20 days' where id = c;
  return next ok(not private.company_write_allowed(c), 'the expired company cannot write');
  r := tests.sub_submit(w, tests.sub_payload(w));   -- a read-only company can still submit
  return next is(r ->> 'status', 'pending', 'a read-only company can submit a request');
  perform tests.set_claims((w ->> 'admin')::uuid);
  a := public.admin_subscription_request_approve((r ->> 'id')::uuid, null);
  perform tests.as_postgres();
  return next ok((select subscription_ends_at from public.companies where id = c)
                   between now() + interval '1 month' - interval '1 minute' and now() + interval '1 month' + interval '1 minute',
                 'an expired subscription starts from now');
  return next is(a ->> 'event', 'activated', 'expired: the event is activated');
  return next ok(private.company_write_allowed(c), 'the company may write again');
end $$;

-- ------------------------------------------------------------------ sub_04 reject: the reason is shown to the owner, who resubmits
create or replace function tests.test_sub_04_reject_reason()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('04'); c uuid := (w ->> 'company')::uuid; r jsonb; o jsonb;
begin
  r := tests.sub_submit(w, tests.sub_payload(w));
  return next is(tests.sub_err((w ->> 'admin')::uuid, format('select public.admin_subscription_request_reject(%L, %L)', r ->> 'id', ' ')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'required', 'a rejection needs a reason');
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_reject((r ->> 'id')::uuid, 'رقم العملية غير صحيح');
  perform tests.set_claims((w ->> 'owner')::uuid);
  o := public.subscription_overview(c);
  return next is(o -> 'requests' -> 0 ->> 'status', 'rejected', 'the owner sees the request rejected');
  return next is(o -> 'requests' -> 0 ->> 'reject_reason', 'رقم العملية غير صحيح', '... with the reason');
  perform tests.as_postgres();
  return next is((select status from public.companies where id = c), 'trial', 'a rejection changes nothing on the company');
  r := tests.sub_submit(w, tests.sub_payload(w));
  return next is(r ->> 'status', 'pending', 'after a rejection the owner can submit again');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'subscription_request_reject'), 1, 'the rejection is audited');
end $$;

-- ------------------------------------------------------------------ sub_05 non-admin and non-owner are refused
create or replace function tests.test_sub_05_refusals()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('05'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid; r jsonb; q text;
begin
  r := tests.sub_submit(w, tests.sub_payload(w));
  foreach q in array array[
    format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'),
    format('select public.admin_subscription_request_reject(%L, %L)', r ->> 'id', 'x'),
    'select public.admin_subscription_requests()', 'select public.admin_billing_overview()',
    'select public.admin_plan_upsert(''{"code": "dukkan", "price_monthly": 0}'')',
    'select public.admin_payment_method_upsert(''{"name_ar": "x"}'')',
    'select public.admin_platform_settings_set(''{"whatsapp_number": "249912345678"}'')'] loop
    return next is(tests.sub_err(o, q) ->> 'code', 'INSUFFICIENT_PERMISSION', 'the company owner is not a platform admin: ' || left(q, 50));
  end loop;
  return next is(tests.sub_err(null, 'select public.admin_billing_overview()') ->> 'code', 'NOT_AUTHENTICATED', 'anonymous: NOT_AUTHENTICATED');
  return next is(tests.sub_err((w ->> 'acc')::uuid, format('select public.subscription_overview(%L)', c)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'an accountant (no settings.manage) cannot read the subscription page');
  return next is(tests.sub_err((w ->> 'acc')::uuid, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w))) ->> 'code',
                 'INSUFFICIENT_PERMISSION', '... nor submit a request');
  return next is((select status from public.subscription_requests where id = (r ->> 'id')::uuid), 'pending', 'nothing was decided');
  perform tests.as_user((w ->> 'acc')::uuid);
  return next is((select count(*)::int from public.subscription_requests), 0, 'the accountant reads no request row (RLS)');
  perform tests.as_postgres();
  return next ok(not has_function_privilege('anon', 'public.subscription_request_submit(uuid, jsonb)', 'execute'), 'anon cannot execute submit');
end $$;

-- ------------------------------------------------------------------ sub_06 cross-company isolation (rows, receipts, paths)
create or replace function tests.test_sub_06_isolation()
returns setof text language plpgsql as $$
declare
  a jsonb := tests.sub_world('06a'); b jsonb := tests.sub_world('06b');
  ca uuid := (a ->> 'company')::uuid; cb uuid := (b ->> 'company')::uuid; r jsonb; v_path text; e jsonb;
begin
  r := tests.sub_submit(a, tests.sub_payload(a));
  v_path := (select receipt_path from public.subscription_requests where id = (r ->> 'id')::uuid);
  perform tests.as_user((b ->> 'owner')::uuid);
  return next is((select count(*)::int from public.subscription_requests where company_id = ca), 0, 'owner B reads none of A''s requests');
  return next is((select count(*)::int from storage.objects where bucket_id = 'subscription-receipts' and name = v_path), 0,
                 'owner B cannot read A''s receipt image');
  perform tests.as_user((a ->> 'owner')::uuid);
  return next is((select count(*)::int from storage.objects where bucket_id = 'subscription-receipts' and name = v_path), 1,
                 'owner A reads the receipt image of his request');
  perform tests.as_user((a ->> 'acc')::uuid);
  return next is((select count(*)::int from storage.objects where bucket_id = 'subscription-receipts' and name = v_path), 0,
                 'a member without settings.manage cannot read it');
  perform tests.as_user((b ->> 'admin')::uuid);
  return next is((select count(*)::int from storage.objects where bucket_id = 'subscription-receipts' and name = v_path), 1,
                 'a platform admin reads it (to check the transfer)');
  perform tests.as_postgres();
  -- B cannot read A's page nor point a request at A's image
  return next is(tests.sub_err((b ->> 'owner')::uuid, format('select public.subscription_overview(%L)', ca)) ->> 'code', 'NOT_A_MEMBER',
                 'owner B cannot read A''s subscription page');
  e := tests.sub_err((b ->> 'owner')::uuid, format('select public.subscription_request_submit(%L, %L)', cb,
                     tests.sub_payload(b, jsonb_build_object('receipt_path', v_path))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'receipt_path/invalid',
                 'a request cannot name another company''s image');
  -- uploads: owner A into his folder only
  perform tests.as_user((a ->> 'owner')::uuid);
  return next lives_ok(format($q$insert into storage.objects (bucket_id, name) values ('subscription-receipts', %L)$q$, ca || '/x1.jpg'),
                       'the owner uploads into his company folder');
  return next throws_ok(format($q$insert into storage.objects (bucket_id, name) values ('subscription-receipts', %L)$q$, cb || '/x2.jpg'),
                        '42501', null, '... not into another company''s');
  perform tests.as_user((a ->> 'acc')::uuid);
  return next throws_ok(format($q$insert into storage.objects (bucket_id, name) values ('subscription-receipts', %L)$q$, ca || '/x3.jpg'),
                        '42501', null, 'a member without settings.manage cannot upload');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ sub_07 the paid limits are enforced (branches, users) with add-ons
create or replace function tests.test_sub_07_limits_enforced()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('07'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid; r jsonb; e jsonb;
begin
  -- dukkan: 1 branch, 3 users; +1 branch, +1 user => 2 branches, 4 users. Seats used: owner + accountant = 2
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "extra_users": 1, "amount": 19}'));
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_approve((r ->> 'id')::uuid, null);
  perform tests.set_claims(o);
  return next lives_ok(format($q$select public.branch_upsert(%L, '{"code": "B2", "name_ar": "فرع 2"}')$q$, c), 'the paid extra branch can be created');
  e := tests.sub_err(o, format($q$select public.branch_upsert(%L, '{"code": "B3", "name_ar": "فرع 3"}')$q$, c));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'max_branches/limit',
                 'one more branch than paid: max_branches/limit (the fix link leads to the subscription page)');
  perform tests.set_claims(o);
  perform public.member_invite(c, 'sub07-1@x.test', 'cashier', array[tests.branch_id(c, 'MAIN')]);
  perform public.member_invite(c, 'sub07-2@x.test', 'cashier', array[tests.branch_id(c, 'MAIN')]);
  e := tests.sub_err(o, format($q$select public.member_invite(%L, 'sub07-3@x.test', 'cashier', array[%L]::uuid[])$q$, c, tests.branch_id(c, 'MAIN')));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'max_users/limit',
                 'the fifth seat (3 + 1 paid) is refused: max_users/limit');
  perform tests.as_postgres();
  -- a request whose limits are below what the company uses is refused (2 branches, 4 seats used now)
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w)));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field') from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 'extra_branches/below_usage,extra_users/below_usage', 'a downgrade below the usage is refused');
end $$;

-- ------------------------------------------------------------------ sub_08 admin prices are used at request time and frozen
create or replace function tests.test_sub_08_prices_frozen()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('08'); c uuid := (w ->> 'company')::uuid; r jsonb; r2 jsonb;
begin
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1}'));
  return next is((r ->> 'total')::numeric, 17.00, 'priced with the admin prices (12 + 5)');
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_plan_upsert('{"code": "dukkan", "price_monthly": 20, "extra_branch_monthly": 9}');
  return next is((select total from public.subscription_requests where id = (r ->> 'id')::uuid), 17.0000, 'a later price edit leaves the request unchanged');
  perform public.admin_subscription_request_approve((r ->> 'id')::uuid, null);
  perform tests.as_postgres();
  return next is((select amount from public.subscription_events where request_id = (r ->> 'id')::uuid), 12.0000,
                 'the event records the amount PAID (12), not a recomputed price');
  r2 := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1}'));
  return next is((r2 ->> 'total')::numeric, 29.00, 'a new request takes the new prices (20 + 9)');
  return next is((select count(*)::int from audit.log where action = 'plan_upsert' and document_number = 'dukkan'
                    and new_data -> 'new' ->> 'price_monthly' = '20.0000'), 1, 'the price change is audited');
end $$;

-- ------------------------------------------------------------------ sub_09 validation
create or replace function tests.test_sub_09_validation()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('09'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid; e jsonb;
  errs text;
begin
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c,
         tests.sub_payload(w, jsonb_build_object('transaction_no', ' ', 'amount', 0, 'period', 'week', 'plan_code', 'nope',
           'transfer_date', '2020-01-01', 'receipt_path', c || '/missing.jpg', 'payment_method_id', gen_random_uuid(), 'x', 1))));
  errs := (select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field') from jsonb_array_elements(e -> 'detail' -> 'errors') x);
  return next is(errs, 'x/unknown', 'an unknown key is reported first, alone');
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c,
         tests.sub_payload(w, jsonb_build_object('transaction_no', ' ', 'amount', 0, 'period', 'week', 'plan_code', 'nope',
           'transfer_date', '2020-01-01', 'receipt_path', c || '/missing.jpg', 'payment_method_id', gen_random_uuid()))));
  errs := (select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field') from jsonb_array_elements(e -> 'detail' -> 'errors') x);
  return next is(errs, 'amount/invalid,payment_method_id/invalid,period/invalid,plan_code/invalid,receipt_path/not_found,transaction_no/required,transfer_date/invalid',
                 'every field is checked (transaction no. and receipt image are required)');
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w) - 'receipt_path'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'receipt_path/required',
                 'no receipt image: receipt_path/required');
  -- add-ons not offered: muassasa has unlimited users and no add-on price
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c,
         tests.sub_payload(w, '{"plan_code": "muassasa", "extra_branches": 1, "extra_users": 1}')));
  errs := (select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field') from jsonb_array_elements(e -> 'detail' -> 'errors') x);
  return next is(errs, 'extra_branches/not_offered,extra_users/not_offered', 'an add-on the plan does not price is not offered');
  -- an inactive method is refused
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_payment_method_upsert(jsonb_build_object('id', w ->> 'method', 'is_active', false));
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w)));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field' || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'payment_method_id/invalid',
                 'a stopped payment method is refused');
  perform tests.set_claims(o);
  return next is(jsonb_array_length(public.subscription_overview(c) -> 'methods'), 0, '... and no longer offered on the page');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ sub_10 overview and admin queue
create or replace function tests.test_sub_10_overview_queue()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('10'); c uuid := (w ->> 'company')::uuid; o jsonb; q jsonb; r jsonb;
begin
  perform tests.set_claims((w ->> 'owner')::uuid);
  o := public.subscription_overview(c);
  return next is(o -> 'company' ->> 'state', 'trial', 'a new company is on trial');
  return next is(o -> 'company' ->> 'reference_code', 'MZ-' || upper(left(replace(c::text, '-', ''), 8)), 'the reference code to write on the transfer');
  return next is((o -> 'usage' ->> 'branches')::int || '|' || (o -> 'usage' ->> 'users')::int, '1|2', 'usage: 1 branch, 2 seats');
  return next is((select count(*)::int from jsonb_array_elements(o -> 'methods') m where m ->> 'account_number' = '000-TEST'), 1,
                 'the active payment method with its account number');
  perform tests.as_postgres();
  update public.companies set trial_ends_at = now() - interval '1 day' where id = c;
  perform tests.set_claims((w ->> 'owner')::uuid);
  return next is(public.subscription_overview(c) -> 'company' ->> 'state', 'grace', 'ended 1 day ago: grace');
  perform tests.as_postgres();
  update public.companies set trial_ends_at = now() - interval '4 days' where id = c;
  perform tests.set_claims((w ->> 'owner')::uuid);
  return next is(public.subscription_overview(c) -> 'company' ->> 'state', 'read_only', 'ended 4 days ago: read_only');

  r := tests.sub_submit(w, tests.sub_payload(w));
  perform tests.set_claims((w ->> 'admin')::uuid);
  q := public.admin_subscription_requests(jsonb_build_object('request_id', r ->> 'id'));
  return next ok((q ->> 'pending_count')::int >= 1, 'the queue counts pending requests (the /admin badge)');
  return next is(q -> 'items' -> 0 ->> 'company_name', 'شركة 10', 'the queue item names the company');
  return next is(q -> 'items' -> 0 ->> 'transaction_no', 'TX-1', '... and the transaction number');
  return next is(tests.sub_err((w ->> 'admin')::uuid, 'select public.admin_subscription_requests(''{"limit": 0}'')') ->> 'code', 'VALIDATION_FAILED',
                 'bad filters are refused');
  perform tests.set_claims((w ->> 'admin')::uuid);
  perform public.admin_platform_settings_set('{"whatsapp_number": "+249 912-345-678"}');
  perform tests.set_claims((w ->> 'owner')::uuid);
  return next is(public.subscription_overview(c) ->> 'whatsapp_number', '+249912345678', 'the platform WhatsApp number reaches the page');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where action = 'payment_method_upsert' and record_id = (w ->> 'method')::uuid), 1,
                 'the payment-method creation is audited');
  return next ok(exists (select 1 from audit.log where action = 'platform_settings_set' and new_data -> 'new' ->> 'whatsapp_number' = '+249912345678'),
                 'payment-method and settings changes are audited');
end $$;

-- ------------------------------------------------------------------ sub_11 (fix round 1, m3) approve re-checks the usage against the limits granted
create or replace function tests.test_sub_11_approve_below_usage()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('11'); c uuid := (w ->> 'company')::uuid; r jsonb; e jsonb;
begin
  -- dukkan grants 1 branch, 3 users; the company has 1 branch and 2 seats when the owner sends it
  r := tests.sub_submit(w, tests.sub_payload(w));
  -- a branch is added afterwards (the trial allows 3)
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2');
  e := tests.sub_err((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is(e ->> 'code' || ' ' || (e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED extra_branches/below_usage', 'the approval refuses limits under the usage now (2 branches > 1)');
  return next is((select status from public.subscription_requests where id = (r ->> 'id')::uuid), 'pending', '... the request stays pending');
  return next is((select status || '|' || max_branches from public.companies where id = c), 'trial|3', '... and the company is unchanged');
  -- seats: back to 1 branch, then 2 more invites (4 seats > 3)
  update public.branches set is_active = false where company_id = c and code = 'B2';
  insert into public.company_members (company_id, invited_email, role, all_branches, status, invite_expires_at)
  values (c, 's11a@x.test', 'accountant', true, 'invited', now() + interval '7 days'),
         (c, 's11b@x.test', 'accountant', true, 'invited', now() + interval '7 days');
  e := tests.sub_err((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'extra_users/below_usage',
                 'seats above the granted users: extra_users/below_usage');
end $$;
