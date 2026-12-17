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
  perform tests.set_admin_claims(v_a);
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

-- the same as the platform admin in a two-step session (aal2, T005 Task 13b: every admin_* RPC needs it)
create or replace function tests.sub_err_admin(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  perform tests.set_admin_claims(p_user);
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
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_reject((r ->> 'id')::uuid, 'test');
  r := tests.sub_submit(w, tests.sub_payload(w, '{"period": "year", "extra_branches": 1, "extra_users": 1}'));
  -- year: 100 + (5 + 2) x 12 = 184
  return next is((r ->> 'total')::numeric, 184.00, 'year: yearly price 100 + (1 x 5 + 1 x 2) x 12 = 184');
  -- a plan with no yearly price: 12 x monthly
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
      period_price, total, max_branches, payment_method_id, payment_method_name, transaction_no, transfer_date, amount_paid, receipt_path)
      values (%L, 'SR-X', gen_random_uuid(), 'dukkan', 'month', 'USD', 1, 1, 1, 1, %L, 'b', 't', current_date, 1, 'p')$q$, c, w ->> 'method'),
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
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  return next is(tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'not_pending', 'approving twice: status/not_pending');

  -- an expired company (read-only for days): from now
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '20 days' where id = c;
  return next ok(not private.company_write_allowed(c), 'the expired company cannot write');
  r := tests.sub_submit(w, tests.sub_payload(w));   -- a read-only company can still submit
  return next is(r ->> 'status', 'pending', 'a read-only company can submit a request');
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  return next is(tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_reject(%L, %L)', r ->> 'id', ' ')) -> 'detail' -> 'errors' -> 0 ->> 'code',
                 'required', 'a rejection needs a reason');
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  perform tests.as_admin((b ->> 'admin')::uuid);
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
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  -- a request whose limits are below what the company uses is refused (2 branches, 4 seats used now). 10c: inside the paid period this is
  -- a downgrade (a credit, nothing to pay), so it is sent without the payment keys
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c,
         tests.sub_payload(w) - 'amount' - 'payment_method_id' - 'receipt_path' - 'transaction_no' - 'transfer_date'));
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
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  q := public.admin_subscription_requests(jsonb_build_object('request_id', r ->> 'id'));
  return next ok((q ->> 'pending_count')::int >= 1, 'the queue counts pending requests (the /admin badge)');
  return next is(q -> 'items' -> 0 ->> 'company_name', 'شركة 10', 'the queue item names the company');
  return next is(q -> 'items' -> 0 ->> 'transaction_no', 'TX-1', '... and the transaction number');
  return next is(tests.sub_err_admin((w ->> 'admin')::uuid, 'select public.admin_subscription_requests(''{"limit": 0}'')') ->> 'code', 'VALIDATION_FAILED',
                 'bad filters are refused');
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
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
  e := tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is(e ->> 'code' || ' ' || (e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED extra_branches/below_usage', 'the approval refuses limits under the usage now (2 branches > 1)');
  return next is((select status from public.subscription_requests where id = (r ->> 'id')::uuid), 'pending', '... the request stays pending');
  return next is((select status || '|' || max_branches from public.companies where id = c), 'trial|3', '... and the company is unchanged');
  -- seats: back to 1 branch, then 2 more invites (4 seats > 3)
  update public.branches set is_active = false where company_id = c and code = 'B2';
  insert into public.company_members (company_id, invited_email, role, all_branches, status, invite_expires_at)
  values (c, 's11a@x.test', 'accountant', true, 'invited', now() + interval '7 days'),
         (c, 's11b@x.test', 'accountant', true, 'invited', now() + interval '7 days');
  e := tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is((e -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (e -> 'detail' -> 'errors' -> 0 ->> 'code'), 'extra_users/below_usage',
                 'seats above the granted users: extra_users/below_usage');
end $$;

-- ================================================================== T005 Task 10c: plan change with proration and a company credit
-- An approved request whose paid period is rewritten to [now - p_before days, now + p_after days] (D = p_before + p_after, R = p_after):
-- the current paid period of decision I, with exact whole days.
create or replace function tests.sub_paid(w jsonb, p_extra jsonb, p_before int, p_after int)
returns uuid language plpgsql as $$
declare c uuid := (w ->> 'company')::uuid; r jsonb;
begin
  r := tests.sub_submit(w, tests.sub_payload(w, p_extra));
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_approve((r ->> 'id')::uuid, null);
  perform tests.as_postgres();
  update public.subscription_requests set period_start = now() - make_interval(days => p_before), period_end = now() + make_interval(days => p_after)
   where id = (r ->> 'id')::uuid;
  update public.companies set status = 'active', subscription_ends_at = now() + make_interval(days => p_after) where id = c;
  return (r ->> 'id')::uuid;
end $$;

-- the payload without the payment keys (nothing to pay)
create or replace function tests.sub_nopay(p jsonb)
returns jsonb language sql as $$ select p - 'amount' - 'payment_method_id' - 'receipt_path' - 'transaction_no' - 'transfer_date' $$;

create or replace function tests.sub_approve(w jsonb, p_id uuid)
returns jsonb language plpgsql as $$
declare a jsonb;
begin
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  a := public.admin_subscription_request_approve(p_id, null);
  perform tests.as_postgres();
  return a;
end $$;

create or replace function tests.sub_errs(e jsonb)
returns text language sql as $$
  select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by x ->> 'field', x ->> 'code') from jsonb_array_elements(e -> 'detail' -> 'errors') x
$$;

-- ------------------------------------------------------------------ sub_12 upgrade mid-period: pays the difference, end unchanged, limits now
create or replace function tests.test_sub_12_upgrade_mid_period()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('12'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid;
  b uuid; r jsonb; a jsonb; v_end timestamptz; e jsonb;
begin
  b := tests.sub_paid(w, '{}', 10, 20);                       -- dukkan month 12, D = 30, R = 20
  v_end := (select subscription_ends_at from public.companies where id = c);
  perform tests.set_claims(o);
  return next is(public.subscription_overview(c) -> 'current' ->> 'request_id', b::text, 'the page knows the current paid period (its basis)');
  perform tests.as_postgres();
  -- the basis is the current period: a yearly change is refused
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w, '{"extra_branches": 1, "period": "year"}')));
  return next is(tests.sub_errs(e), 'period/change_basis', 'a change keeps the current period basis (month): period/change_basis');
  -- + 1 branch: 17 / month. current 12 x 20/30 = 8.00, new 17 x 20/30 = 11.33, due 3.33
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 3.33}'));
  return next is(r ->> 'mode', 'change', 'different terms inside a paid period: mode change');
  return next is((r -> 'quote' ->> 'remaining_days')::int || '/' || (r -> 'quote' ->> 'period_days')::int, '20/30', 'remaining 20 of 30 days');
  return next is((r -> 'quote' ->> 'current_value')::numeric || '|' || (r -> 'quote' ->> 'new_value')::numeric || '|' || (r -> 'quote' ->> 'difference')::numeric,
                 '8.00|11.33|3.33', 'value of the remainder 8.00, new value 11.33, difference 3.33');
  return next is((r ->> 'amount_due')::numeric, 3.33, 'the customer pays only the difference');
  return next is((select total || '|' || period_price || '|' || base_request_id::text from public.subscription_requests where id = (r ->> 'id')::uuid),
                 '3.3300|17.0000|' || b, 'frozen: total = the amount due, period_price = the new full month, the base request');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((select subscription_ends_at from public.companies where id = c), v_end, 'the period end does not change');
  return next is((select max_branches || '|' || max_terminals from public.companies where id = c), '2|2', 'the new limits apply at approval');
  return next is((a ->> 'amount_due')::numeric || '|' || (a ->> 'credit_used')::numeric || '|' || (a ->> 'credit_earned')::numeric, '3.33|0.00|0.00',
                 'approved: 3.33 due, no credit used or earned');
  return next is((select period_end from public.subscription_requests where id = (r ->> 'id')::uuid), v_end, 'the change request covers the same period');
  return next is((select count(*)::int from public.company_credit_movements where company_id = c), 0, 'an upgrade writes no credit');
  return next is((select event || '|' || amount::numeric(20,2) from public.subscription_events where request_id = (r ->> 'id')::uuid), 'activated|3.33',
                 'the event: activated, the amount paid');
  perform tests.set_claims(o);
  return next lives_ok(format($q$select public.branch_upsert(%L, '{"code": "B2", "name_ar": "فرع 2"}')$q$, c), 'the extra branch can be used at once');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ sub_13 downgrade mid-period: a credit, limits now, below_usage refused
