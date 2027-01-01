-- N5 items 7-10 (migrations 20270113000007 to 20270113000010): the approval PIN change rule, my_pin_status, terminal reinstatement and the
-- lost-answer registration, open invites (read, re-issue, cancel) and member reactivation. Its own test group: it needs only _helpers.sql.

-- the error of a statement as {code, detail} (null when it succeeds)
create or replace function tests.n5p_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

-- a company with an owner (o), a branch manager (bm, all branches), a cashier (cs, B1) and a storekeeper (sk, B1); returns their ids
create or replace function tests.n5p_new(p_tag text)
returns jsonb language plpgsql as $$
declare
  o uuid := tests.create_user('o.' || p_tag || '@x.test'); c uuid; bm uuid := tests.create_user('bm.' || p_tag || '@x.test');
  cs uuid := tests.create_user('cs.' || p_tag || '@x.test'); sk uuid := tests.create_user('sk.' || p_tag || '@x.test');
begin
  c := tests.create_company_fixture(o, 2);
  return jsonb_build_object('c', c, 'o', o, 'bm', bm, 'cs', cs, 'sk', sk,
    'bm_m', tests.add_member(c, bm, 'branch_manager'), 'cs_m', tests.add_member(c, cs, 'cashier', array['B1']),
    'sk_m', tests.add_member(c, sk, 'storekeeper', array['B1']),
    'o_m', (select id from public.company_members where company_id = c and user_id = o), 'b1', tests.branch_id(c, 'B1'));
end $$;

