-- T002 follow-up A: idempotent voucher save / post (request id, migration 20261216000001).
-- Uses the helpers of vouchers.test.sql (tests.vc_new / vc_expense / vc_save / vc_acc) and tests.acc_err (accounts.test.sql).

-- payload of a plain SDG receipt against a counter account
create or replace function tests.vr_receipt(p_box uuid, p_counter uuid, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('type', 'receipt', 'cash_account_id', p_box, 'counter_account_id', p_counter, 'amount', p_amount)
         || coalesce(p_extra, '{}'::jsonb) $$;

-- ------------------------------------------------------------------ save twice with the same request id
create or replace function tests.test_vreq_01_save_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vr1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_elec uuid := tests.vc_acc(v_c, '5222');
  v_req uuid := gen_random_uuid(); a jsonb; b jsonb; v_before bigint;
begin
  a := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));
  return next is(a - 'updated_at', jsonb_build_object('id', a -> 'id', 'status', 'draft'), 'a fresh save keeps the old result shape but for the version (no replayed key)');
  return next is((select client_request_id from public.vouchers where id = (a ->> 'id')::uuid), v_req, 'the request id is stored');
  select count(*) into v_before from audit.log where company_id = v_c;
  b := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));
  return next is(b ->> 'id', a ->> 'id', 'the replay returns the same id');
  return next is((b ->> 'replayed')::boolean, true, 'replayed = true');
  return next is(b ->> 'status', 'draft', 'the stored status (draft)');
  return next is((select count(*)::int from public.vouchers where company_id = v_c), 1, 'one voucher only');
  return next is((select count(*) from audit.log where company_id = v_c), v_before, 'the replay writes nothing (no audit row)');
  -- other notes / reference do not matter; the date defaults to today and is not compared when absent
  b := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req, 'note', 'غير')));
  return next is((b ->> 'replayed')::boolean, true, 'a different note is still a replay');
  -- an explicit equal date is fine, a different one conflicts
  b := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req,
         'voucher_date', (select voucher_date from public.vouchers where id = (a ->> 'id')::uuid))));
  return next is((b ->> 'replayed')::boolean, true, 'the same explicit date is a replay');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req, 'voucher_date', '2001-02-03')))) @> '[{"field":"request_id","code":"conflict"}]',
    'a different date => conflict');
  -- two different request ids are two vouchers
  perform public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', gen_random_uuid())));
  return next is((select count(*)::int from public.vouchers where company_id = v_c), 2, 'a different request id => a new voucher');
  -- no request id => as before (two drafts)
  perform public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100));
  perform public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, '{"request_id":null}'::jsonb));
  return next is((select count(*)::int from public.vouchers where company_id = v_c), 4, 'absent / null request id => no idempotency');
end $$;

-- ------------------------------------------------------------------ conflict, other member, validation
create or replace function tests.test_vreq_02_conflict_duplicate_invalid()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vr2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_acct uuid := tests.create_user('vr2a@x.test');
  v_elec uuid := tests.vc_acc(v_c, '5222'); v_other uuid := tests.vc_acc(v_c, '5223');
  v_usd uuid; v_box2 uuid; v_req uuid := gen_random_uuid(); v_id uuid; v_p jsonb;
begin
  v_usd := (public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', (r ->> 'branch')::uuid, 'currency', 'SDG', 'name', 'صندوق 2')) ->> 'id')::uuid;
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));

  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 101, jsonb_build_object('request_id', v_req)))) @> '[{"field":"request_id","code":"conflict"}]', 'a different amount => conflict');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_usd, v_elec, 100, jsonb_build_object('request_id', v_req)))) @> '[{"field":"request_id","code":"conflict"}]', 'a different box => conflict');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_other, 100, jsonb_build_object('request_id', v_req)))) @> '[{"field":"request_id","code":"conflict"}]', 'a different category => conflict');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vr_receipt(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)))) @> '[{"field":"request_id","code":"conflict"}]', 'a different type => conflict');
  return next is((select count(*)::int from public.vouchers where company_id = v_c), 1, 'conflicts write nothing');

  -- another member of the company (same permission) => DUPLICATE
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req))),
    'P0001', 'DUPLICATE', 'a request id created by another user => DUPLICATE');
  perform tests.set_claims(v_owner);

  -- invalid request ids
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 100, '{"request_id":"nope"}'::jsonb))) @> '[{"field":"request_id","code":"invalid"}]', 'not a uuid => invalid');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 100, '{"request_id":12}'::jsonb))) @> '[{"field":"request_id","code":"invalid"}]', 'a number => invalid');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 0, '{"request_id":"nope"}'::jsonb))) @> '[{"field":"amount","code":"invalid"},{"field":"request_id","code":"invalid"}]',
    'collected with the other errors');
  -- with an id (editing a draft) the request id is ignored, even an invalid one; the stored value stays
  perform public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 120, jsonb_build_object('id', v_id, 'request_id', gen_random_uuid())));
  return next is((select client_request_id from public.vouchers where id = v_id), v_req, 'editing a draft keeps its stored request id');
  return next is((select amount from public.vouchers where id = v_id), 120::numeric, 'the edit itself works');
  return next lives_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 121, jsonb_build_object('id', v_id, 'request_id', 'junk'))),
    'an invalid request id is ignored when editing');
  -- a request id of another company is not a replay (and is not DUPLICATE)
  v_p := tests.vc_new('vr2b@x.test');
  return next lives_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_p ->> 'company',
    tests.vc_expense((v_p ->> 'box')::uuid, tests.vc_acc((v_p ->> 'company')::uuid, '5222'), 100, jsonb_build_object('request_id', v_req))),
    'the same request id in another company is independent');
  perform tests.set_claims(v_owner);