create or replace function tests.test_sub_13_downgrade_credit()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('13'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid;
  b uuid; r jsonb; a jsonb; v_end timestamptz; e jsonb;
begin
  b := tests.sub_paid(w, '{"extra_branches": 1, "extra_users": 1}', 15, 15);   -- 19 / month, D = 30, R = 15
  v_end := (select subscription_ends_at from public.companies where id = c);
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2');
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_nopay(tests.sub_payload(w))));
  return next is(tests.sub_errs(e), 'extra_branches/below_usage', 'a downgrade under the branches in use is refused at submit');
  update public.branches set is_active = false where company_id = c and code = 'B2';
  -- back to plain dukkan: current 19 x 15/30 = 9.50, new 12 x 15/30 = 6.00 => credit 3.50, nothing to pay
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w)));
  return next is(tests.sub_errs(e), 'amount/not_needed,payment_method_id/not_needed,receipt_path/not_needed,transaction_no/not_needed,transfer_date/not_needed',
                 'nothing is due: the payment keys are not needed');
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));
  return next is((r ->> 'mode') || '|' || (r ->> 'amount_due')::numeric || '|' || (r -> 'quote' ->> 'credit_earned')::numeric, 'change|0.00|3.50',
                 'downgrade: due 0, credit earned 3.50 (shown before sending)');
  return next is((select amount_paid || '|' || coalesce(transaction_no, 'none') from public.subscription_requests where id = (r ->> 'id')::uuid),
                 '0.0000|none', 'no transfer is recorded');
  -- a branch comes back before the approval: refused at approve too
  update public.branches set is_active = true where company_id = c and code = 'B2';
  e := tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is(tests.sub_errs(e), 'extra_branches/below_usage', '... and at approval');
  update public.branches set is_active = false where company_id = c and code = 'B2';
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((select max_branches || '|' || max_users || '|' || plan_code from public.companies where id = c), '1|3|dukkan', 'the lower limits apply at approval');
  return next is((select subscription_ends_at from public.companies where id = c), v_end, 'the end does not move');
  return next is((select amount || '|' || reason || '|' || currency from public.company_credit_movements where request_id = (r ->> 'id')::uuid),
                 '3.5000|downgrade|USD', 'a company credit of 3.50 is written');
  return next is((a ->> 'credit_balance')::numeric, 3.50, 'the balance is 3.50');
  perform tests.set_claims(o);
  return next is(public.subscription_overview(c) -> 'credit' -> 'balances' -> 0 ->> 'balance', '3.5000', 'the owner sees his credit');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where table_name = 'company_credit_movements' and record_id =
                    (select id from public.company_credit_movements where request_id = (r ->> 'id')::uuid)), 1, 'the credit row is audited');
