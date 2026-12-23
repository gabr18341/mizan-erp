-- T002 follow-up D1: idempotent manual journal save / post (request id, migration 20261217000001).
-- Mirrors voucher_request_id.test.sql. Uses tests.acc_new_company / acc_id / acc_err (accounts.test.sql),
-- tests.jv_line / jv_post / jv_today / jv_branch (journals.test.sql) and tests.fp_period (periods.test.sql).

-- a manual entry payload: cash Dr / sales Cr p_amount on today's date, main branch
create or replace function tests.jr_entry(p_company uuid, p_branch uuid, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  return jsonb_build_object('branch_id', p_branch, 'entry_date', tests.jv_today()::text, 'description', 'قيد يدوي',
           'lines', jsonb_build_array(tests.jv_line(tests.acc_id(p_company, 'cash'), 'debit', p_amount),
                                      tests.jv_line(tests.acc_id(p_company, 'sales'), 'credit', p_amount)))
         || coalesce(p_extra, '{}'::jsonb);
end $$;

-- ------------------------------------------------------------------ save twice with the same request id
create or replace function tests.test_jreq_01_save_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jr1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_req uuid := gen_random_uuid(); a jsonb; b jsonb; v_before bigint;
begin
  a := public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req)));
  return next is(a - 'updated_at', jsonb_build_object('id', a -> 'id', 'status', 'draft'), 'a fresh save keeps the old result shape but for the version (no replayed key)');
  return next is((select client_request_id from public.journal_entries where id = (a ->> 'id')::uuid), v_req, 'the request id is stored');
  select count(*) into v_before from audit.log where company_id = v_c;
  b := public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req)));
  return next is(b, jsonb_build_object('id', a -> 'id', 'status', 'draft', 'replayed', true), 'the replay: same id, draft, replayed');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 1, 'one entry only');
  return next is((select count(*) from audit.log where company_id = v_c), v_before, 'the replay writes nothing (no audit row)');
  b := public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req, 'description', 'غير')));
  return next is((b ->> 'replayed')::boolean, true, 'another description is still a replay');
  b := public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100.00, jsonb_build_object('request_id', v_req)));
  return next is((b ->> 'replayed')::boolean, true, '100 and 100.00 are the same amount');
  perform public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', gen_random_uuid())));
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 2, 'another request id => another entry');
  perform public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100));
  perform public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, '{"request_id":null}'::jsonb));
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 4, 'absent / null request id => no idempotency');
end $$;

-- ------------------------------------------------------------------ conflict, other member, validation
create or replace function tests.test_jreq_02_conflict_duplicate_invalid()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jr2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_acct uuid := tests.create_user('jr2a@x.test'); v_b2 uuid;
  v_req uuid := gen_random_uuid(); v_id uuid; v_p jsonb; v_conf constant jsonb := '[{"field":"request_id","code":"conflict"}]';
begin
  perform tests.set_claims(v_owner);
  v_b2 := tests.jv_branch(v_c, 'B2');
  v_id := (public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req))) ->> 'id')::uuid;
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 101, jsonb_build_object('request_id', v_req)))), v_conf, 'another amount => conflict');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req, 'entry_date', (tests.jv_today() - 1)::text)))), v_conf, 'another date => conflict');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b2, 100, jsonb_build_object('request_id', v_req)))), v_conf, 'another branch => conflict');
  v_p := tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req));
  v_p := jsonb_set(v_p, '{lines,1,account_id}', to_jsonb(tests.acc_id(v_c, 'sales_returns')));
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, v_p)), v_conf, 'another account => conflict');
  v_p := tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req));
  v_p := jsonb_set(v_p, '{lines}', (v_p -> 'lines') || jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 1)));
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, v_p)), v_conf, 'another line count => conflict');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 1, 'conflicts write nothing');

  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req))),
    'P0001', 'DUPLICATE', 'a request id created by another user => DUPLICATE');
  perform tests.set_claims(v_owner);

  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 100, '{"request_id":"nope"}'::jsonb))) @> '[{"field":"request_id","code":"invalid"}]', 'not a uuid => invalid');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 100, '{"request_id":12}'::jsonb))) @> '[{"field":"request_id","code":"invalid"}]', 'a number => invalid');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 100, '{"request_id":"nope","entry_date":"x"}'::jsonb))) @> '[{"field":"entry_date","code":"invalid"},{"field":"request_id","code":"invalid"}]',
    'collected with the other errors');
  -- with an id (editing a draft) the request id is ignored; the stored value stays
  perform public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 120, jsonb_build_object('id', v_id, 'request_id', gen_random_uuid())));
  return next is((select client_request_id from public.journal_entries where id = v_id), v_req, 'editing a draft keeps its stored request id');
  return next is((select (draft_lines -> 0 ->> 'debit')::numeric from public.journal_entries where id = v_id), 120::numeric, 'the edit itself works');
  return next lives_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, tests.jr_entry(v_c, v_b, 121, jsonb_build_object('id', v_id, 'request_id', 'junk'))),
    'an invalid request id is ignored when editing');
  -- the same request id in another company is independent
  v_p := tests.acc_new_company('jr2b@x.test');
  return next lives_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_p ->> 'company',
    tests.jr_entry((v_p ->> 'company')::uuid, (v_p ->> 'branch')::uuid, 100, jsonb_build_object('request_id', v_req))), 'another company: independent');