end $$;

-- ------------------------------------------------------------------ post twice
create or replace function tests.test_vreq_03_post_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vr3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_acct uuid := tests.create_user('vr3a@x.test');
  v_elec uuid := tests.vc_acc(v_c, '5222'); v_req uuid := gen_random_uuid(); v_id uuid; a jsonb; b jsonb; v_id2 uuid; v_id3 uuid; v_id4 uuid;
begin
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));
  a := public.voucher_post(v_c, v_id);
  return next is(a ->> 'status', 'posted', 'first post');
  return next ok(not a ? 'replayed', 'the first post has no replayed key');
  b := public.voucher_post(v_c, v_id);
  return next is((b ->> 'replayed')::boolean, true, 'second post: replayed');
  return next is(b - 'replayed', a, 'the same result as the first post (id, number, status, journal entry, warnings)');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and source_id = v_id), 1, 'exactly one journal entry');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'post' and table_name = 'vouchers' and record_id = v_id), 1,
    'exactly one post audit event');
  -- the save of the same request after the post: replay with status posted
  b := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));
  return next is(b, jsonb_build_object('id', v_id, 'status', 'posted', 'replayed', true), 'a save replay of a posted voucher reports status posted');

  -- without a request id nothing changes
  v_id2 := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 5));
  perform public.voucher_post(v_c, v_id2);
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id2), 'P0001', 'DOCUMENT_NOT_DRAFT', 'no request id: a second post => DOCUMENT_NOT_DRAFT');

  -- posted by someone else => DOCUMENT_NOT_DRAFT
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'posted by another user => DOCUMENT_NOT_DRAFT');
  perform tests.set_claims(v_owner);

  -- cancelled => DOCUMENT_NOT_DRAFT
  perform public.voucher_cancel(v_c, v_id, 'خطأ');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a cancelled voucher => DOCUMENT_NOT_DRAFT');

  -- a cancelled draft (never posted) too
  v_id3 := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 7, jsonb_build_object('request_id', gen_random_uuid())));
  perform public.voucher_cancel(v_c, v_id3, 'x');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id3), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a cancelled draft => DOCUMENT_NOT_DRAFT');
end $$;

-- ------------------------------------------------------------------ receipt type, permission on replay, branch scope
create or replace function tests.test_vreq_04_receipt_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vr4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_cash uuid := tests.create_user('vr4c@x.test'); v_mgr uuid := tests.create_user('vr4m@x.test');
  v_elec uuid := tests.vc_acc(v_c, '5222'); v_req uuid := gen_random_uuid(); v_req2 uuid := gen_random_uuid();
  v_id uuid; v_id2 uuid; a jsonb; b jsonb; v_b2 uuid; v_box2 uuid;
begin
  -- receipt: same behaviour
  a := public.voucher_save_draft(v_c, tests.vr_receipt(v_box, tests.vc_acc(v_c, '4213'), 50, jsonb_build_object('request_id', v_req)));
  b := public.voucher_save_draft(v_c, tests.vr_receipt(v_box, tests.vc_acc(v_c, '4213'), 50, jsonb_build_object('request_id', v_req)));
  return next is(b, (a - 'updated_at') || '{"replayed":true}'::jsonb, 'receipt: replay returns the same id and status');
  perform public.voucher_post(v_c, (a ->> 'id')::uuid);
  return next is((public.voucher_post(v_c, (a ->> 'id')::uuid) ->> 'replayed')::boolean, true, 'receipt: post replay');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and source_id = (a ->> 'id')::uuid), 1, 'receipt: one entry');

  -- a cashier has neither permission: even a replay is refused
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('request_id', v_req2)));
  perform public.voucher_post(v_c, v_id);
  perform tests.add_member(v_c, v_cash, 'cashier', null);
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('request_id', v_req2))),
    'P0001', 'INSUFFICIENT_PERMISSION', 'no permission: the save replay is refused');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id), 'P0001', 'INSUFFICIENT_PERMISSION', 'no permission: the post replay is refused');
  perform tests.set_claims(tests.create_user('vr4x@x.test'));
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('request_id', v_req2))),
    'P0001', 'NOT_A_MEMBER', 'a stranger: NOT_A_MEMBER');
  perform tests.set_claims(v_owner);

  -- a branch manager of MAIN: the replay of a draft on another branch's box is refused on the stored voucher's branch
  v_b2 := (public.branch_upsert(v_c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  select id into v_box2 from public.cash_accounts where company_id = v_c and branch_id = v_b2;
  perform tests.add_member(v_c, v_mgr, 'branch_manager', array['MAIN']);
  v_id2 := tests.vc_save(v_c, tests.vc_expense(v_box2, v_elec, 10, jsonb_build_object('request_id', gen_random_uuid())));
  perform tests.set_claims(v_mgr);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box2, v_elec, 10,
      jsonb_build_object('request_id', (select client_request_id from public.vouchers where id = v_id2)))),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'another branch: refused before any replay logic');
  perform tests.set_claims(v_owner);