end $$;

-- ------------------------------------------------------------------ sub_14 a renewal consumes the credit (partial and full; leftover stays)
create or replace function tests.test_sub_14_renewal_uses_credit()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('14'); c uuid := (w ->> 'company')::uuid; b uuid; r jsonb; a jsonb; v_end timestamptz;
begin
  b := tests.sub_paid(w, '{"extra_branches": 1, "extra_users": 1}', 15, 15);
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));             -- credit 3.50 (sub_13)
  perform tests.sub_approve(w, (r ->> 'id')::uuid);
  v_end := (select subscription_ends_at from public.companies where id = c);
  -- same terms (dukkan, no add-ons): a renewal; 12 - 3.50 = 8.50
  r := tests.sub_submit(w, tests.sub_payload(w, '{"amount": 8.5}'));
  return next is((r ->> 'mode') || '|' || (r -> 'quote' ->> 'credit_used')::numeric || '|' || (r ->> 'amount_due')::numeric, 'renew|3.50|8.50',
                 'a renewal: full price 12, credit used 3.50, due 8.50');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next ok((select subscription_ends_at from public.companies where id = c) between v_end + interval '1 month' - interval '1 minute'
                   and v_end + interval '1 month' + interval '1 minute', 'the renewal starts at the current end');
  return next is((a ->> 'credit_balance')::numeric, 0.00, 'the whole credit is used (partial cover)');
  return next is((select amount || '|' || reason from public.company_credit_movements where request_id = (r ->> 'id')::uuid), '-3.5000|applied',
                 'an applied movement of -3.50');

  -- full cover: a year with 2 extra branches (220) is cut to a plain year (100) after 100 of 365 days: credit 159.73 - 72.60 = 87.13
  w := tests.sub_world('14b'); c := (w ->> 'company')::uuid;
  b := tests.sub_paid(w, '{"period": "year", "extra_branches": 2}', 100, 265);
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w, '{"period": "year"}')));
  return next is((r -> 'quote' ->> 'credit_earned')::numeric, 87.13, 'yearly downgrade: credit 87.13');
  perform tests.sub_approve(w, (r ->> 'id')::uuid);
  -- a monthly renewal of the same terms (12) is fully covered: nothing to pay, 75.13 left
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));
  return next is((r ->> 'mode') || '|' || (r ->> 'amount_due')::numeric || '|' || (r -> 'quote' ->> 'credit_used')::numeric, 'renew|0.00|12.00',
                 'the credit covers the whole renewal: due 0');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'credit_balance')::numeric, 75.13, 'the leftover credit stays (75.13)');
  return next is((select amount from public.subscription_events where request_id = (r ->> 'id')::uuid), 0.0000, 'the event records 0 paid');
