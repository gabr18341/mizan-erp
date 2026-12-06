-- Task AP: approval tokens bound to the document they approve (public.approval_request_v2, private.verify_approval(..., p_context)).
-- Uses tests.create_user / create_company_fixture / add_member / as_user / as_postgres / set_claims (_helpers.sql) and tests.make_approver
-- (authz.test.sql). Callers go through the real `authenticated` role (tests.as_user); private.verify_approval is called as its real
-- consumers do (a security definer RPC owned by postgres: here postgres with the user's claims).

create or replace function tests.apc_ctx(p_type text, p_id uuid, p_reason text default 'transfer_shortage')
returns jsonb language sql immutable as $$
  select jsonb_build_object('type', p_type, 'id', p_id, 'reason', p_reason)
$$;

create or replace function tests.apc_hash(p_tok text)
returns text language sql immutable as $$ select encode(extensions.digest(p_tok, 'sha256'), 'hex') $$;

-- the VALIDATION_FAILED errors of a failing statement
create or replace function tests.apc_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

-- ------------------------------------------------------------------ 01 issue: the context is stored as given
create or replace function tests.test_apc_01_issue_stores_the_context()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc01o@x.test'); v_c uuid; v_ap uuid; r jsonb; v_doc uuid := gen_random_uuid(); v_ctx jsonb;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'apc01a@x.test', 'branch_manager', '4321');
  v_ctx := tests.apc_ctx('stock_transfer', v_doc);
  perform tests.as_user(v_o);
  r := public.approval_request_v2(v_c, v_ap, '4321', 'inventory.adjust', v_ctx);
  return next is(r ->> 'ok', 'true', 'v2 with a valid context issues a token (real authenticated role)');
  return next ok((r ->> 'approval_token') ~ '^[A-Za-z0-9_-]{43}$' and (r ->> 'expires_at') is not null, '... the same result shape as the legacy function');
  perform tests.as_postgres();
  return next is((select context from private.approval_tokens where token_hash = tests.apc_hash(r ->> 'approval_token')), v_ctx, '... the context is stored as given');
  return next is((select expires_at - created_at from private.approval_tokens where token_hash = tests.apc_hash(r ->> 'approval_token')), interval '120 seconds', '... 120 s lifetime as today');
  -- without a reason (optional) and with the keys in another order
  perform tests.as_user(v_o);
  r := public.approval_request_v2(v_c, v_ap, '4321', 'inventory.adjust', jsonb_build_object('id', v_doc, 'type', 'stock_transfer'));
  return next is(r ->> 'ok', 'true', 'a context without a reason is valid');
end $$;

-- ------------------------------------------------------------------ 02 invalid shapes (checked before the PIN: nothing is counted)
create or replace function tests.test_apc_02_invalid_context_shapes()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc02o@x.test'); v_c uuid; v_ap uuid; v_doc uuid := gen_random_uuid(); v_bad jsonb; e jsonb; v_n int := 0;
  v_expect jsonb := '[{"field":"context","code":"invalid"}]'::jsonb;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'apc02a@x.test', 'branch_manager', '4321');
  perform tests.as_user(v_o);
  foreach v_bad in array array[
    'null'::jsonb, '"x"', '[]', '5', 'true', '{}',
    jsonb_build_object('id', v_doc),
    jsonb_build_object('type', 'stock_transfer'),
    jsonb_build_object('type', 'stock_transfer', 'id', 'not-a-uuid'),
    jsonb_build_object('type', 'stock_transfer', 'id', 5),
    jsonb_build_object('type', 7, 'id', v_doc),
    jsonb_build_object('type', '', 'id', v_doc),
    jsonb_build_object('type', 'stock_transfer', 'id', v_doc, 'reason', 5),
    jsonb_build_object('type', 'stock_transfer', 'id', v_doc, 'amount', 100),
    jsonb_build_object('type', 'stock_transfer', 'id', v_doc, 'reason', repeat('x', 1100))
  ] loop
    v_n := v_n + 1;
    e := tests.apc_err(format($q$select public.approval_request_v2(%L, %L, '4321', 'inventory.adjust', %L::jsonb)$q$, v_c, v_ap, v_bad::text));
    return next is(e ->> 'code', 'VALIDATION_FAILED', 'invalid context #' || v_n || ': VALIDATION_FAILED');
    return next is(e -> 'detail' -> 'errors', v_expect, '... {field: context, code: invalid}');
  end loop;
  -- a SQL null is not a context either (the parameter is required)
  e := tests.apc_err(format($q$select public.approval_request_v2(%L, %L, '4321', 'inventory.adjust', null)$q$, v_c, v_ap));
  return next is(e -> 'detail' -> 'errors', v_expect, 'a null context is refused (required)');
  -- the shape is checked before the PIN: a wrong PIN with a bad context counts nothing and issues nothing
  e := tests.apc_err(format($q$select public.approval_request_v2(%L, %L, '0000', 'inventory.adjust', '{}'::jsonb)$q$, v_c, v_ap));
  perform tests.as_postgres();
  return next is((select pin_failed_count from public.company_members where id = v_ap), 0, 'a bad context does not touch the PIN counter');
  return next is((select count(*) from private.approval_tokens where company_id = v_c), 0::bigint, '... and no token was issued');