end $$;

-- ------------------------------------------------------------------ the column and the index
create or replace function tests.test_vreq_05_column_index_signatures()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vr5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_elec uuid := tests.vc_acc(v_c, '5222'); v_req uuid := gen_random_uuid();
begin
  return next col_type_is('public', 'vouchers', 'client_request_id', 'uuid', 'client_request_id is a uuid');
  return next col_is_null('public', 'vouchers', 'client_request_id', 'and nullable');
  return next ok(exists (select 1 from pg_indexes where schemaname = 'public' and tablename = 'vouchers' and indexname = 'vouchers_client_request_uq'
                          and indexdef like '%UNIQUE%(company_id, client_request_id)%WHERE%client_request_id IS NOT NULL%'), 'partial unique index');
  perform tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 1, jsonb_build_object('request_id', v_req)));
  return next throws_ok(format($q$insert into public.vouchers (company_id, branch_id, type, status, voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount, client_request_id)
      select company_id, branch_id, type, 'draft', voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount, client_request_id from public.vouchers where client_request_id = %L$q$, v_req),
    '23505', null, 'the index rejects a second row with the same (company, request id)');
  return next lives_ok(format($q$insert into public.vouchers (company_id, branch_id, type, status, voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount)
      select company_id, branch_id, type, 'draft', voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount from public.vouchers where client_request_id = %L$q$, v_req),
    'rows without a request id are unconstrained');
  return next is(pg_get_function_arguments('public.voucher_save_draft(uuid,jsonb)'::regprocedure), 'p_company_id uuid, p_voucher jsonb', 'voucher_save_draft signature unchanged');
  return next is(pg_get_function_arguments('public.voucher_post(uuid,uuid)'::regprocedure), 'p_company_id uuid, p_voucher_id uuid', 'voucher_post signature unchanged');
  return next ok((select p.prosecdef and p.proconfig @> array['search_path=""'] from pg_proc p where p.oid = 'public.voucher_save_draft(uuid,jsonb)'::regprocedure), 'save: definer, search_path pinned');
  return next ok((select p.prosecdef and p.proconfig @> array['search_path=""'] from pg_proc p where p.oid = 'public.voucher_post(uuid,uuid)'::regprocedure), 'post: definer, search_path pinned');
  return next ok(has_function_privilege('authenticated', 'public.voucher_save_draft(uuid,jsonb)'::regprocedure, 'execute')
                 and not has_function_privilege('anon', 'public.voucher_save_draft(uuid,jsonb)'::regprocedure, 'execute'), 'save: grants kept');
  return next ok(has_function_privilege('authenticated', 'public.voucher_post(uuid,uuid)'::regprocedure, 'execute')
                 and not has_function_privilege('anon', 'public.voucher_post(uuid,uuid)'::regprocedure, 'execute'), 'post: grants kept');
end $$;

-- ------------------------------------------------------------------ T002 follow-up D4: replay before today's state; cancelled
create or replace function tests.test_vreq_06_replay_before_state_cancelled()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vr6@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_elec uuid := tests.vc_acc(v_c, '5222'); v_req uuid := gen_random_uuid(); v_req2 uuid := gen_random_uuid(); v_id uuid; v_id2 uuid; b jsonb;
begin
  -- saved, then the box deactivated (a draft holds no balance): the retry still replays
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));
  update public.cash_accounts set is_active = false where id = v_box;
  b := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', v_req)));
  return next is(b, jsonb_build_object('id', v_id, 'status', 'draft', 'replayed', true), 'box deactivated meanwhile: the retry replays');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 100, jsonb_build_object('request_id', gen_random_uuid())))) @> '[{"field":"cash_account_id","code":"inactive"}]',
    'a new voucher on that box is still refused');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 0, jsonb_build_object('request_id', v_req)))) @> '[{"field":"amount","code":"invalid"}]',
    'a shape error still refuses a known request id');
  update public.cash_accounts set is_active = true where id = v_box;
  -- a cancelled voucher with the same request id: conflict (the form takes a new key)
  v_id2 := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 7, jsonb_build_object('request_id', v_req2)));
  perform public.voucher_cancel(v_c, v_id2, 'x');
  return next is(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 7, jsonb_build_object('request_id', v_req2)))), '[{"field":"request_id","code":"conflict"}]'::jsonb,
    'a cancelled voucher => request_id/conflict');
end $$;