end $$;

-- ------------------------------------------------------------------ sub_15 trial: full price; a change before the paid period starts (R = D)
create or replace function tests.test_sub_15_change_trial()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('15'); c uuid := (w ->> 'company')::uuid; r jsonb; a jsonb; v_trial timestamptz; v_end timestamptz;
begin
  v_trial := (select trial_ends_at from public.companies where id = c);
  r := tests.sub_submit(w, tests.sub_payload(w));
  return next is((r ->> 'mode') || '|' || (r ->> 'amount_due')::numeric, 'renew|12.00', 'on trial: a first purchase at the full price');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'period_start')::timestamptz, v_trial, 'the paid period starts at the trial end');
  return next is((select max_branches from public.companies where id = c), 1, 'the plan limits apply at approval');
  v_end := (select subscription_ends_at from public.companies where id = c);
  -- still in the trial: the paid month has not started, so its whole value is converted
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 5}'));
  return next is((r ->> 'mode') || '|' || (r -> 'quote' ->> 'remaining_days') || '=' || (r -> 'quote' ->> 'period_days'),
                 'change|' || (r -> 'quote' ->> 'period_days') || '=' || (r -> 'quote' ->> 'period_days'), 'a change before the period starts: R = D');
  return next is((r ->> 'amount_due')::numeric, 5.00, 'due = 17 - 12 = 5.00');
  perform tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((select subscription_ends_at || '|' || max_branches from public.companies where id = c), v_end || '|2', 'end unchanged, 2 branches now');
end $$;

-- ------------------------------------------------------------------ sub_16 approval on a later day recomputes; stale and queued changes
create or replace function tests.test_sub_16_approve_recomputes()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('16'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid;
  b uuid; r jsonb; a jsonb; q jsonb; e jsonb;
begin
  b := tests.sub_paid(w, '{}', 10, 20);
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 3.33}'));   -- due 3.33 today
  -- five days pass before the admin looks: R = 15, current 6.00, new 8.50, due 2.50
  update public.subscription_requests set period_start = period_start - interval '5 days', period_end = period_end - interval '5 days' where id = b;
  update public.companies set subscription_ends_at = subscription_ends_at - interval '5 days' where id = c;
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  q := public.admin_subscription_requests(jsonb_build_object('request_id', r ->> 'id'));
  perform tests.as_postgres();
  return next is((q -> 'items' -> 0 -> 'quote' ->> 'amount_due')::numeric || '|' || (q -> 'items' -> 0 -> 'quote_now' ->> 'amount_due')::numeric,
                 '3.33|2.50', 'the admin sees the submitted due (3.33) and what approving now computes (2.50)');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'submitted_due')::numeric || '|' || (a ->> 'amount_due')::numeric || '|' || (a -> 'quote' ->> 'remaining_days'), '3.33|2.50|15',
                 'approval recomputes with the days left now');
  return next is((select (quote ->> 'amount_due')::numeric || '|' || (approved_quote ->> 'amount_due')::numeric from public.subscription_requests
                   where id = (r ->> 'id')::uuid), '3.33|2.50', 'both quotes stay on the request');
  return next ok((select payment_note like '%change due 2.50%' and amount = 3.33 from public.subscription_events where request_id = (r ->> 'id')::uuid),
                 'the event records the amount paid (3.33) and the actual due (2.50)');

  -- stale: a change whose base period ended before the approval
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));                           -- back to 0 extras: a credit
  update public.subscription_requests set period_end = now() - interval '1 hour'
   where company_id = c and status = 'approved' and period_end = (select subscription_ends_at from public.companies where id = c);
  update public.companies set subscription_ends_at = now() - interval '1 hour' where id = c;
  e := tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is(tests.sub_errs(e), 'status/stale', 'the base period ended: status/stale');
  return next is((select status from public.subscription_requests where id = (r ->> 'id')::uuid), 'pending', '... nothing changed');
  return next is((select count(*)::int from public.company_credit_movements where company_id = c), 0, '... and no credit written');
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  perform public.admin_subscription_request_reject((r ->> 'id')::uuid, 'انتهت الفترة');
  perform tests.as_postgres();

  -- queued: an early renewal approved, then a change is refused (it would cover only part of the paid time)
  w := tests.sub_world('16b'); c := (w ->> 'company')::uuid; o := (w ->> 'owner')::uuid;
  b := tests.sub_paid(w, '{}', 10, 20);
  r := tests.sub_submit(w, tests.sub_payload(w));
  perform tests.sub_approve(w, (r ->> 'id')::uuid);                                           -- next month paid
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w, '{"extra_branches": 1}')));
  return next is(tests.sub_errs(e), 'plan_code/renewal_queued', 'a change while a renewal is queued: plan_code/renewal_queued');
