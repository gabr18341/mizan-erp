-- Task 6: request rate limiting (private.hit, private.check_request, rate_hits, rate_limit_rules).
-- Hits are append-only rows (hit_at = clock_timestamp()); "moving the window" shifts the hit_at of the
-- specific key's rows back in time.

create or replace function tests.test_rate_limit_01_hit_limit_and_retry_after()
returns setof text language plpgsql as $$
declare
  i int; v_ok boolean := true; v_detail text; v_state text; v_msg text;
begin
  begin
    for i in 1..120 loop perform private.hit('u:A', 120, 60); end loop;
  exception when others then v_ok := false;
  end;
  return next ok(v_ok, '120 hits within the limit pass');
  return next is((select count(*) from private.rate_hits where key = 'u:A'), 120::bigint, '120 rows recorded');
  begin
    perform private.hit('u:A', 120, 60);
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_detail = pg_exception_detail;
  end;
  return next is(v_state, 'PT429', '121st hit => sqlstate PT429');
  return next is(v_msg, 'RATE_LIMITED', 'message RATE_LIMITED');
  return next ok(v_detail::jsonb ? 'retry_after'
                 and (v_detail::jsonb ->> 'retry_after')::int between 1 and 60,
                 'detail carries retry_after in 1..60');
end $$;

create or replace function tests.test_rate_limit_02_other_key_unaffected()
returns setof text language plpgsql as $$
declare i int;
begin
  for i in 1..5 loop perform private.hit('u:A', 5, 60); end loop;
  return next throws_ok($q$select private.hit('u:A', 5, 60)$q$, 'PT429', 'RATE_LIMITED', 'A blocked');
  return next lives_ok($q$select private.hit('u:B', 5, 60)$q$, 'B unaffected');
end $$;