end $$;

-- ------------------------------------------------------------------ post twice; non-draft cases
create or replace function tests.test_jreq_03_post_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jr3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_acct uuid := tests.create_user('jr3a@x.test');
  v_req uuid := gen_random_uuid(); v_id uuid; a jsonb; b jsonb; v_id2 uuid; v_auto uuid;
begin
  v_id := (public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req))) ->> 'id')::uuid;
  a := public.journal_post(v_c, v_id);
  return next is(a ->> 'status', 'posted', 'first post');
  return next ok(not a ? 'replayed', 'the first post has no replayed key');
  b := public.journal_post(v_c, v_id);
  return next is((b ->> 'replayed')::boolean, true, 'second post: replayed');
  return next is(b - 'replayed', a, 'the same result as the first post (id, number, status, warnings)');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_id), 2, 'lines posted once');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'post' and record_id = v_id), 1, 'exactly one post audit event');
  -- the save of the same request after the post: replay with status posted (lines compared with the posted lines)
  b := public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req)));
  return next is(b, jsonb_build_object('id', v_id, 'status', 'posted', 'replayed', true), 'a save replay of a posted entry reports posted');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 99, jsonb_build_object('request_id', v_req)))), '[{"field":"request_id","code":"conflict"}]'::jsonb,
    'posted, another amount => conflict');

  -- without a request id nothing changes
  v_id2 := (public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 5)) ->> 'id')::uuid;
  perform public.journal_post(v_c, v_id2);
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id2), 'P0001', 'DOCUMENT_NOT_DRAFT', 'no request id: a second post => DOCUMENT_NOT_DRAFT');
  -- posted by someone else
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'posted by another user => DOCUMENT_NOT_DRAFT');
  perform tests.set_claims(v_owner);
  -- reversed
  perform public.journal_reverse(v_c, v_id, 'خطأ');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a reversed entry => DOCUMENT_NOT_DRAFT');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req)))), '[{"field":"request_id","code":"conflict"}]'::jsonb,
    'a save replay of a reversed entry => conflict (the form takes a new key)');
  -- an automatic entry has no request id and is never replayed
  v_auto := tests.jv_post(v_c, jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 3), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 3)));
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_auto), 'P0001', 'DOCUMENT_NOT_DRAFT', 'an automatic entry => DOCUMENT_NOT_DRAFT');
  return next is((select count(*)::int from public.journal_entries where client_request_id is not null and source_type <> 'manual'), 0,
    'no non-manual entry carries a request id');
  return next is(pg_get_function_identity_arguments('private.post_journal(uuid, uuid, date, text, uuid, text, jsonb)'::regprocedure),
    'p_company uuid, p_branch uuid, p_date date, p_source_type text, p_source_id uuid, p_description text, p_lines jsonb',
    'the engine takes no request id (unchanged)');
end $$;

-- ------------------------------------------------------------------ today's state does not refuse a replay
create or replace function tests.test_jreq_04_replay_before_state()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jr4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_req uuid := gen_random_uuid(); v_req2 uuid := gen_random_uuid(); v_id uuid; v_id2 uuid; b jsonb; v_acc uuid; v_p jsonb;
begin
  -- posted, then its period closed: the save and the post replays still answer the replay
  v_id := (public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req))) ->> 'id')::uuid;
  perform public.journal_post(v_c, v_id);
  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, extract(month from tests.jv_today())::int));
  b := public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 100, jsonb_build_object('request_id', v_req)));
  return next is((b ->> 'replayed')::boolean, true, 'period closed: the save replay still replays');
  b := public.journal_post(v_c, v_id);
  return next is((b ->> 'replayed')::boolean, true, 'period closed: the post replay still replays (not PERIOD_CLOSED)');
  -- a draft whose account was deactivated meanwhile: the replay still replays; a new save is refused
  perform public.fiscal_period_reopen(v_c, tests.fp_period(v_c, extract(month from tests.jv_today())::int), 'test');
  v_acc := (public.account_upsert(v_c, '{"code":"6","name_ar":"مصروف مؤقت","type":"expense"}') ->> 'id')::uuid;
  v_p := tests.jr_entry(v_c, v_b, 50, jsonb_build_object('request_id', v_req2));
  v_p := jsonb_set(v_p, '{lines,0,account_id}', to_jsonb(v_acc));
  v_id2 := (public.journal_save_draft(v_c, v_p) ->> 'id')::uuid;
  perform public.account_deactivate(v_c, v_acc);
  b := public.journal_save_draft(v_c, v_p);
  return next is(b, jsonb_build_object('id', v_id2, 'status', 'draft', 'replayed', true), 'account deactivated: the replay still replays');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, v_p - 'request_id'))
                   @> '[{"field":"account_id","code":"inactive"}]', 'a new save with it is refused (inactive)');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
                   jsonb_set(v_p, '{request_id}', to_jsonb(gen_random_uuid()))))
                   @> '[{"field":"account_id","code":"inactive"}]', 'an unknown request id with it: refused too');
  -- shape errors are not bypassed by a replay
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
                   jsonb_set(v_p, '{entry_date}', '"x"'))) @> '[{"field":"entry_date","code":"invalid"}]', 'a shape error still refuses a known request id');