end $$;

-- ------------------------------------------------------------------ sub_17 the credit ledger: isolation, no direct writes, admin view
create or replace function tests.test_sub_17_credit_isolation()
returns setof text language plpgsql as $$
declare a jsonb := tests.sub_world('17a'); b jsonb := tests.sub_world('17b'); ca uuid := (a ->> 'company')::uuid; r jsonb; o jsonb;
begin
  perform tests.sub_paid(a, '{"extra_branches": 1}', 15, 15);
  r := tests.sub_submit(a, tests.sub_nopay(tests.sub_payload(a)));
  perform tests.sub_approve(a, (r ->> 'id')::uuid);                                           -- credit 8.50 - 6.00 = 2.50
  perform tests.as_user((a ->> 'owner')::uuid);
  return next is((select count(*)::int from public.company_credit_movements), 1, 'owner A reads his credit movement');
  perform tests.as_user((b ->> 'owner')::uuid);
  return next is((select count(*)::int from public.company_credit_movements where company_id = ca), 0, 'owner B reads none of A''s');
  perform tests.as_user((a ->> 'acc')::uuid);
  return next is((select count(*)::int from public.company_credit_movements), 0, 'a member without settings.manage reads none');
  perform tests.as_user((a ->> 'owner')::uuid);
  return next throws_ok(format($q$insert into public.company_credit_movements (company_id, request_id, currency, amount, reason)
                                 values (%L, %L, 'USD', 100, 'downgrade')$q$, ca, r ->> 'id'), '42501', null, 'no one writes the ledger directly');
  return next throws_ok(format($q$update public.company_credit_movements set amount = 999 where company_id = %L$q$, ca), '42501', null, '... nor edits it');
  perform tests.as_postgres();
  return next is(tests.sub_err((b ->> 'owner')::uuid, format('select public.subscription_overview(%L)', ca)) ->> 'code', 'NOT_A_MEMBER',
                 'owner B cannot read A''s balance through the page');
  perform tests.set_admin_claims((b ->> 'admin')::uuid);
  o := public.admin_billing_overview();
  perform tests.as_postgres();
  return next is((select (x ->> 'balance')::numeric from jsonb_array_elements(o -> 'credits') x where x ->> 'company_id' = ca::text), 2.50,
                 'a platform admin sees the balance per company');
  return next is((select x -> 'movements' -> 0 ->> 'reason' from jsonb_array_elements(o -> 'credits') x where x ->> 'company_id' = ca::text), 'downgrade',
                 '... and its movements');
  return next is(o ->> 'credits_truncated', 'false', 'the list is whole (fix round 1, m7: flagged when cut at 200)');
  return next is(tests.sub_err((a ->> 'owner')::uuid, 'select public.admin_billing_overview()') ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'the owner cannot read the platform credit list');
  return next ok(not has_function_privilege('authenticated', 'private.subscription_quote(uuid, text, int, int, text, text, numeric, timestamptz)', 'execute'),
                 'the quote helper is not callable by API roles');
end $$;