end $$;

-- ------------------------------------------------------------------ 03 the legacy four-argument function is unchanged
create or replace function tests.test_apc_03_legacy_approval_request_unchanged()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc03o@x.test'); v_c uuid; v_ap uuid; r jsonb; tok text; v_a int;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'apc03a@x.test', 'branch_manager', '4321');
  perform tests.as_user(v_o);
  r := public.approval_request(v_c, v_ap, '4321', 'inventory.adjust');
  return next ok((r ->> 'ok') = 'true' and (r ->> 'approval_token') is not null and (r ->> 'expires_at') is not null, 'the four-argument call still issues a token');
  -- the call the deployed app makes: four NAMED arguments, as PostgREST sends them
  r := public.approval_request(p_company_id => v_c, p_approver_member_id => v_ap, p_pin => '4321', p_permission => 'inventory.adjust');
  tok := r ->> 'approval_token';
  return next ok(tok is not null, 'the named-argument call resolves (no ambiguity)');
  perform tests.as_postgres();
  return next is((select context from private.approval_tokens where token_hash = tests.apc_hash(tok)), null::jsonb, '... the token has no context');
  -- today's consumer behaviour: a context-less consumer accepts it
  perform tests.set_claims(v_o);
  return next is(private.verify_approval(v_c, jsonb_build_object('token', tok), 'inventory.adjust'), v_ap, 'a context-less consumer accepts a legacy token (three arguments)');
  -- wrong PIN: ok:false, counted, no raise
  perform tests.as_user(v_o);
  r := public.approval_request(v_c, v_ap, '0000', 'inventory.adjust');
  return next is(r, '{"ok": false, "code": "INVALID_APPROVER"}'::jsonb, 'a wrong PIN still answers ok:false');
  perform tests.as_postgres();
  select pin_failed_count into v_a from public.company_members where id = v_ap;
  return next is(v_a, 1, '... and is counted');
end $$;