end $$;

-- ------------------------------------------------------------------ permissions on replay
create or replace function tests.test_jreq_05_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jr5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_cash uuid := tests.create_user('jr5c@x.test'); v_sc uuid := tests.create_user('jr5s@x.test');
  v_req uuid := gen_random_uuid(); v_req2 uuid := gen_random_uuid(); v_id uuid; v_b2 uuid;
begin
  perform tests.set_claims(v_owner);
  v_id := (public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 10, jsonb_build_object('request_id', v_req))) ->> 'id')::uuid;
  perform public.journal_post(v_c, v_id);
  perform tests.add_member(v_c, v_cash, 'cashier', null);
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, tests.jr_entry(v_c, v_b, 10, jsonb_build_object('request_id', v_req))),
    'P0001', 'INSUFFICIENT_PERMISSION', 'no permission: the save replay is refused');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id), 'P0001', 'INSUFFICIENT_PERMISSION', 'no permission: the post replay is refused');
  perform tests.set_claims(tests.create_user('jr5x@x.test'));
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, tests.jr_entry(v_c, v_b, 10, jsonb_build_object('request_id', v_req))),
    'P0001', 'NOT_A_MEMBER', 'a stranger: NOT_A_MEMBER');
  -- an accountant of B2 only: the stored entry is on MAIN => BRANCH_OUT_OF_SCOPE (even with a payload on B2)
  perform tests.set_claims(v_owner);
  v_b2 := tests.jv_branch(v_c, 'B2');
  perform tests.add_member(v_c, v_sc, 'accountant', array['B2']);
  perform public.journal_save_draft(v_c, tests.jr_entry(v_c, v_b, 10, jsonb_build_object('request_id', v_req2)));
  perform tests.set_claims(v_sc);
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c, tests.jr_entry(v_c, v_b2, 10, jsonb_build_object('request_id', v_req2))),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'the stored entry''s branch is out of scope => refused before any replay answer');
end $$;

-- ------------------------------------------------------------------ the column, the index, signatures
create or replace function tests.test_jreq_06_column_index_signatures()
returns setof text language plpgsql as $$
begin
  return next col_type_is('public', 'journal_entries', 'client_request_id', 'uuid', 'client_request_id is a uuid');
  return next col_is_null('public', 'journal_entries', 'client_request_id', 'and nullable');
  return next ok(exists (select 1 from pg_indexes where schemaname = 'public' and tablename = 'journal_entries' and indexname = 'journal_entries_client_request_uq'
                          and indexdef like '%UNIQUE%(company_id, client_request_id)%WHERE%client_request_id IS NOT NULL%'), 'partial unique index');
  return next is(pg_get_function_arguments('public.journal_save_draft(uuid,jsonb)'::regprocedure), 'p_company_id uuid, p_entry jsonb', 'save signature unchanged');
  return next is(pg_get_function_arguments('public.journal_post(uuid,uuid)'::regprocedure), 'p_company_id uuid, p_entry_id uuid', 'post signature unchanged');
  return next ok((select bool_and(p.prosecdef and p.proconfig @> array['search_path=""']) from pg_proc p
                   where p.oid in ('public.journal_save_draft(uuid,jsonb)'::regprocedure, 'public.journal_post(uuid,uuid)'::regprocedure,
                                   'public.voucher_save_draft(uuid,jsonb)'::regprocedure)), 'definer, search_path pinned');
  return next ok(has_function_privilege('authenticated', 'public.journal_save_draft(uuid,jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.journal_save_draft(uuid,jsonb)', 'execute')
                 and has_function_privilege('authenticated', 'public.journal_post(uuid,uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.journal_post(uuid,uuid)', 'execute'), 'grants kept');
end $$;