-- ------------------------------------------------------------------ sub_18 the rounding table (identical in src/features/billing/__tests__/proration.test.ts)
-- cur_price, new_price, D, R => current value, new value, difference; each value half-up to the cent on its own.
create or replace function tests.test_sub_18_rounding_table()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('18'); c uuid := (w ->> 'company')::uuid; b uuid; t record; q jsonb;
begin
  b := tests.sub_paid(w, '{}', 10, 20);
  for t in select * from (values
    -- proration-table:begin
    (12.00, 17.00, 30, 20, 8.00, 11.33, 3.33),
    (19.00, 12.00, 30, 15, 9.50, 6.00, -3.50),
    (220.00, 100.00, 365, 265, 159.73, 72.60, -87.13),
    (0.01, 0.03, 2, 1, 0.01, 0.02, 0.01),
    (10.00, 20.00, 31, 31, 10.00, 20.00, 10.00),
    (29.00, 59.00, 31, 1, 0.94, 1.90, 0.96),
    (1.05, 0.15, 28, 14, 0.53, 0.08, -0.45),
    (100.00, 100.01, 366, 183, 50.00, 50.01, 0.01),
    (590.00, 290.00, 365, 1, 1.62, 0.79, -0.83),
    (17.00, 12.00, 31, 30, 16.45, 11.61, -4.84)
    -- proration-table:end
  ) v(cur, new, d, rem, cur_value, new_value, diff) loop
    update public.subscription_requests set period_price = t.cur, period_start = now() - make_interval(days => t.d - t.rem),
           period_end = now() + make_interval(days => t.rem) where id = b;
    update public.companies set subscription_ends_at = now() + make_interval(days => t.rem) where id = c;
    q := private.subscription_quote(c, 'dukkan', 1, 0, 'month', 'USD', t.new, now());
    return next is((q ->> 'current_value')::numeric || '|' || (q ->> 'new_value')::numeric || '|' || (q ->> 'difference')::numeric,
                   t.cur_value || '|' || t.new_value || '|' || t.diff,
                   format('%s -> %s, %s of %s days', t.cur, t.new, t.rem, t.d));
  end loop;
end $$;

-- ------------------------------------------------------------------ sub_19 the worked example of docs/ops/subscriptions.md §6 (a chain)
create or replace function tests.test_sub_19_worked_example()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('19'); c uuid := (w ->> 'company')::uuid; r jsonb; a jsonb;
begin
  perform tests.sub_paid(w, '{}', 10, 20);                                                    -- day 11 of a 30-day month at 12
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 3.33}'));
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'amount_due')::numeric, 3.33, 'day 11, add a branch: 11.33 - 8.00 = 3.33');
  -- five days later (day 16): both requests of the period move back together
  update public.subscription_requests set period_start = period_start - interval '5 days', period_end = period_end - interval '5 days'
   where company_id = c and status = 'approved';
  update public.companies set subscription_ends_at = subscription_ends_at - interval '5 days' where id = c;
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));
  return next is((r -> 'quote' ->> 'current_value')::numeric || '|' || (r -> 'quote' ->> 'new_value')::numeric, '8.50|6.00',
                 'day 16, back to no add-on: the current value uses the CHANGE''s frozen price (17), 8.50 vs 6.00');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'credit_earned')::numeric || '|' || (a ->> 'credit_balance')::numeric, '2.50|2.50', 'credit 2.50');
  r := tests.sub_submit(w, tests.sub_payload(w, '{"amount": 9.5}'));
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'mode') || '|' || (a ->> 'credit_used')::numeric || '|' || (a ->> 'amount_due')::numeric || '|' || (a ->> 'credit_balance')::numeric,
                 'renew|2.50|9.50|0.00', 'the renewal: 12 - 2.50 = 9.50, balance 0');
end $$;

-- ================================================================== Task 10c fix round 1 (m2, m3, m4)
-- ------------------------------------------------------------------ sub_20 below_usage in renew mode; same-day up then down nets 0
create or replace function tests.test_sub_20_renew_below_usage_and_round_trip()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('20'); c uuid := (w ->> 'company')::uuid; o uuid := (w ->> 'owner')::uuid; e jsonb; r jsonb; a jsonb;
begin
  -- on trial (renew mode, payment keys sent): 2 active branches > dukkan's 1 => only below_usage, no not_needed
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2');
  e := tests.sub_err(o, format('select public.subscription_request_submit(%L, %L)', c, tests.sub_payload(w)));
  return next is(tests.sub_errs(e), 'extra_branches/below_usage', 'renew with the transfer details: below_usage alone');
  update public.branches set is_active = false where company_id = c and code = 'B2';
  -- same day: + 1 branch (pays 3.33), then back (earns 11.33 - 8.00 = 3.33): nets 0
  w := tests.sub_world('20b'); c := (w ->> 'company')::uuid;
  perform tests.sub_paid(w, '{}', 10, 20);
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 3.33}'));
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((a ->> 'credit_earned')::numeric || '|' || (a ->> 'credit_balance')::numeric, '3.33|3.33',
                 'an upgrade and its undo on the same day: the 3.33 paid comes back as 3.33 of credit');
