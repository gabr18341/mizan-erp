-- Task 6: request rate limiting (private.hit, private.check_request, rate_counters, rate_limit_rules).
-- now() is constant inside a test transaction, so every hit lands in the same fixed window;
-- "moving the window" is done by shifting window_start of the specific key's rows.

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
  return next is((select hits from private.rate_counters where key = 'u:A'), 120, 'counter shows 120');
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

create or replace function tests.test_rate_limit_03_new_window_resets()
returns setof text language plpgsql as $$
declare i int;
begin
  for i in 1..3 loop perform private.hit('u:W', 3, 60); end loop;
  return next throws_ok($q$select private.hit('u:W', 3, 60)$q$, 'PT429', 'RATE_LIMITED', 'blocked in window');
  update private.rate_counters set window_start = window_start - interval '2 minutes' where key = 'u:W';
  return next lives_ok($q$select private.hit('u:W', 3, 60)$q$, 'passes once the window moved');
  return next is((select hits from private.rate_counters
                   where key = 'u:W' and window_start >= now() - interval '1 minute'), 1, 'new window starts at 1');
end $$;

create or replace function tests.test_rate_limit_04_get_does_not_count()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl4@x.test');
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'GET', true);
  perform set_config('request.path', '/rpc/approval_request', true);
  perform private.check_request();
  perform set_config('request.method', 'HEAD', true);
  perform private.check_request();
  return next is((select count(*) from private.rate_counters where key like 'u:' || v_u || '%'), 0::bigint,
                 'GET/HEAD do not touch counters');
  -- a huge body on GET is not inspected either
  perform set_config('request.method', 'GET', true);
  perform set_config('request.headers', '{"content-length":"3000000"}', true);
  return next lives_ok($q$select private.check_request()$q$, 'GET ignores content-length');
end $$;

create or replace function tests.test_rate_limit_05_post_counts_per_user()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl5@x.test'); v_o uuid := tests.create_user('rl5o@x.test'); i int;
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/some_rpc', true);
  perform set_config('request.headers', '{"content-length":"100"}', true);
  for i in 1..120 loop perform private.check_request(); end loop;
  return next is((select hits from private.rate_counters where key = 'u:' || v_u), 120, 'POSTs counted under u:<uid>');
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', '121st POST => PT429');
  perform tests.set_claims(v_o);
  return next lives_ok($q$select private.check_request()$q$, 'another user unaffected');
end $$;

create or replace function tests.test_rate_limit_06_payload_too_large()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl6@x.test');
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/x', true);
  perform set_config('request.headers', '{"content-length":"3000000"}', true);
  return next throws_ok($q$select private.check_request()$q$, 'PT413', 'PAYLOAD_TOO_LARGE', '3 MB => PT413');
  perform set_config('request.headers', '{"content-length":"2097152"}', true);
  return next lives_ok($q$select private.check_request()$q$, 'exactly 2 MB is allowed');
  perform set_config('request.headers', '{"content-length":"abc"}', true);
  return next lives_ok($q$select private.check_request()$q$, 'garbage content-length is ignored (no 500)');
end $$;

create or replace function tests.test_rate_limit_07_specific_rpc_rule()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl7@x.test'); i int;
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/approval_request', true);
  perform set_config('request.headers', '{}', true);
  for i in 1..20 loop perform private.check_request(); end loop;
  return next is((select hits from private.rate_counters where key = 'u:' || v_u || ':approval_request'), 20,
                 'specific counter u:<uid>:approval_request');
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', '21st approval_request => PT429');
  -- a wildcard rule (report_*) is matched too
  perform set_config('request.path', '/rpc/report_trial_balance', true);
  for i in 1..30 loop perform private.check_request(); end loop;
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', '31st report_* => PT429');
end $$;

create or replace function tests.test_rate_limit_08_company_rules_not_enforced_by_hook()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('rl8@x.test');
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/member_invite', true);
  perform set_config('request.headers', '{}', true);
  perform private.check_request();
  return next is((select count(*) from private.rate_counters where key = 'u:' || v_u || ':member_invite'), 0::bigint,
                 'company-keyed rules are not counted by the hook');
end $$;

create or replace function tests.test_rate_limit_09_anon_post()
returns setof text language plpgsql as $$
begin
  perform tests.as_anon();
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/public_document_view', true);
  perform set_config('request.headers', '{}', true);
  perform private.check_request();                       -- executes as anon
  perform tests.as_postgres();
  return next ok((select hits >= 1 from private.rate_counters where key = 'anon'), 'anon POST counted under key anon');
end $$;

create or replace function tests.test_rate_limit_10_seeded_rules()
returns setof text language plpgsql as $$
begin
  return next results_eq(
    $q$select scope, key_type, max_hits, window_seconds from private.rate_limit_rules order by scope$q$,
    $q$values ('rpc:*','user',120,60), ('rpc:approval_request','user',20,60),
              ('rpc:exchange_rate_set','company',60,3600), ('rpc:import_*_apply','company',10,3600),
              ('rpc:member_invite','company',30,3600), ('rpc:member_set_pin','user',5,3600),
              ('rpc:pos_bootstrap','terminal',6,3600), ('rpc:pos_sync','terminal',30,60),
              ('rpc:public_document_view','token',120,60), ('rpc:report_*','user',30,60)$q$,
    'rules seeded with the agreed values');
end $$;

create or replace function tests.test_rate_limit_11_grants()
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
                   where table_schema = 'private' and table_name in ('rate_counters', 'rate_limit_rules')
                     and grantee in ('public', 'anon', 'authenticated')), 0::bigint,
                 'no table grants on rate tables for API roles');
  return next ok((select c.relpersistence = 'u' from pg_class c where c.oid = 'private.rate_counters'::regclass),
                 'rate_counters is unlogged');
end $$;

create or replace function tests.test_rate_limit_12_authenticator_hook_configured()
returns setof text language plpgsql as $$
begin
  return next ok((select 'pgrst.db_pre_request=private.check_request' = any (rolconfig)
                    from pg_roles where rolname = 'authenticator'),
                 'authenticator has pgrst.db_pre_request = private.check_request');
end $$;