-- ------------------------------------------------------------------ 04 v2: PIN, lockout, eligibility are the legacy rules
create or replace function tests.test_apc_04_v2_pin_lockout_and_eligibility()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc04o@x.test'); v_c uuid; v_ap uuid; v_cash uuid; v_nopin uuid; v_susp uuid; v_foreign uuid; r jsonb; i int;
  v_ctx jsonb := tests.apc_ctx('stock_transfer', gen_random_uuid());
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'apc04a@x.test', 'branch_manager', '4321');
  v_cash := tests.make_approver(v_c, 'apc04c@x.test', 'cashier', '2222');
  v_nopin := tests.add_member(v_c, tests.create_user('apc04n@x.test'), 'branch_manager');
  v_susp := tests.add_member(v_c, tests.create_user('apc04s@x.test'), 'branch_manager', null, 'suspended');
  update public.company_members set pin_hash = extensions.crypt('3333', extensions.gen_salt('bf')) where id = v_susp;
  v_foreign := tests.make_approver(tests.create_company_fixture(tests.create_user('apc04x@x.test')), 'apc04f@x.test', 'owner', '4444');
  perform tests.as_user(v_o);
  return next is(public.approval_request_v2(v_c, v_cash, '2222', 'inventory.adjust', v_ctx) ->> 'ok', 'false', 'approver lacking the permission => ok:false');
  return next is(public.approval_request_v2(v_c, v_nopin, '1', 'inventory.adjust', v_ctx) ->> 'ok', 'false', 'member without a PIN => ok:false');
  return next is(public.approval_request_v2(v_c, v_susp, '3333', 'inventory.adjust', v_ctx) ->> 'ok', 'false', 'suspended approver => ok:false');
  return next is(public.approval_request_v2(v_c, v_foreign, '4444', 'inventory.adjust', v_ctx) ->> 'ok', 'false', 'approver of another company => ok:false');
  return next is(public.approval_request_v2(v_c, gen_random_uuid(), '1', 'inventory.adjust', v_ctx) ->> 'ok', 'false', 'unknown approver => ok:false');
  return next is(public.approval_request_v2(v_c, v_ap, null, 'inventory.adjust', v_ctx) ->> 'ok', 'false', 'null PIN => ok:false');
  for i in 1..4 loop
    r := public.approval_request_v2(v_c, v_ap, '0000', 'inventory.adjust', v_ctx);
    return next is(r, '{"ok": false, "code": "INVALID_APPROVER"}'::jsonb, 'v2 wrong PIN #' || i || ' answers ok:false and does not raise');
  end loop;
  perform tests.as_postgres();
  return next is((select pin_failed_count from public.company_members where id = v_ap), 4, 'the failures are counted (the counter commits)');
  perform tests.as_user(v_o);
  perform public.approval_request(v_c, v_ap, '0000', 'inventory.adjust');   -- the legacy function shares the counter
  perform tests.as_postgres();
  return next ok((select pin_locked_until > now() + interval '4 minutes 50 seconds' from public.company_members where id = v_ap), 'the 5th failure (legacy + v2 together) locks for 5 minutes');
  perform tests.as_user(v_o);
  r := public.approval_request_v2(v_c, v_ap, '4321', 'inventory.adjust', v_ctx);
  return next ok(r ->> 'ok' = 'false' and r ->> 'locked_until' is not null and not (r ? 'approval_token'), 'the right PIN while locked: ok:false with locked_until, no token');
  perform tests.as_postgres();
  update public.company_members set pin_locked_until = now() - interval '1 second' where id = v_ap;
  perform tests.as_user(v_o);
  return next is(public.approval_request_v2(v_c, v_ap, '4321', 'inventory.adjust', v_ctx) ->> 'ok', 'true', 'after the lock the right PIN issues a token');
  -- callers
  perform tests.set_claims(null);
  perform set_config('request.jwt.claims', '', true);
  perform tests.as_user(tests.create_user('apc04nm@x.test'));
  return next throws_ok(format($q$select public.approval_request_v2(%L, %L, '4321', 'inventory.adjust', %L::jsonb)$q$, v_c, v_ap, v_ctx::text),
    'P0001', 'NOT_A_MEMBER', 'a non-member is refused: NOT_A_MEMBER');
  perform tests.as_anon();
  return next throws_ok(format($q$select public.approval_request_v2(%L, %L, '4321', 'inventory.adjust', %L::jsonb)$q$, v_c, v_ap, v_ctx::text),
    '42501', null, 'anon cannot execute approval_request_v2');
end $$;