create or replace function tests.test_rate_limit_03_old_hits_leave_the_window()
returns setof text language plpgsql as $$
declare i int;
begin
  for i in 1..3 loop perform private.hit('u:W', 3, 60); end loop;
  return next throws_ok($q$select private.hit('u:W', 3, 60)$q$, 'PT429', 'RATE_LIMITED', 'blocked in window');
  -- relative to now() (the window's anchor: the transaction start), not to the hit's clock time, so the elapsed time of the suite does not matter
  update private.rate_hits set hit_at = now() - interval '2 minutes' where key = 'u:W';
  return next lives_ok($q$select private.hit('u:W', 3, 60)$q$, 'passes once the old hits left the window');
  return next is((select count(*) from private.rate_hits
                   where key = 'u:W' and hit_at > now() - interval '1 minute'), 1::bigint, 'window holds only the new hit');
end $$;

create or replace function tests.test_rate_limit_04_hit_validation()
returns setof text language plpgsql as $$
begin
  return next throws_ok($q$select private.hit(null, 5, 60)$q$, 'P0001', 'VALIDATION_FAILED', 'null key');
  return next throws_ok($q$select private.hit('k', null, 60)$q$, 'P0001', 'VALIDATION_FAILED', 'null max');
  return next throws_ok($q$select private.hit('k', 0, 60)$q$, 'P0001', 'VALIDATION_FAILED', 'max < 1');
  return next throws_ok($q$select private.hit('k', 5, 0)$q$, 'P0001', 'VALIDATION_FAILED', 'window 0');
  return next throws_ok($q$select private.hit('k', 5, 3601)$q$, 'P0001', 'VALIDATION_FAILED', 'window > 3600');
  return next throws_ok($q$select private.hit('k', 5, null)$q$, 'P0001', 'VALIDATION_FAILED', 'null window');
  return next is((select count(*) from private.rate_hits where key = 'k'), 0::bigint, 'invalid calls record nothing');
end $$;

create or replace function tests.test_rate_limit_05_get_and_unset_method_do_not_count()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl5g@x.test'); v_before bigint;
begin
  perform tests.set_claims(v_u);
  select count(*) into v_before from private.rate_hits;
  perform set_config('request.method', 'GET', true);
  perform set_config('request.path', '/rpc/approval_request', true);
  perform private.check_request();
  perform set_config('request.method', 'HEAD', true);
  perform private.check_request();
  perform set_config('request.method', 'GET', true);
  perform set_config('request.headers', '{"content-length":"3000000"}', true);
  return next lives_ok($q$select private.check_request()$q$, 'GET ignores content-length');
  execute 'reset request.method';
  return next lives_ok($q$select private.check_request()$q$, 'unset method is ignored');
  return next is((select count(*) from private.rate_hits), v_before, 'nothing was written');
end $$;

create or replace function tests.test_rate_limit_06_post_counts_per_user_as_authenticated()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl6@x.test'); v_o uuid := tests.create_user('rl6o@x.test'); i int; v_n bigint;
begin
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/some_rpc', true);
  perform set_config('request.headers', '{"content-length":"100"}', true);
  perform tests.as_user(v_u);                              -- really executes as role authenticated
  for i in 1..120 loop perform private.check_request(); end loop;
  begin
    perform private.check_request();
  exception when others then
    v_n := -1;
    if sqlstate <> 'PT429' then v_n := -2; end if;
  end;
  perform tests.as_postgres();
  return next is((select count(*) from private.rate_hits where key = 'u:' || v_u), 120::bigint, 'POSTs counted under u:<uid>');
  return next is(v_n, -1::bigint, '121st POST as authenticated => PT429');
  perform tests.as_user(v_o);
  return next lives_ok($q$select private.check_request()$q$, 'another user unaffected');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_rate_limit_07_payload_too_large()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl7@x.test');
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/x', true);
  perform set_config('request.headers', '{"content-length":"3000000"}', true);
  return next throws_ok($q$select private.check_request()$q$, 'PT413', 'PAYLOAD_TOO_LARGE', '3 MB => PT413');
  perform set_config('request.headers', '{"content-length":"2097152"}', true);
  return next lives_ok($q$select private.check_request()$q$, 'exactly 2 MB is allowed');
  perform set_config('request.headers', '{"content-length":"abc"}', true);
  return next lives_ok($q$select private.check_request()$q$, 'garbage content-length is ignored');
  perform set_config('request.headers', '{bad', true);
  return next lives_ok($q$select private.check_request()$q$, 'malformed request.headers is ignored (no 500)');
  execute 'reset request.headers';
  execute 'reset request.path';
  return next lives_ok($q$select private.check_request()$q$, 'POST with request.path/headers unset works');
end $$;

create or replace function tests.test_rate_limit_08_specific_rpc_rule()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl8@x.test'); i int;
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/approval_request', true);
  perform set_config('request.headers', '{}', true);
  for i in 1..20 loop perform private.check_request(); end loop;
  return next is((select count(*) from private.rate_hits where key = 'u:' || v_u || ':approval_request'), 20::bigint,
                 'specific counter u:<uid>:approval_request');
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', '21st approval_request => PT429');
  perform set_config('request.path', '/rpc/report_trial_balance', true);
  for i in 1..30 loop perform private.check_request(); end loop;
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', '31st report_* => PT429');
end $$;

create or replace function tests.test_rate_limit_09_exact_rule_beats_wildcard()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl9@x.test'); i int;
begin
  insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds)
  values ('rpc:report_special', 'user', 2, 60);
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/report_special', true);
  perform set_config('request.headers', '{}', true);
  perform private.check_request(); perform private.check_request();
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED',
                        'exact rule (2/min) applies, not report_* (30/min)');
end $$;

create or replace function tests.test_rate_limit_10_company_rules_not_enforced_by_hook()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl10@x.test');
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/member_invite', true);
  perform set_config('request.headers', '{}', true);
  perform private.check_request();
  return next is((select count(*) from private.rate_hits where key = 'u:' || v_u || ':member_invite'), 0::bigint,
                 'company-keyed rules are not counted by the hook');
end $$;

create or replace function tests.test_rate_limit_11_anon_post_not_counted()
returns setof text language plpgsql as $$
declare v_before bigint; v_after bigint;
begin
  select count(*) into v_before from private.rate_hits;
  perform tests.as_anon();
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/public_document_view', true);
  perform set_config('request.headers', '{}', true);
  perform private.check_request();                       -- executes as anon
  perform tests.as_postgres();
  select count(*) into v_after from private.rate_hits;
  return next is(v_after, v_before, 'anonymous POST is not counted');
end $$;

create or replace function tests.test_rate_limit_12_service_role_not_limited()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl12@x.test'); v_before bigint; i int;
begin
  select count(*) into v_before from private.rate_hits;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_u::text, 'role', 'service_role')::text, true);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/approval_request', true);
  perform set_config('request.headers', '{}', true);
  for i in 1..150 loop perform private.check_request(); end loop;
  return next is((select count(*) from private.rate_hits), v_before, 'service_role POSTs are not counted');
  return next ok(has_function_privilege('service_role', 'private.check_request()', 'execute')
                 and has_schema_privilege('service_role', 'private', 'usage'),
                 'service_role can call the hook');
end $$;