create or replace function tests.n5p_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- ------------------------------------------------------------------ 11 the approval PIN: first set, change and clear with the current PIN, lockout
create or replace function tests.test_n5_11_approval_pin_change()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5p_new('n511'); c uuid := tests.n5p_k(r, 'c'); o jsonb; e jsonb; i int; v_h text;
begin
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  e := tests.n5p_err(format($q$select public.member_change_pin(%L, '1111', '2222')$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"pin","code":"not_set"}]'::jsonb, 'no approval PIN yet: member_change_pin says not_set');
  return next is(public.member_set_pin(c, '1357'), '{"ok": true}'::jsonb, 'a first set needs only the session');
  e := tests.n5p_err(format($q$select public.member_set_pin(%L, '2468')$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"pin","code":"already_set"}]'::jsonb, 'member_set_pin never replaces an existing PIN');
  -- wrong current PINs: counted on the approval PIN's own counter, the 5th locks for 5 minutes; returned, not raised
  for i in 1..4 loop
    o := public.member_change_pin(c, '0000', '2468');
  end loop;
  return next is(o, '{"ok": false, "code": "INVALID_PIN"}'::jsonb, 'a wrong current PIN: INVALID_PIN, nothing else said');
  perform tests.as_postgres();
  return next is((select pin_failed_count from public.company_members where id = tests.n5p_k(r, 'bm_m')), 4, '... counted (the counter check_approval uses)');
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  o := public.member_change_pin(c, null, '2468');
  return next ok(o ->> 'code' = 'INVALID_PIN' and o ? 'locked_until', 'a missing current PIN counts too: the 5th locks');
  o := public.member_change_pin(c, '1357', '2468');
  return next ok(o ->> 'code' = 'INVALID_PIN' and o ? 'locked_until', 'while locked even the right PIN is refused');
  perform tests.as_postgres();
  return next is((select pin_failed_count from public.company_members where id = tests.n5p_k(r, 'bm_m')), 0, '... without counting');
  return next ok(extensions.crypt('1357', (select pin_hash from public.company_members where id = tests.n5p_k(r, 'bm_m')))
                 = (select pin_hash from public.company_members where id = tests.n5p_k(r, 'bm_m')), 'the PIN is unchanged');
  update public.company_members set pin_locked_until = now() - interval '1 second' where id = tests.n5p_k(r, 'bm_m');
  -- the POS PIN rule both ways
  update public.company_members set pos_pin_hash = extensions.crypt('9753', extensions.gen_salt('bf')) where id = tests.n5p_k(r, 'bm_m');
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  e := tests.n5p_err(format($q$select public.member_change_pin(%L, '1357', '9753')$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"pin","code":"same_as_pos_pin"}]'::jsonb, 'the new approval PIN may not be the POS PIN');
  e := tests.n5p_err(format($q$select public.member_change_pin(%L, '1357', '12a4')$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"pin","code":"invalid"}]'::jsonb, '4-6 digits');
  return next is(public.member_change_pin(c, '1357', '246810'), '{"ok": true, "has_pin": true}'::jsonb, 'the right current PIN changes it');
  perform tests.as_postgres();
  select pin_hash into v_h from public.company_members where id = tests.n5p_k(r, 'bm_m');
  return next ok(extensions.crypt('246810', v_h) = v_h and (select pin_failed_count = 0 and pin_locked_until is null from public.company_members
                 where id = tests.n5p_k(r, 'bm_m')), '... stored as bcrypt, the counter reset');
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  return next is(public.member_change_pin(c, '246810', null), '{"ok": true, "has_pin": false}'::jsonb, 'null clears it (with the current PIN)');
  return next is(public.member_set_pin(c, '1357'), '{"ok": true}'::jsonb, 'then a first set again needs only the session');
  -- the admin clear
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  e := tests.n5p_err(format($q$select public.member_clear_pin(%L, %L)$q$, c, r ->> 'bm_m'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:members.manage', 'a cashier cannot clear a PIN');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.member_clear_pin(c, tests.n5p_k(r, 'bm_m')), jsonb_build_object('ok', true, 'member_id', r -> 'bm_m', 'had_pin', true),
                 'the owner (members.manage) clears a forgotten approval PIN');
  perform tests.as_postgres();
  return next is((select pin_hash from public.company_members where id = tests.n5p_k(r, 'bm_m')), null, '... it is gone');
  return next ok((select pos_pin_hash from public.company_members where id = tests.n5p_k(r, 'bm_m')) is not null, '... the POS PIN is not touched');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(tests.n5p_err(format($q$select public.member_clear_pin(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'an unknown member');
  -- audit without values; rate rule; volatility
  perform tests.as_postgres();
  return next is((select string_agg(distinct action, ',' order by action) from audit.log where company_id = c and table_name = 'company_members'
                   and action in ('pin_set', 'pin_cleared', 'pin_change_refused', 'pin_cleared_by_admin')),
                 'pin_change_refused,pin_cleared,pin_cleared_by_admin,pin_set', 'every step is audited');
  return next ok(not exists (select 1 from audit.log l where l.company_id = c
                  and ((coalesce(l.old_data::text, '') || coalesce(l.new_data::text, '')) ~ '(pin_hash|\$2[abxy]?\$)'
                       or tests.leak_text(coalesce(l.old_data::text, '') || ' ' || coalesce(l.new_data::text, '')) ~ '(1357|246810)')),
                 '... without any PIN or hash');
  return next is((select max_hits || '/' || window_seconds || '/' || key_type from private.rate_limit_rules where scope = 'rpc:member_change_pin'), '5/3600/user',
                 'member_change_pin: 5 per user per hour');
end $$;

-- ------------------------------------------------------------------ 12 my_pin_status
create or replace function tests.test_n5_12_my_pin_status()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5p_new('n512'); c uuid := tests.n5p_k(r, 'c'); v jsonb; v_s uuid := tests.create_user('st.n512@x.test');
begin
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  return next is(public.my_pin_status(c), '{"has_pos_pin": false, "has_approval_pin": false}'::jsonb, 'nothing set: two false');
  perform tests.as_postgres();
  update public.company_members set pos_pin_hash = extensions.crypt('9753', extensions.gen_salt('bf')),
                                    pin_hash = extensions.crypt('1357', extensions.gen_salt('bf')), pin_locked_until = now() + interval '5 minutes'
   where id = tests.n5p_k(r, 'cs_m');
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  v := public.my_pin_status(c);
  return next is(v - 'approval_pin_locked_until', '{"has_pos_pin": true, "has_approval_pin": true}'::jsonb, 'both set: two true');
  return next ok(v ? 'approval_pin_locked_until', '... and the end of a lock while it lasts');
  return next ok(v::text !~ '\$2', 'never a hash');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.my_pin_status(c), '{"has_pos_pin": false, "has_approval_pin": false}'::jsonb, 'another member reads only their own');
  perform tests.set_claims(v_s);
  return next is(tests.n5p_err(format($q$select public.my_pin_status(%L)$q$, c)) ->> 'code', 'NOT_A_MEMBER', 'a stranger is refused');
  return next is((select provolatile::text from pg_proc where oid = 'public.my_pin_status(uuid)'::regprocedure), 's', 'a STABLE read');
end $$;

-- ------------------------------------------------------------------ 13 terminals: a lost answer, reinstatement
create or replace function tests.test_n5_13_terminals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5p_new('n513'); c uuid := tests.n5p_k(r, 'c'); b1 uuid := tests.n5p_k(r, 'b1'); t1 jsonb; t2 jsonb; t3 jsonb; e jsonb; v_cs2 uuid;
begin
  perform tests.as_postgres();
  v_cs2 := tests.create_user('cs2.n513@x.test');
  perform tests.add_member(c, v_cs2, 'cashier', array['B1']);
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  t1 := public.terminal_register(c, b1, 'fp-1', 'جهاز الكاشير');
  return next is(t1 ->> 'status', 'pending', 'a cashier registers a device: pending');
  t2 := public.terminal_register(c, b1, 'fp-1', 'جهاز الكاشير');
  return next is(t2, (t1 - 'status') || '{"status": "pending", "replayed": true}'::jsonb, 'the same request again (lost answer): the pending terminal, replayed');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.pos_terminals where company_id = c), 1, '... one terminal');
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  e := tests.n5p_err(format($q$select public.terminal_register(%L, %L, 'fp-1', 'اسم آخر')$q$, c, b1));
  return next is(e ->> 'code', 'DUPLICATE', 'another name: DUPLICATE');
  perform tests.set_claims(v_cs2);
  e := tests.n5p_err(format($q$select public.terminal_register(%L, %L, 'fp-1', 'جهاز الكاشير')$q$, c, b1));
  return next is(e ->> 'code', 'DUPLICATE', 'another member: DUPLICATE');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.terminal_approve(c, (t1 ->> 'id')::uuid);
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  e := tests.n5p_err(format($q$select public.terminal_register(%L, %L, 'fp-1', 'جهاز الكاشير')$q$, c, b1));
  return next is(e ->> 'code', 'DUPLICATE', 'once approved: DUPLICATE (only a pending request is replayed)');
  -- reinstate
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.terminal_revoke(c, (t1 ->> 'id')::uuid);
  perform tests.set_claims(tests.n5p_k(r, 'sk'));
  e := tests.n5p_err(format($q$select public.terminal_reinstate(%L, %L)$q$, c, t1 ->> 'id'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:terminals.manage', 'a storekeeper cannot reinstate');
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  return next is(public.terminal_reinstate(c, (t1 ->> 'id')::uuid), jsonb_build_object('id', t1 -> 'id', 'status', 'active'),
                 'a branch manager (terminals.manage) reinstates a revoked terminal');
  perform tests.as_postgres();
  return next is((select status || ':' || (approved_by = tests.n5p_k(r, 'bm')) from public.pos_terminals where id = (t1 ->> 'id')::uuid), 'active:true',
                 '... active, approved by the reinstater');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'terminal_reinstate' and record_id = (t1 ->> 'id')::uuid), '... audited');
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  return next is(public.terminal_reinstate(c, (t1 ->> 'id')::uuid) ->> 'status', 'active', 'already active: the same answer');
  -- pending and the plan rule
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  t3 := public.terminal_register(c, b1, 'fp-3', null);
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.terminal_reinstate(%L, %L)$q$, c, t3 ->> 'id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"status","code":"pending"}]'::jsonb, 'a pending terminal is approved, not reinstated');
  perform public.terminal_revoke(c, (t1 ->> 'id')::uuid);
  perform public.terminal_approve(c, (t3 ->> 'id')::uuid);
  perform tests.as_postgres();
  update public.companies set max_terminals = 1 where id = c;
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.terminal_reinstate(%L, %L)$q$, c, t1 ->> 'id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"max_terminals","code":"limit"}]'::jsonb, 'the plan''s active terminals are full: max_terminals/limit');
  return next is(tests.n5p_err(format($q$select public.terminal_reinstate(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'unknown: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ 14 open invites: read, re-issue, cancel
create or replace function tests.test_n5_14_invites()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5p_new('n514'); c uuid := tests.n5p_k(r, 'c'); i1 jsonb; i2 jsonb; n jsonb; v jsonb; e jsonb; v_u uuid;
begin
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  i1 := public.member_invite(c, 'acc.n514@x.test', 'accountant', null);
  i2 := public.member_invite(c, 'cash.n514@x.test', 'cashier', array[tests.n5p_k(r, 'b1')]);
  v := public.member_invites(c);
  return next is(jsonb_array_length(v -> 'invites'), 2, 'the owner lists the two open invites');
  return next is((select x - 'created_at' from jsonb_array_elements(v -> 'invites') x where x ->> 'member_id' = i1 ->> 'member_id'), jsonb_build_object('member_id', i1 -> 'member_id', 'invited_email', 'acc.n514@x.test', 'role', 'accountant',
                   'all_branches', true, 'branch_ids', '[]'::jsonb, 'expires_at', i1 -> 'expires_at', 'expired', false,
                   'email_status', 'none', 'email_at', null, 'opened_at', null, 'code_at', null, 'proved_at', null, 'email_capped', false), '... with the expiry (T010: and how far he got), never a token');
  return next is((select x -> 'branch_ids' from jsonb_array_elements(v -> 'invites') x where x ->> 'member_id' = i2 ->> 'member_id'), jsonb_build_array(r -> 'b1'), '... and the branches of a limited one');
  -- re-issue: a new token, the old one dead
  n := public.member_invite_reissue(c, (i1 ->> 'member_id')::uuid);
  return next ok(n ->> 'invite_token' <> i1 ->> 'invite_token' and (n ->> 'expires_at')::timestamptz > now() + interval '6 days', 're-issue: a new token for 7 days');
  perform tests.as_postgres();
  v_u := tests.create_user('acc.n514@x.test');
  update auth.users set email_confirmed_at = now() where id = v_u;
  perform tests.set_claims_code(v_u);
  return next is(tests.n5p_err(format($q$select public.member_accept_invite(%L)$q$, i1 ->> 'invite_token')) ->> 'code', 'NOT_FOUND', 'the old link is dead');
  return next is(public.member_accept_invite(n ->> 'invite_token') ->> 'member_id', i1 ->> 'member_id', 'the new link works');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.member_invite_reissue(%L, %L)$q$, c, i1 ->> 'member_id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"member_id","code":"not_invited"}]'::jsonb, 'an accepted invite is not re-issued');
  -- an expired invite, the seat rule
  perform tests.as_postgres();
  update public.company_members set invite_expires_at = now() - interval '1 day' where id = (i2 ->> 'member_id')::uuid;
  update public.companies set max_users = (select count(*) from public.company_members where company_id = c and status = 'active') where id = c;
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is((select x -> 'expired' from jsonb_array_elements(public.member_invites(c) -> 'invites') x where x ->> 'member_id' = i2 ->> 'member_id'),
                 'true'::jsonb, 'an expired invite is listed as expired');
  e := tests.n5p_err(format($q$select public.member_invite_reissue(%L, %L)$q$, c, i2 ->> 'member_id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"max_users","code":"limit"}]'::jsonb, 're-issuing an expired invite takes a seat: max_users/limit when full');
  -- cancel
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  e := tests.n5p_err(format($q$select public.member_invite_cancel(%L, %L)$q$, c, i2 ->> 'member_id'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:members.manage', 'a branch manager cannot cancel');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.member_invite_cancel(c, (i2 ->> 'member_id')::uuid), jsonb_build_object('member_id', i2 -> 'member_id', 'cancelled', true), 'the owner cancels');
  perform tests.as_postgres();
  return next ok(not exists (select 1 from public.company_members where id = (i2 ->> 'member_id')::uuid)
                 and not exists (select 1 from public.member_branches where member_id = (i2 ->> 'member_id')::uuid), '... the row and its branches are gone');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'member_invite_cancel')
                 and exists (select 1 from audit.log where company_id = c and action = 'member_invite_reissue'), 're-issue and cancel are audited');
  return next ok(not exists (select 1 from audit.log l where l.company_id = c
                  and (coalesce(l.old_data::text, '') || coalesce(l.new_data::text, '')) ~ (n ->> 'invite_token')), '... without the token');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.member_invite_cancel(%L, %L)$q$, c, r ->> 'cs_m'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"member_id","code":"not_invited"}]'::jsonb, 'an active member is not an invite');
  return next is(tests.n5p_err(format($q$select public.member_invite_cancel(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'unknown: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ 15 reactivate a suspended member
create or replace function tests.test_n5_15_reactivate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5p_new('n515'); c uuid := tests.n5p_k(r, 'c'); e jsonb; o2 uuid; o2m uuid;
begin
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.member_suspend(c, tests.n5p_k(r, 'cs_m'));
  return next is(public.member_reactivate(c, tests.n5p_k(r, 'cs_m')), jsonb_build_object('id', r -> 'cs_m', 'status', 'active'), 'the owner reactivates a suspended cashier');
  perform tests.as_postgres();
  return next is((select status from public.company_members where id = tests.n5p_k(r, 'cs_m')), 'active', '... active again');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'member_reactivate' and record_id = tests.n5p_k(r, 'cs_m')), '... audited');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.member_reactivate(c, tests.n5p_k(r, 'cs_m')) ->> 'status', 'active', 'already active: the same answer');
  -- the seat rule
  perform public.member_suspend(c, tests.n5p_k(r, 'cs_m'));
  perform tests.as_postgres();
  update public.companies set max_users = (select count(*) from public.company_members where company_id = c and status = 'active') where id = c;
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.member_reactivate(%L, %L)$q$, c, r ->> 'cs_m'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"max_users","code":"limit"}]'::jsonb, 'no free seat: max_users/limit');
  perform tests.as_postgres();
  update public.companies set max_users = null where id = c;
  -- an owner is reactivated by an owner only
  o2 := tests.create_user('o2.n515@x.test');
  o2m := tests.add_member(c, o2, 'owner');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'members.manage', true);
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.member_suspend(c, o2m);
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  e := tests.n5p_err(format($q$select public.member_reactivate(%L, %L)$q$, c, o2m));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:owner', 'a non-owner with members.manage cannot reactivate an owner');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.member_reactivate(c, o2m) ->> 'status', 'active', '... an owner can');
  -- an invite is not a suspended member
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.member_reactivate(%L, %L)$q$, c, public.member_invite(c, 'x.n515@x.test', 'accountant', null) ->> 'member_id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"member_id","code":"not_suspended"}]'::jsonb, 'an invite: not_suspended');
  perform tests.set_claims(tests.n5p_k(r, 'sk'));
  e := tests.n5p_err(format($q$select public.member_reactivate(%L, %L)$q$, c, r ->> 'cs_m'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:members.manage', 'a storekeeper cannot');
end $$;