-- ------------------------------------------------------------------ 05 verify: the context rules
create or replace function tests.test_apc_05_verify_context_rules()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc05o@x.test'); v_c uuid; v_ap uuid; v_a uuid := gen_random_uuid(); v_b uuid := gen_random_uuid();
  ctx jsonb; r jsonb; tok text; tokl text; v_sql text;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'apc05a@x.test', 'branch_manager', '4321');
  ctx := tests.apc_ctx('stock_transfer', v_a);
  perform tests.as_user(v_o);
  tok := public.approval_request_v2(v_c, v_ap, '4321', 'inventory.adjust', ctx) ->> 'approval_token';
  tokl := public.approval_request(v_c, v_ap, '4321', 'inventory.adjust') ->> 'approval_token';
  perform tests.set_claims(v_o);

  -- every refusal is INVALID_APPROVER with no detail, and leaves the token usable
  v_sql := $q$select private.verify_approval(%L, %L::jsonb, 'inventory.adjust', %L::jsonb)$q$;
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), tests.apc_ctx('stock_transfer', v_b))),
    '{"code":"INVALID_APPROVER","detail":null}'::jsonb, 'another document id: INVALID_APPROVER, no detail');
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), tests.apc_ctx('stock_transfer', v_a, 'other'))) ->> 'code',
    'INVALID_APPROVER', 'another reason: INVALID_APPROVER');
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), tests.apc_ctx('journal_entry', v_a))) ->> 'code',
    'INVALID_APPROVER', 'another type: INVALID_APPROVER');
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), jsonb_build_object('type', 'stock_transfer', 'id', v_a))) ->> 'code',
    'INVALID_APPROVER', 'a consumer context that lacks the reason: INVALID_APPROVER (equality, not containment)');
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tokl), ctx)) ->> 'code',
    'INVALID_APPROVER', 'a legacy token (no context) is refused by a consumer that passes a context');
  return next is(tests.apc_err(format($q$select private.verify_approval(%L, %L::jsonb, 'inventory.adjust')$q$, v_c, jsonb_build_object('token', tok))),
    '{"code":"INVALID_APPROVER","detail":null}'::jsonb, 'a bound token is refused by a context-less consumer (three arguments)');
  return next is(tests.apc_err(format($q$select private.verify_approval(%L, %L::jsonb, 'inventory.adjust', null)$q$, v_c, jsonb_build_object('token', tok))) ->> 'code',
    'INVALID_APPROVER', '... and with an explicit null context');
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), '{"x":1}'::jsonb)) ->> 'code',
    'INVALID_APPROVER', 'a malformed consumer context never matches');
  return next is((select count(*) from private.approval_tokens where used_at is not null and company_id = v_c), 0::bigint, 'no refusal burned a token');

  -- the matching context (keys in another order) is accepted once
  return next is(private.verify_approval(v_c, jsonb_build_object('token', tok), 'inventory.adjust',
                   jsonb_build_object('reason', 'transfer_shortage', 'id', v_a, 'type', 'stock_transfer')), v_ap, 'the matching context (any key order) is accepted');
  return next is(current_setting('mizan.approver_id', true), v_ap::text, '... and sets mizan.approver_id');
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), ctx)) ->> 'code', 'INVALID_APPROVER', 'the second use is refused');
  -- a legacy token is still accepted by a context-less consumer, as today
  return next is(private.verify_approval(v_c, jsonb_build_object('token', tokl), 'inventory.adjust'), v_ap, 'a legacy token is accepted by a context-less consumer');
end $$;

-- ------------------------------------------------------------------ 06 the other token facts survive
create or replace function tests.test_apc_06_token_facts_preserved()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc06o@x.test'); v_u2 uuid := tests.create_user('apc06u@x.test'); v_c uuid; v_other uuid; v_ap uuid; v_doc uuid := gen_random_uuid();
  ctx jsonb; tok text; v_sql text;