end $$;

-- ------------------------------------------------------------------ sub_21 a year across 29 February, from real dates; a suspended company
create or replace function tests.test_sub_21_leap_year_and_suspended()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('21'); c uuid := (w ->> 'company')::uuid; b uuid; q jsonb; r jsonb; a jsonb;
begin
  b := tests.sub_paid(w, '{"period": "year"}', 10, 355);                                  -- dukkan year 100
  update public.subscription_requests set period_start = '2028-01-15 00:00+00', period_end = '2029-01-15 00:00+00' where id = b;
  update public.companies set subscription_ends_at = '2029-01-15 00:00+00' where id = c;
  q := private.subscription_quote(c, 'dukkan', 1, 0, 'year', 'USD', 160, '2028-03-01 00:00+00');
  return next is((q ->> 'period_days') || '|' || (q ->> 'remaining_days') || '|' || (q ->> 'current_value')::numeric || '|' || (q ->> 'new_value')::numeric
                 || '|' || (q ->> 'difference')::numeric, '366|320|87.43|139.89|52.46',
                 '2028-01-15 .. 2029-01-15 has 366 days (29 Feb); on 1 March 320 are left: 87.43 -> 139.89');
  -- a suspended company with a paid period: the change is accepted, its limits apply, it stays suspended
  w := tests.sub_world('21b'); c := (w ->> 'company')::uuid;
  perform tests.sub_paid(w, '{}', 10, 20);
  update public.companies set status = 'suspended' where id = c;
  r := tests.sub_submit(w, tests.sub_payload(w, '{"extra_branches": 1, "amount": 3.33}'));
  return next is(r ->> 'mode', 'change', 'a suspended company: still a change inside its paid period');
  a := tests.sub_approve(w, (r ->> 'id')::uuid);
  return next is((select status || '|' || max_branches from public.companies where id = c), 'suspended|2', 'the limits apply, the company stays suspended');
end $$;

-- ------------------------------------------------------------------ sub_22 (m2, m3) sent with nothing to pay, something due now: stale
create or replace function tests.test_sub_22_free_request_now_due()
returns setof text language plpgsql as $$
declare w jsonb := tests.sub_world('22'); c uuid := (w ->> 'company')::uuid; b uuid; r jsonb; e jsonb; q jsonb;
begin
  b := tests.sub_paid(w, '{}', 10, 20);
  insert into public.company_credit_movements (company_id, request_id, currency, amount, reason) values (c, b, 'USD', 20, 'downgrade');
  r := tests.sub_submit(w, tests.sub_nopay(tests.sub_payload(w)));                          -- renewal 12, all from the credit
  return next is((r ->> 'amount_due')::numeric, 0.00, 'a renewal covered by the credit: nothing to pay');
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  q := public.admin_subscription_requests(jsonb_build_object('request_id', r ->> 'id'));
  return next is(q -> 'items' -> 0 ->> 'stale_now', 'false', 'the queue: approvable');
  perform tests.as_postgres();
  -- the frozen price is raised behind its back (30 > 20 of credit): something would be due with no transfer
  update public.subscription_requests set period_price = 30 where id = (r ->> 'id')::uuid;
  perform tests.set_admin_claims((w ->> 'admin')::uuid);
  q := public.admin_subscription_requests(jsonb_build_object('request_id', r ->> 'id'));
  return next is(q -> 'items' -> 0 ->> 'stale_now', 'true', 'the queue flags it: approving would be refused');
  perform tests.as_postgres();
  e := tests.sub_err_admin((w ->> 'admin')::uuid, format('select public.admin_subscription_request_approve(%L, null)', r ->> 'id'));
  return next is(tests.sub_errs(e), 'status/stale', 'no transfer but 10 due now: status/stale');
  return next is((select count(*)::int from public.company_credit_movements where request_id = (r ->> 'id')::uuid), 0, '... no credit spent');
end $$;