-- Without the read-only guard the insert into rate_hits raises 25006 inside a read-only transaction.
-- The GUC is switched on inside a sub-block that is rolled back by an exception, so it reverts.
create or replace function tests.test_rate_limit_13_read_only_transaction_is_skipped()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl13@x.test'); v_res text := 'unset';
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/approval_request', true);
  perform set_config('request.headers', '{}', true);
  begin
    set local transaction_read_only = on;
    begin
      perform private.check_request();
      v_res := 'ok';
    exception when others then v_res := sqlstate;
    end;
    raise exception using errcode = 'P0001', message = 'ROLLBACK_GUC';
  exception when others then
    if sqlerrm <> 'ROLLBACK_GUC' then v_res := 'outer ' || sqlerrm; end if;
  end;
  return next is(v_res, 'ok', 'check_request succeeds (no 25006) in a read-only transaction');
  return next is(current_setting('transaction_read_only'), 'off', 'read-only mode reverted after the sub-block');
  return next is((select count(*) from private.rate_hits where key like 'u:' || v_u || '%'), 0::bigint,
                 'nothing was counted');
end $$;

create or replace function tests.test_rate_limit_14_seeded_rules()
returns setof text language plpgsql as $$
begin
  return next results_eq(
    $q$select scope, key_type, max_hits, window_seconds from private.rate_limit_rules order by scope collate "C"$q$,
    $q$values ('rpc:*','user',120,60), ('rpc:alerts_counts','user',30,60),   -- T7-D (20270122000006): the alerts bell
              ('rpc:approval_request','user',20,60), ('rpc:approval_request_v2','user',20,60),
              ('rpc:exchange_rate_set','company',60,3600), ('rpc:import_*_apply','company',10,3600),
              ('rpc:item_prices_bulk_update','company',20,3600),
              ('rpc:member_change_pin','user',5,3600), ('rpc:member_invite','company',30,3600), ('rpc:member_invite_preview','token',3000,60), ('rpc:member_set_pin','user',5,3600),
              ('rpc:onboarding_create_company','user',5,3600), ('rpc:opening_balances_apply','company',10,3600),
              ('rpc:opening_balances_undo','company',10,3600), ('rpc:opening_stock_apply','company',10,3600), ('rpc:opening_stock_undo','company',10,3600),
              ('rpc:pos_bootstrap','terminal',6,3600), ('rpc:pos_pin_set','user',5,3600), ('rpc:pos_sync','terminal',30,60),
              ('rpc:public_document_view','token',120,60), ('rpc:report_*','user',30,60),
              ('rpc:report_income_ranges','user',30,60),   -- T8-3 (20270122000011): the dashboard's months
              ('rpc:share_statement','user',30,600)$q$,   -- T7-C (20270122000005): statement share links
    'rules seeded with the agreed values');
end $$;

create or replace function tests.test_rate_limit_15_grants()
returns setof text language plpgsql as $$
begin
  return next ok(has_function_privilege('anon', 'private.check_request()', 'execute'), 'anon can execute check_request');
  return next ok(has_function_privilege('authenticated', 'private.check_request()', 'execute'), 'authenticated can execute check_request');
  return next ok(not has_function_privilege('anon', 'private.hit(text,int,int)', 'execute'), 'anon cannot execute hit');
  return next ok(not has_function_privilege('authenticated', 'private.hit(text,int,int)', 'execute'), 'authenticated cannot execute hit');
  return next is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'private' and p.proname <> 'check_request'
                     and has_function_privilege('anon', p.oid, 'execute')), 0::bigint,
                 'anon executes nothing else in private');
  return next ok(has_schema_privilege('anon', 'private', 'usage'), 'anon has usage on private');
  return next is((select count(*) from information_schema.role_table_grants
                   where table_schema = 'private' and table_name in ('rate_hits', 'rate_limit_rules')
                     and grantee in ('public', 'anon', 'authenticated')), 0::bigint,
                 'no table grants on rate tables for API roles');
  return next ok((select c.relpersistence = 'u' from pg_class c where c.oid = 'private.rate_hits'::regclass),
                 'rate_hits is unlogged');
  return next ok(to_regclass('private.rate_counters') is null, 'the locking rate_counters table is gone');
end $$;

create or replace function tests.test_rate_limit_16_authenticator_hook_configured()
returns setof text language plpgsql as $$
begin
  return next ok((select 'pgrst.db_pre_request=private.check_request' = any (rolconfig)
                    from pg_roles where rolname = 'authenticator'),
                 'authenticator has pgrst.db_pre_request = private.check_request');
end $$;