begin
  v_c := tests.create_company_fixture(v_o);
  v_other := tests.create_company_fixture(tests.create_user('apc06x@x.test'));
  v_ap := tests.make_approver(v_c, 'apc06m@x.test', 'owner', '1111');
  perform tests.add_member(v_c, v_u2, 'owner');
  ctx := tests.apc_ctx('stock_transfer', v_doc);
  v_sql := $q$select private.verify_approval(%L, %L::jsonb, %L, %L::jsonb)$q$;
  perform tests.as_user(v_o);
  tok := public.approval_request_v2(v_c, v_ap, '1111', 'inventory.adjust', ctx) ->> 'approval_token';
  perform tests.set_claims(v_o);
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), 'pos.price.override', ctx)) ->> 'code', 'INVALID_APPROVER', 'another permission refused');
  return next is(tests.apc_err(format(v_sql, v_other, jsonb_build_object('token', tok), 'inventory.adjust', ctx)) ->> 'code', 'INVALID_APPROVER', 'another company refused');
  perform tests.set_claims(v_u2);
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx)) ->> 'code', 'INVALID_APPROVER', 'another requesting user refused');
  perform tests.set_claims(null);
  perform set_config('request.jwt.claims', '', true);
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx)) ->> 'code', 'INVALID_APPROVER', 'no session refused');
  perform tests.set_claims(v_o);
  return next is(tests.apc_err(format(v_sql, v_c, '{"token":"nope"}', 'inventory.adjust', ctx)) ->> 'code', 'INVALID_APPROVER', 'an unknown token refused');
  update private.approval_tokens set expires_at = now() - interval '1 second' where token_hash = tests.apc_hash(tok);
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx)) ->> 'code', 'INVALID_APPROVER', 'an expired token refused');
  update private.approval_tokens set expires_at = now() + interval '60 seconds' where token_hash = tests.apc_hash(tok);
  update public.company_members set status = 'suspended' where id = v_ap;
  return next is(tests.apc_err(format(v_sql, v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx)) ->> 'code', 'INVALID_APPROVER', 'a suspended approver refused');
  update public.company_members set status = 'active' where id = v_ap;
  return next is(private.verify_approval(v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx), v_ap, 'the right requester, company, permission and context is accepted');
end $$;

-- ------------------------------------------------------------------ 07 audit
create or replace function tests.test_apc_07_audit_records_the_context()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('apc07o@x.test'); v_c uuid; v_ap uuid; v_doc uuid := gen_random_uuid(); ctx jsonb; r jsonb; tok text; v_n bigint; v_row audit.log%rowtype;
begin
  v_c := tests.create_company_fixture(v_o);
  v_ap := tests.make_approver(v_c, 'apc07a@x.test', 'branch_manager', '4321');
  ctx := tests.apc_ctx('stock_transfer', v_doc);
  -- the legacy path writes no approval audit event
  perform tests.as_user(v_o);
  tok := public.approval_request(v_c, v_ap, '4321', 'inventory.adjust') ->> 'approval_token';
  perform tests.set_claims(v_o);
  perform private.verify_approval(v_c, jsonb_build_object('token', tok), 'inventory.adjust');
  perform tests.as_postgres();
  return next is((select count(*) from audit.log where company_id = v_c and action in ('approval_issued', 'approval_used')), 0::bigint, 'the legacy path writes no approval audit event');
  -- a wrong PIN or an invalid context issues nothing and audits nothing
  perform tests.as_user(v_o);
  perform public.approval_request_v2(v_c, v_ap, '0000', 'inventory.adjust', ctx);
  perform tests.as_postgres();
  return next is((select count(*) from audit.log where company_id = v_c and action in ('approval_issued', 'approval_used')), 0::bigint, 'a refused issue (wrong PIN) is not audited as an issue');
  -- issue
  perform tests.as_user(v_o);
  r := public.approval_request_v2(v_c, v_ap, '4321', 'inventory.adjust', ctx);
  tok := r ->> 'approval_token';
  perform tests.as_postgres();
  select * into v_row from audit.log where company_id = v_c and action = 'approval_issued';
  return next is((select count(*) from audit.log where company_id = v_c and action = 'approval_issued'), 1::bigint, 'issue: one approval_issued event');
  return next is(v_row.new_data, jsonb_build_object('approver_member_id', v_ap, 'requested_by', v_o, 'permission', 'inventory.adjust', 'context', ctx),
                 '... payload: approver, requesting user, permission, context');
  return next is(v_row.user_id, v_o, '... by the requesting user');
  return next ok(position(tok in v_row.new_data::text) = 0 and position('4321' in v_row.new_data::text) = 0 and v_row.new_data::text !~ 'pin|token', '... neither the token nor the PIN is in the payload');
  -- use
  perform tests.set_claims(v_o);
  perform private.verify_approval(v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx);
  perform tests.as_postgres();
  select * into v_row from audit.log where company_id = v_c and action = 'approval_used';
  return next is((select count(*) from audit.log where company_id = v_c and action = 'approval_used'), 1::bigint, 'use: one approval_used event');
  return next is(v_row.new_data, jsonb_build_object('approver_member_id', v_ap, 'requested_by', v_o, 'permission', 'inventory.adjust', 'context', ctx), '... same payload');
  return next is(v_row.approved_by, v_ap, '... approved_by is the approver');
  -- a refused use audits nothing
  select count(*) into v_n from audit.log where company_id = v_c;
  perform tests.set_claims(v_o);
  begin
    perform private.verify_approval(v_c, jsonb_build_object('token', tok), 'inventory.adjust', ctx);
  exception when others then null;
  end;
  perform tests.as_postgres();
  return next is((select count(*) from audit.log where company_id = v_c), v_n, 'a refused use writes no event');
end $$;

-- ------------------------------------------------------------------ 08 catalog and grants
create or replace function tests.test_apc_08_catalog_and_grants()
returns setof text language plpgsql as $$
begin
  return next is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request'), 1::bigint, 'exactly one public.approval_request');
  return next is((select pg_get_function_identity_arguments(p.oid) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request'),
                 'p_company_id uuid, p_approver_member_id uuid, p_pin text, p_permission text', '... with the four shipped arguments');
  return next is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request_v2'), 1::bigint, 'exactly one public.approval_request_v2');
  return next is((select pg_get_function_identity_arguments(p.oid) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request_v2'),
                 'p_company_id uuid, p_approver_member_id uuid, p_pin text, p_permission text, p_context jsonb', '... with a REQUIRED context (no default)');
  return next is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'verify_approval'), 1::bigint, 'exactly one private.verify_approval (the three-argument form is gone)');
  return next is((select pg_get_function_identity_arguments(p.oid) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'verify_approval'),
                 'p_company uuid, p_approval jsonb, p_perm text, p_context jsonb', '... with a trailing context');
  return next is((select p.pronargdefaults::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'verify_approval'), 1, '... that is optional (one default)');
  -- the legacy function is byte-identical to the one the previous migration (20261125112522_platform_authz) defined
  return next is((select md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request'),
                 '295c46577c5932c477e51d9ae1635318', 'public.approval_request: the body is unchanged (md5 of the definition body)');
  return next ok((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request'), '... security definer, search_path empty');
  return next ok((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request_v2'), 'v2: security definer, search_path empty');
  return next ok((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'verify_approval'), 'verify_approval: security definer, search_path empty');
  -- grants
  return next ok(has_function_privilege('authenticated', 'public.approval_request(uuid, uuid, text, text)', 'execute'), 'authenticated executes approval_request');
  return next ok(not has_function_privilege('anon', 'public.approval_request(uuid, uuid, text, text)', 'execute'), 'anon does not execute approval_request');
  return next ok(has_function_privilege('authenticated', 'public.approval_request_v2(uuid, uuid, text, text, jsonb)', 'execute'), 'authenticated executes approval_request_v2');
  return next ok(not has_function_privilege('anon', 'public.approval_request_v2(uuid, uuid, text, text, jsonb)', 'execute'), 'anon does not execute approval_request_v2');
  return next is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                   where n.nspname = 'public' and p.proname = 'approval_request_v2' and a.grantee = 0), 0::bigint, 'v2 is not executable by PUBLIC');
  return next ok(not has_function_privilege('authenticated', 'private.verify_approval(uuid, jsonb, text, jsonb)', 'execute'), 'authenticated does not execute private.verify_approval');
  return next ok(not has_function_privilege('anon', 'private.verify_approval(uuid, jsonb, text, jsonb)', 'execute'), 'anon does not execute private.verify_approval');
  return next is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                   where n.nspname = 'private' and p.proname = 'verify_approval' and a.grantee = 0), 0::bigint, 'private.verify_approval is not executable by PUBLIC');
  return next is((select count(*) from information_schema.column_privileges where table_schema = 'private' and table_name = 'approval_tokens'
                   and grantee in ('anon', 'authenticated', 'PUBLIC')), 0::bigint, 'private.approval_tokens still has no grant for API roles');
  return next ok((select data_type = 'jsonb' and is_nullable = 'YES' from information_schema.columns where table_schema = 'private' and table_name = 'approval_tokens' and column_name = 'context'),
                 'approval_tokens.context is a nullable jsonb');
end $$;

-- ------------------------------------------------------------------ 09 rate limit of v2 = the one of approval_request
create or replace function tests.test_apc_09_v2_rate_limit()
returns setof text language plpgsql as $$
declare v_u uuid := tests.create_user('apc09@x.test'); i int;
begin
  perform tests.set_claims(v_u);
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/approval_request_v2', true);
  perform set_config('request.headers', '{}', true);
  for i in 1..20 loop perform private.check_request(); end loop;
  return next is((select count(*) from private.rate_hits where key = 'u:' || v_u || ':approval_request_v2'), 20::bigint, 'the specific counter u:<uid>:approval_request_v2');
  return next throws_ok($q$select private.check_request()$q$, 'PT429', 'RATE_LIMITED', 'the 21st approval_request_v2 in a minute => PT429 (20 per minute, as approval_request)');
end $$;

-- ------------------------------------------------------------------ final fix wave (M-12): every caller of private.verify_approval binds a context
-- A call without p_context accepts any legacy token of the permission (no document, no reason): every function of the database that calls it
-- must pass jsonb_build_object('type', ...) as the fourth argument, in every call it makes. Structural over pg_proc, so a new caller is caught.
create or replace function tests.test_apc_10_every_caller_passes_a_context()
returns setof text language plpgsql as $$
declare v_callers text; v_bad text;
begin
  select string_agg(n.nspname || '.' || p.proname, ',' order by n.nspname collate "C", p.proname collate "C") into v_callers
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosrc ~ 'private\.verify_approval\(' and p.proname <> 'verify_approval' and n.nspname in ('public', 'private');
  -- T004 Task 6: the sales invoice post runs in private.sales_invoice_post_core (shared with the POS upload, which never calls verify_approval)
  return next is(v_callers, 'private.sales_invoice_post_core,public.sales_return_post,public.stock_adjustment_post,public.stock_adjustment_reverse,public.stock_transfer_receive',
    'the callers of private.verify_approval are the three inventory approvals, the sales invoice post (its shared core) and the sales return post');
  select string_agg(n.nspname || '.' || p.proname, ',') into v_bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosrc ~ 'private\.verify_approval\(' and p.proname <> 'verify_approval' and n.nspname in ('public', 'private')
     and (select count(*) from regexp_matches(p.prosrc, 'private\.verify_approval\(', 'g'))
         <> (select count(*) from regexp_matches(p.prosrc,
               'private\.verify_approval\(\s*[a-z_]+\s*,\s*[a-z_]+\s*,\s*''[a-z._]+''\s*,\s*jsonb_build_object\(\s*''type''', 'g'));
  return next is(v_bad, null, 'every one of their calls passes a context jsonb_build_object(''type'', ...) as the fourth argument');
end $$;
