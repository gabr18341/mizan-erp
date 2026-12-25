-- T010 (migrations 20270124000001 to 20270124000009): the invitation from the link to inside the company. The preview for every state and every
-- viewer, the record of the links, the e-mail mark, the progress the inviter sees, the first visit, and that the acceptance is as strict as it was.
-- Its own test group: it needs only _helpers.sql.

create or replace function tests.t10_err(p_sql text)
returns text language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return v_msg || case when v_detail like '{"errors"%' then ':' || (v_detail::jsonb -> 'errors' -> 0 ->> 'field') || '/' || (v_detail::jsonb -> 'errors' -> 0 ->> 'code') else '' end;
end $$;

/** a company with its owner, and an open invite of a cashier for branch B1: {c, o, b1, m, tok, email} */
create or replace function tests.t10_new(p_tag text)
returns jsonb language plpgsql as $$
declare
  o uuid := tests.create_user('o.' || p_tag || '@x.test'); c uuid; r jsonb;
begin
  c := tests.create_company_fixture(o, 2);
  update public.companies set name = 'شركة ' || p_tag where id = c;
  update public.profiles set full_name = 'المالك ' || p_tag where user_id = o;
  perform tests.set_claims(o);
  r := public.member_invite(c, 'new.' || p_tag || '@x.test', 'cashier', array[tests.branch_id(c, 'B1')]);
  perform tests.as_postgres();
  return jsonb_build_object('c', c, 'o', o, 'b1', tests.branch_id(c, 'B1'), 'm', r ->> 'member_id', 'tok', r ->> 'invite_token',
                            'email', 'new.' || p_tag || '@x.test', 'exp', r ->> 'expires_at');
end $$;

/** an account with a confirmed e-mail */
create or replace function tests.t10_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := tests.create_user(p_email);
begin
  update auth.users set email_confirmed_at = now(), confirmation_sent_at = now() where id = v;
  update auth.users set encrypted_password = 'his own' where id = v;      -- after the mailbox: a password set before it does not survive an open invitation
  delete from public.profiles where user_id = v;      -- as sign-up leaves it: no profile yet
  return v;
end $$;

/** the one session of this account, opened by a code from its mailbox p_ago before now (null: by a password). No password was set in it */
create or replace function tests.t10_code(p_user uuid, p_ago interval)
returns void language plpgsql as $$
begin
  perform tests.set_claims(p_user);
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb || jsonb_build_object('amr', jsonb_build_array(
    jsonb_build_object('method', case when p_ago is null then 'password' else 'otp' end, 'timestamp', floor(extract(epoch from now() - coalesce(p_ago, '0'))))))) ::text, true);
  perform tests.open_session(p_user);
  delete from private.account_password_set where user_id = p_user;
end $$;

/** the preview as the anon role itself, through its grant */
create or replace function tests.t10_anon(p_tok text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_anon();
  v := public.member_invite_preview(p_tok);
  perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.t10_as(p_user uuid, p_tok text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(p_user);
  v := public.member_invite_preview(p_tok);
  perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.t10_result(p_tok text)
returns text language sql as $$
  select result || ':' || (closed_at is not null)::text from private.member_invite_tokens where token_hash = encode(extensions.digest(p_tok, 'sha256'), 'hex') $$;

/** what the owner's list says about the invite */
create or replace function tests.t10_row(r jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.set_claims((r ->> 'o')::uuid);
  select x into v from jsonb_array_elements(public.member_invites((r ->> 'c')::uuid) -> 'invites') x where x ->> 'member_id' = r ->> 'm';
  perform tests.as_postgres();
  return v;
end $$;

-- ------------------------------------------------------------------ 01 what the holder of a live link is told
create or replace function tests.test_t10_01_preview_open()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1001'); v jsonb; v_other uuid := tests.t10_user('other.t1001@x.test'); v_inv uuid;
begin
  v := tests.t10_anon(r ->> 'tok');
  return next is(v - 'expires_at', jsonb_build_object('state', 'open', 'company_name', 'شركة t1001', 'role', 'cashier', 'invited_email', r ->> 'email',
    'inviter_name', 'المالك t1001', 'viewer', 'none'), 'a visitor: the company, the role, the e-mail, who invited');
  return next ok((v ->> 'expires_at')::timestamptz > now() + interval '6 days', '... and when it ends');
  return next is(tests.t10_as(v_other, r ->> 'tok') ->> 'viewer', 'other', 'signed in with another account: other');
  return next ok(not tests.t10_as(v_other, r ->> 'tok') ? 'company_id', '... who learns no company id');
  v := tests.t10_as((r ->> 'o')::uuid, r ->> 'tok');
  return next is(v ->> 'viewer' || ':' || (v ->> 'company_id'), 'member:' || (r ->> 'c'), 'the owner on his own link: a member already');
  -- what the holder of the link hears is the same whatever account the address has: none, one that waits, one without a password, one with
  v := tests.t10_anon(r ->> 'tok');
  v_inv := tests.create_user('New.T1001@x.test');
  return next is(tests.t10_anon(r ->> 'tok'), v, 'an account that waits for its code: not said');
  return next is(tests.t10_as(v_inv, r ->> 'tok') ->> 'viewer', 'other', 'a session whose e-mail is not confirmed is not the invited one');
  update auth.users set email_confirmed_at = now(), encrypted_password = null, raw_user_meta_data = '{"full_name": "typed by a stranger"}' where id = v_inv;
  delete from public.profiles where user_id = v_inv;
  return next is(tests.t10_anon(r ->> 'tok'), v, 'a confirmed one without a password: not said');
  return next ok(not tests.t10_as(v_other, r ->> 'tok') ?| array['has_password', 'proved', 'password_fresh', 'name'], '... nor to another account');
  return next is(tests.t10_as(v_inv, r ->> 'tok') - array['company_name', 'role', 'invited_email', 'inviter_name', 'expires_at', 'state'],
                 '{"viewer": "invited", "has_password": false, "password_dropped": true, "proved": false, "password_fresh": false, "name": null}'::jsonb, 'the invited person himself: no password yet; a name nobody proved is not offered');
  -- the random password Supabase gives an account made by a code (no trigger cleared it): marked by the app as not chosen
  update auth.users set encrypted_password = 'random', raw_user_meta_data = '{"mz_password_pending": true}' where id = v_inv;
  return next is((tests.t10_as(v_inv, r ->> 'tok') -> 'has_password')::text || (tests.t10_as(v_inv, r ->> 'tok') -> 'password_dropped')::text, 'falsefalse',
                 'a password he never chose is no password, and none of his was dropped');
  update auth.users set encrypted_password = 'x', raw_user_meta_data = '{"mz_password_pending": null}' where id = v_inv;
  return next is(tests.t10_as(v_inv, r ->> 'tok') -> 'has_password', 'true'::jsonb, 'chosen: he has one');
  return next is(tests.t10_anon(r ->> 'tok'), v, '... and the holder of the link hears the same as ever');
  -- without a name the inviter is his e-mail
  update public.profiles set full_name = '  ' where user_id = (r ->> 'o')::uuid;
  return next is(tests.t10_anon(r ->> 'tok') ->> 'inviter_name', 'o.t1001@x.test', 'an inviter with no name is his e-mail');
end $$;

-- ------------------------------------------------------------------ 02 dead links and wrong ones
create or replace function tests.test_t10_02_preview_dead()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1002'); c uuid := (r ->> 'c')::uuid; v jsonb; v_tok2 text; v_tok3 text; v_inv uuid; v_unknown constant jsonb := '{"state": "unknown"}';
begin
  return next is(tests.t10_anon(repeat('A', 43)), v_unknown, 'a token never issued');
  return next is(tests.t10_anon('nope'), v_unknown, 'a malformed one: the same answer');
  return next is(tests.t10_anon(null), v_unknown, 'none: the same answer');
  return next is(tests.t10_anon((r ->> 'tok') || 'x'), v_unknown, 'one letter more: the same answer');
  return next is((select count(*)::int from private.rate_hits where key like 'inv:%'), 0, 'nothing is written for them');

  perform tests.set_claims((r ->> 'o')::uuid);
  v := public.member_invite_reissue(c, (r ->> 'm')::uuid);
  v_tok2 := v ->> 'invite_token';
  return next is(tests.t10_anon(r ->> 'tok'), '{"state": "replaced", "company_name": "شركة t1002"}'::jsonb, 'a new link was issued: the old one says replaced, and the company only');
  return next is(tests.t10_anon(v_tok2) ->> 'state', 'open', '... the new one is open');

  update public.company_members set invite_expires_at = now() - interval '1 second' where id = (r ->> 'm')::uuid;
  return next is(tests.t10_anon(v_tok2), '{"state": "expired", "company_name": "شركة t1002"}'::jsonb, 'seven days passed');
  -- the same e-mail invited again after the end: the row is used again
  perform tests.set_claims((r ->> 'o')::uuid);
  v := public.member_invite(c, r ->> 'email', 'accountant', null);
  v_tok3 := v ->> 'invite_token';
  return next is(tests.t10_anon(v_tok2) ->> 'state', 'replaced', 'invited again after the end: the expired link says replaced');
  return next is(tests.t10_anon(v_tok3) ->> 'role', 'accountant', '... and the new one the new role');

  perform tests.set_claims((r ->> 'o')::uuid);
  perform public.member_invite_cancel(c, (v ->> 'member_id')::uuid);
  return next is(tests.t10_anon(v_tok3), '{"state": "cancelled", "company_name": "شركة t1002"}'::jsonb, 'cancelled, though the invite itself is gone');
  return next is(tests.t10_anon(v_tok2) ->> 'state', 'replaced', '... the older ones keep their own end');

  perform tests.set_claims((r ->> 'o')::uuid);
  v := public.member_invite(c, r ->> 'email', 'accountant', null);
  v_inv := tests.t10_user(r ->> 'email');
  perform tests.set_claims_code(v_inv);
  perform public.member_accept_invite(v ->> 'invite_token');
  return next is(tests.t10_anon(v ->> 'invite_token'), '{"state": "accepted", "company_name": "شركة t1002"}'::jsonb, 'used: a visitor learns the company''s name only');
  return next is(tests.t10_as(tests.t10_user('else.t1002@x.test'), v ->> 'invite_token'), '{"state": "accepted", "company_name": "شركة t1002"}'::jsonb, '... another account too');
  return next is(tests.t10_as(v_inv, v ->> 'invite_token'), jsonb_build_object('state', 'accepted', 'company_name', 'شركة t1002', 'viewer', 'member', 'company_id', c),
                 '... the member himself is led to his company');
  update public.company_members set status = 'suspended' where company_id = c and user_id = v_inv;
  return next is(tests.t10_as(v_inv, v ->> 'invite_token'), '{"state": "accepted", "company_name": "شركة t1002"}'::jsonb, '... not when he is suspended');
end $$;

-- ------------------------------------------------------------------ 03 reading a link changes nothing but the first opening
create or replace function tests.test_t10_03_opening()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1003'); m uuid := (r ->> 'm')::uuid; v_before jsonb; v_after jsonb; v_at timestamptz; v jsonb; i int;
begin
  return next is((select invite_opened_at from public.company_members where id = m), null, 'not opened yet');
  perform tests.t10_as((r ->> 'o')::uuid, r ->> 'tok');
  return next is((select invite_opened_at from public.company_members where id = m), null, 'the owner trying the link he copied does not count');
  select to_jsonb(x) into v_before from public.company_members x where id = m;
  perform tests.t10_anon(r ->> 'tok');
  select to_jsonb(x) into v_after from public.company_members x where id = m;
  v_at := (v_after ->> 'invite_opened_at')::timestamptz;
  return next ok(v_at is not null, 'the first reading stamps the opening');
  return next is(v_after - 'invite_opened_at', v_before - 'invite_opened_at', '... and nothing else of the invite');
  update public.company_members set invite_opened_at = v_at - interval '1 hour' where id = m;
  perform tests.t10_anon(r ->> 'tok');
  return next is((select invite_opened_at from public.company_members where id = m), v_at - interval '1 hour', 'a later reading leaves the first time');
  return next is(tests.t10_result(r ->> 'tok'), 'open:false', 'the link is still open');
  return next is((select count(*)::int from public.company_members where company_id = (r ->> 'c')::uuid and user_id is not null), 1, 'nobody joined');
  -- a new link starts again
  perform tests.set_claims((r ->> 'o')::uuid);
  perform public.member_invite_mail_mark((r ->> 'c')::uuid, m, (r ->> 'exp')::timestamptz, true);
  v := public.member_invite_reissue((r ->> 'c')::uuid, m);
  perform tests.as_postgres();
  return next is((select invite_email_status || ':' || coalesce(invite_email_at::text, '-') || ':' || coalesce(invite_opened_at::text, '-') from public.company_members where id = m),
                 'none:-:-', 'a new link: not mailed, not opened');
  -- 3000 readings a minute of one link by everybody together: what bounds the rows it writes. Nothing the caller says about himself is asked or believed
  perform tests.t10_anon(v ->> 'invite_token');
  insert into private.rate_hits (key) select key from private.rate_hits, generate_series(1, 2999) where key = 'inv:' || left(encode(extensions.digest(v ->> 'invite_token', 'sha256'), 'hex'), 32);
  perform set_config('request.headers', '{"x-forwarded-for": "203.0.113.8", "x-mizan-visitor": "203.0.113.9"}', true);
  return next is(tests.t10_err(format($q$select tests.t10_anon(%L)$q$, v ->> 'invite_token')), 'RATE_LIMITED', 'the 3001st reading of one link in a minute is refused, whatever address the caller names');
  perform tests.as_postgres();
  perform set_config('request.headers', '', true);
  return next ok(not exists (select 1 from private.rate_hits where position('203.0.113' in key) > 0), 'the counter holds no address');
  return next ok(not exists (select 1 from private.rate_hits where position(v ->> 'invite_token' in key) > 0), 'the counter holds no token');
  return next is((select provolatile::text || prosecdef::text from pg_proc where oid = 'public.member_invite_preview(text, boolean)'::regprocedure), 'vtrue', 'volatile (counted) and security definer');
end $$;

-- ------------------------------------------------------------------ 04 the record of the links
create or replace function tests.test_t10_04_record()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1004'); c uuid := (r ->> 'c')::uuid; m uuid := (r ->> 'm')::uuid; v_inv uuid := tests.t10_user('new.t1004@x.test'); v jsonb;
begin
  return next is(tests.t10_result(r ->> 'tok'), 'open:false', 'member_invite writes the link');
  return next is((select issued_by from private.member_invite_tokens where member_id = m), (r ->> 'o')::uuid, '... and who issued it');
  perform tests.set_claims((r ->> 'o')::uuid);
  v := public.member_invite_reissue(c, m);
  return next is(tests.t10_result(r ->> 'tok') || ' ' || tests.t10_result(v ->> 'invite_token'), 'replaced:true open:false', 'reissue closes the old, opens the new');
  perform tests.set_claims_code(v_inv);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_FOUND', 'the replaced link accepts nothing');
  perform public.member_accept_invite(v ->> 'invite_token');
  perform tests.as_postgres();
  return next is(tests.t10_result(v ->> 'invite_token'), 'accepted:true', 'accepting closes it');
  return next throws_ok(format($q$insert into private.member_invite_tokens (token_hash, company_id, member_id, email_hash) values (%L, %L, %L, %L), (%L, %L, %L, %L)$q$,
    repeat('a', 64), c, m, repeat('c', 64), repeat('b', 64), c, m, repeat('c', 64)), '23505', null, 'two open links of one invite cannot exist');
  return next ok(not exists (select 1 from private.member_invite_tokens t where t::text like '%' || (r ->> 'tok') || '%' or t::text like '%' || (v ->> 'invite_token') || '%'),
                 'no token is stored');
  return next ok(not exists (select 1 from audit.log l where l.company_id = c and (l::text like '%' || (r ->> 'tok') || '%' or l::text like '%' || (v ->> 'invite_token') || '%'
                   or l::text like '%' || encode(extensions.digest(v ->> 'invite_token', 'sha256'), 'hex') || '%')), 'the audit holds neither a token nor its hash');
  return next ok(not has_table_privilege('anon', 'private.member_invite_tokens', 'select') and not has_table_privilege('authenticated', 'private.member_invite_tokens', 'select'),
                 'no API role reads the record');
  return next ok(not has_column_privilege('authenticated', 'public.company_members', 'invite_opened_at', 'select')
             and not has_column_privilege('authenticated', 'public.company_members', 'invite_email_status', 'select')
             and not has_column_privilege('authenticated', 'public.company_members', 'accepted_at', 'select')
             and not has_column_privilege('authenticated', 'public.company_members', 'first_seen_at', 'select'), 'nor the stamps of a member');
end $$;

-- ------------------------------------------------------------------ 05 the wall: only the invited, confirmed e-mail joins
create or replace function tests.test_t10_05_accept()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1005'); c uuid := (r ->> 'c')::uuid; v_inv uuid; v jsonb; r2 jsonb; v_two uuid;
begin
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_FOUND', 'the inviter with the copied link does not join');
  -- he signs up as the invited e-mail: without the code from its mailbox the account is not confirmed
  v_inv := tests.create_user('new.t1005@x.test');
  delete from public.profiles where user_id = v_inv;
  update auth.users set raw_user_meta_data = jsonb_build_object('full_name', E'  سارة\u202e أحمد  ') where id = v_inv;
  perform tests.set_claims(v_inv);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_FOUND', 'nor as the invited e-mail without its code');
  perform tests.set_claims(null);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_AUTHENTICATED', 'nor a visitor');
  return next ok(not has_function_privilege('anon', 'public.member_accept_invite(text)', 'execute'), '... who cannot even call it');
  perform tests.as_postgres();
  update auth.users set email_confirmed_at = now() where id = v_inv;
  -- the owner's decision: the account and its password are not enough, by the link either
  perform tests.t10_code(v_inv, null);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'VALIDATION_FAILED:mailbox/unproved', 'the invited account, opened by its password, with the link: a code first');
  perform tests.t10_code(v_inv, '2 seconds');
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'VALIDATION_FAILED:mailbox/unproved', '... nor by a code from before the link');
  perform tests.t10_code(v_inv, '0');
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'VALIDATION_FAILED:password/unchanged', 'a code of now, and the password of before: a new one first');
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, repeat('Q', 43))), 'NOT_FOUND', '... while a link that is not right is NOT_FOUND as ever');
  perform tests.as_postgres();
  insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at) values (gen_random_uuid(), v_inv, 'totp', 'verified', now(), now());
  perform tests.set_claims_code(v_inv);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'MFA_REQUIRED', 'two-step on: the code, and then the second step');
  perform tests.as_postgres();
  delete from auth.mfa_factors where user_id = v_inv;
  perform tests.set_claims_code(v_inv);
  v := public.member_accept_invite(r ->> 'tok');
  return next is(v, jsonb_build_object('company_id', c, 'member_id', r ->> 'm', 'branch_id', r ->> 'b1'), 'confirmed: he joins, and is told his one branch');
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_FOUND', 'once');
  perform tests.as_postgres();
  return next ok((select accepted_at is not null and first_seen_at is null from public.company_members where id = (r ->> 'm')::uuid), 'when he accepted is kept');
  return next is((select full_name from public.profiles where user_id = v_inv), 'سارة أحمد', 'the name he typed is his name, trimmed, no direction character');
  -- several branches: none is named; a name he has is not replaced
  r2 := tests.t10_new('t1005b');
  perform tests.set_claims((r2 ->> 'o')::uuid);
  v := public.member_invite((r2 ->> 'c')::uuid, 'new.t1005@x.test', 'accountant', null);
  perform tests.as_postgres();
  update auth.users set raw_user_meta_data = '{"full_name": "اسم آخر"}' where id = v_inv;
  perform tests.set_claims_code(v_inv);
  v := public.member_accept_invite(v ->> 'invite_token');
  return next is(v -> 'branch_id', 'null'::jsonb, 'every branch: no single one to open');
  perform tests.as_postgres();
  return next is((select full_name from public.profiles where user_id = v_inv), 'سارة أحمد', 'a name he has stays');
  -- the limit of users is as it was
  update public.companies set max_users = 2 where id = c;
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(tests.t10_err(format($q$select public.member_invite(%L, 'more.t1005@x.test', 'accountant', null)$q$, c)), 'VALIDATION_FAILED:max_users/limit', 'the limit of users as before');
end $$;

-- ------------------------------------------------------------------ 06 the e-mail mark
create or replace function tests.test_t10_06_mail_mark()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1006'); c uuid := (r ->> 'c')::uuid; m uuid := (r ->> 'm')::uuid; r2 jsonb := tests.t10_new('t1006b'); v_cs uuid := tests.create_user('cs.t1006@x.test');
  v_sql text := format($q$select public.member_invite_mail_mark(%L, %L, %L, true)$q$, r ->> 'c', r ->> 'm', r ->> 'exp'); v_inv uuid;
begin
  return next is(tests.t10_row(r) ->> 'email_status', 'none', 'before the e-mail');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(public.member_invite_mail_mark(c, m, (r ->> 'exp')::timestamptz), jsonb_build_object('member_id', m, 'send', true), 'before it is sent it is claimed');
  return next is(public.member_invite_mail_mark(c, m, (r ->> 'exp')::timestamptz), jsonb_build_object('member_id', m, 'send', false, 'capped', false), '... once for each link: no second e-mail of it');
  return next is(tests.t10_row(r) ->> 'email_status', 'none', '... and says nothing about an outcome yet');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(public.member_invite_mail_mark(c, m, (r ->> 'exp')::timestamptz, false), jsonb_build_object('member_id', m, 'email_status', 'failed'), 'the e-mail failed');
  return next is(tests.t10_row(r) ->> 'email_status', 'failed', '... and the list says so');
  return next is(tests.t10_anon(r ->> 'tok') ->> 'state', 'open', '... while the link works');
  perform tests.set_claims((r ->> 'o')::uuid);
  perform public.member_invite_mail_mark(c, m, (r ->> 'exp')::timestamptz, true);
  return next ok(tests.t10_row(r) ->> 'email_status' = 'sent' and tests.t10_row(r) ->> 'email_at' is not null, 'sent, with its time');
  return next is((select string_agg(new_data ->> 'status', ',' order by id) from audit.log where company_id = c and action = 'member_invite_mail'), 'failed,sent', 'both audited');
  return next ok(not exists (select 1 from audit.log where company_id = c and action = 'member_invite_mail' and new_data::text like '%@%'), '... without the address');
  -- who may
  perform tests.add_member(c, v_cs, 'cashier', array['B1']);
  perform tests.set_claims(v_cs);
  return next is(tests.t10_err(v_sql), 'INSUFFICIENT_PERMISSION', 'a cashier may not');
  perform tests.set_claims((r2 ->> 'o')::uuid);
  return next is(tests.t10_err(v_sql), 'NOT_A_MEMBER', 'nor the owner of another company');
  return next is(tests.t10_err(format($q$select public.member_invite_mail_mark(%L, %L, now(), true)$q$, r2 ->> 'c', m)), 'NOT_FOUND', '... nor through his own');
  return next is(tests.t10_err(format($q$select public.member_invite_mail_mark(%L, %L, now())$q$, r ->> 'c', m)), 'NOT_A_MEMBER', '... nor claim one');
  perform tests.set_claims(null);
  return next is(tests.t10_err(v_sql), 'NOT_AUTHENTICATED', 'nor a visitor');
  return next ok(not has_function_privilege('anon', 'public.member_invite_mail_mark(uuid, uuid, timestamptz, boolean)', 'execute'), '... who has no grant');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(tests.t10_err(format($q$select public.member_invite_mail_mark(%L, %L, %L::timestamptz - interval '1 minute', false)$q$, c, m, r ->> 'exp')),
                 'VALIDATION_FAILED:expires_at/replaced', 'the end of an older link''s e-mail says nothing about the link he has now');
  return next is(tests.t10_row(r) ->> 'email_status', 'sent', '... and changes nothing');
  perform tests.as_postgres();
  v_inv := tests.t10_user(r ->> 'email');
  perform tests.set_claims_code(v_inv);
  perform public.member_accept_invite(r ->> 'tok');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(tests.t10_err(v_sql), 'VALIDATION_FAILED:member_id/not_invited', 'accepted in the meantime: refused, nothing lost');
end $$;

-- ------------------------------------------------------------------ 07 how far he got, step by step, and who may read it
create or replace function tests.test_t10_07_progress()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1007'); c uuid := (r ->> 'c')::uuid; m uuid := (r ->> 'm')::uuid; v jsonb; v_inv uuid; v_cs uuid := tests.create_user('cs.t1007@x.test');
begin
  v := tests.t10_row(r);
  return next is(v ->> 'email_status' || (v -> 'opened_at')::text || (v -> 'code_at')::text || (v -> 'proved_at')::text || (v -> 'expired')::text, 'nonenullnullnullfalse', 'nothing yet');
  return next ok(not v ?| array['signup_at', 'confirmed_at', 'last_sign_in_at'], 'no time of Supabase Auth''s own is among them');
  -- an account of the address that comes and goes elsewhere: the inviter reads nothing of it, not even that it exists
  perform tests.t10_anon(r ->> 'tok');
  v := tests.t10_row(r);
  return next ok(v ->> 'opened_at' is not null and v -> 'code_at' = 'null'::jsonb, 'opened');
  v_inv := tests.create_user(r ->> 'email');
  delete from public.profiles where user_id = v_inv;
  update auth.users set confirmation_sent_at = now(), recovery_sent_at = now(), email_confirmed_at = now(), last_sign_in_at = now() where id = v_inv;
  return next is(tests.t10_row(r), v, 'the address has an account that asked for a code, was confirmed and signed in, all after the link: the list says the same to the letter');
  perform tests.set_claims_code(v_inv);
  perform public.my_invitations();
  return next is(tests.t10_row(r), v, '... also when he reads his own list of invitations, his mailbox proved');
  -- the steps through this link
  perform tests.as_anon();
  perform public.member_invite_preview(r ->> 'tok', true);
  v := tests.t10_row(r);
  return next ok(v ->> 'code_at' is not null and v -> 'proved_at' = 'null'::jsonb, 'the page of this link asked for his code');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next ok(tests.t10_row(r) -> 'proved_at' = 'null'::jsonb, 'not proved yet');
  perform tests.t10_as(tests.t10_user('other.t1007@x.test'), r ->> 'tok');
  perform tests.t10_code(v_inv, null);
  perform public.member_invite_preview(r ->> 'tok');
  return next is(tests.t10_row(r) -> 'proved_at', 'null'::jsonb, 'another account, or his own opened by its password: not proved');
  perform tests.t10_code(v_inv, '0');
  perform public.member_invite_preview(r ->> 'tok');
  return next ok(tests.t10_row(r) ->> 'proved_at' is not null, 'he reads the link with his mailbox proved: the step is there, and stays');
  -- a new link starts again
  perform tests.set_claims((r ->> 'o')::uuid);
  r := r || jsonb_build_object('tok', public.member_invite_reissue(c, m) ->> 'invite_token');
  v := tests.t10_row(r);
  return next is((v -> 'opened_at')::text || (v -> 'code_at')::text || (v -> 'proved_at')::text, 'nullnullnull', 'a new link starts again');
  perform tests.set_claims_code(v_inv);
  perform public.member_accept_invite(r ->> 'tok');
  return next is(tests.t10_row(r), null, 'accepted: no longer among the invites');
  perform tests.set_claims((r ->> 'o')::uuid);
  select x into v from jsonb_array_elements(public.member_invites(c) -> 'members') x where x ->> 'member_id' = m::text;
  return next ok(v ? 'name', 'his name is there, for the list');
  return next ok(v ->> 'accepted_at' is not null and v ->> 'last_sign_in_at' is not null and v -> 'first_seen_at' = 'null'::jsonb, 'among the members: accepted, signed in, not entered yet');
  perform tests.as_postgres();
  update public.company_members set status = 'suspended' where id = m;
  perform tests.set_claims((r ->> 'o')::uuid);
  select x into v from jsonb_array_elements(public.member_invites(c) -> 'members') x where x ->> 'member_id' = m::text;
  return next is(v -> 'last_sign_in_at', 'null'::jsonb, 'a suspended member''s sign-ins are his own again');
  perform tests.as_postgres();
  update public.company_members set status = 'active' where id = m;
  -- the first visit
  perform tests.set_claims(v_inv);
  return next is(public.my_effective_permissions(c) -> 'first_visit', 'true'::jsonb, 'his first visit is told to him');
  return next is(public.member_first_seen(c), '{"ok": true}'::jsonb, '... and written');
  return next ok(not public.my_effective_permissions(c) ? 'first_visit', '... once: afterwards the answer is what it was');
  perform tests.as_postgres();
  update public.company_members set first_seen_at = now() - interval '1 day' where id = m;
  perform tests.set_claims(v_inv);
  perform public.member_first_seen(c);
  perform tests.as_postgres();
  return next is((select first_seen_at from public.company_members where id = m), now() - interval '1 day', 'the first time stays');
  -- a member from before the release
  perform tests.set_claims((r ->> 'o')::uuid);
  return next ok(not public.my_effective_permissions(c) ? 'first_visit', 'the owner never accepted an invitation: no first visit');
  perform public.member_first_seen(c);
  perform tests.as_postgres();
  return next is((select first_seen_at from public.company_members where company_id = c and user_id = (r ->> 'o')::uuid), null, '... and no stamp');
  -- who may read it
  perform tests.add_member(c, v_cs, 'cashier', array['B1']);
  perform tests.set_claims(v_cs);
  return next is(tests.t10_err(format($q$select public.member_invites(%L)$q$, c)), 'INSUFFICIENT_PERMISSION', 'only who manages the members reads it');
  perform tests.set_claims(tests.create_user('st.t1007@x.test'));
  return next is(tests.t10_err(format($q$select public.member_first_seen(%L)$q$, c)), 'NOT_A_MEMBER', 'a stranger enters nothing');
  return next ok(not has_function_privilege('anon', 'public.member_first_seen(uuid)', 'execute'), 'nor a visitor');
end $$;

-- ------------------------------------------------------------------ 08 an invitation opened before this release keeps working
create or replace function tests.test_t10_08_older_invites()
returns setof text language plpgsql as $$
declare
  o uuid := tests.create_user('o.t1008@x.test'); c uuid; m uuid := gen_random_uuid(); v_tok text := repeat('Zz9', 14) || 'q'; v_inv uuid := tests.t10_user('old.t1008@x.test'); v jsonb;
  r2 jsonb; r3 jsonb; v_new text := repeat('Yy8', 14) || 'n';
begin
  c := tests.create_company_fixture(o, 1);
  -- the row as the earlier release left it, then the statement of the migration (BACKFILL T10-TOKENS)
  insert into public.company_members (id, company_id, invited_email, role, all_branches, status, invite_token_hash, invite_expires_at, created_by)
  values (m, c, 'old.t1008@x.test', 'accountant', true, 'invited', encode(extensions.digest(v_tok, 'sha256'), 'hex'), now() + interval '3 days', o);
-- ==== BEGIN BACKFILL T10-TOKENS ====
update private.member_invite_tokens t set result = case when m.user_id is null then 'replaced' else 'accepted' end, closed_at = now()
  from public.company_members m
 where m.id = t.member_id and t.result = 'open' and m.invite_token_hash is distinct from t.token_hash;
insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, issued_at, email_hash)
select m.invite_token_hash, m.company_id, m.id, coalesce(m.updated_by, m.created_by), coalesce(m.invite_expires_at - interval '7 days', m.created_at),
       encode(extensions.digest(lower(m.invited_email), 'sha256'), 'hex')
  from public.company_members m
 where m.status = 'invited' and m.user_id is null and m.invite_token_hash is not null
on conflict do nothing;
-- ==== END BACKFILL T10-TOKENS ====
  return next is((select count(*)::int from private.member_invite_tokens where company_id = c), 1, 'it has its record');
  v := tests.t10_as(v_inv, v_tok);
  return next is(v ->> 'state' || ':' || (v ->> 'viewer') || ':' || (v ->> 'inviter_name'), 'open:invited:o.t1008', 'its link opens the page');
  perform tests.set_claims_code(v_inv);
  return next is((public.member_accept_invite(v_tok)) ->> 'company_id', c::text, 'and joins');
  return next is(tests.t10_result(v_tok), 'accepted:true', '... and is recorded as used');
  -- between the files the released functions still run: a second invitation gets a new link, a third is accepted, and neither tells the record
  r2 := tests.t10_new('t1008b'); r3 := tests.t10_new('t1008c');
  update public.company_members set invite_token_hash = encode(extensions.digest(v_new, 'sha256'), 'hex') where id = (r2 ->> 'm')::uuid;
  update public.company_members set invite_token_hash = null, invite_expires_at = null, status = 'active', user_id = tests.create_user('new.t1008c@x.test') where id = (r3 ->> 'm')::uuid;
  return next is(tests.t10_anon(v_new) ->> 'state', 'unknown', 'before the block: the new link has no record');
-- ==== BEGIN BACKFILL T10-TOKENS ====
update private.member_invite_tokens t set result = case when m.user_id is null then 'replaced' else 'accepted' end, closed_at = now()
  from public.company_members m
 where m.id = t.member_id and t.result = 'open' and m.invite_token_hash is distinct from t.token_hash;
insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, issued_at, email_hash)
select m.invite_token_hash, m.company_id, m.id, coalesce(m.updated_by, m.created_by), coalesce(m.invite_expires_at - interval '7 days', m.created_at),
       encode(extensions.digest(lower(m.invited_email), 'sha256'), 'hex')
  from public.company_members m
 where m.status = 'invited' and m.user_id is null and m.invite_token_hash is not null
on conflict do nothing;
-- ==== END BACKFILL T10-TOKENS ====
  return next is((tests.t10_anon(v_new) ->> 'state') || ' ' || (tests.t10_anon(r2 ->> 'tok') ->> 'state') || ' ' || (tests.t10_anon(r3 ->> 'tok') ->> 'state'),
                 'open replaced accepted', 'the block at the end of the release: the new link works, the old one says there is a newer, the used one that it was used');
  return next is((select count(*)::int from public.company_members x where x.status = 'invited' and x.user_id is null and x.invite_token_hash is not null
                     and not exists (select 1 from private.member_invite_tokens t where t.token_hash = x.invite_token_hash)), 0, '... and no open link is without its record');
end $$;

-- ------------------------------------------------------------------ 10 one person's limit, over all his companies
create or replace function tests.test_t10_10_quota()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1010'); r2 jsonb := tests.t10_new('t1010b'); c uuid := (r ->> 'c')::uuid; c2 uuid; o uuid := (r ->> 'o')::uuid; m uuid := (r ->> 'm')::uuid;
  v_detail text; i int; v_new text := 'select public.member_invite(%L, ''x%s.t1010@x.test'', ''accountant'', null)';
begin
  -- his second company
  c2 := (r2 ->> 'c')::uuid;
  update public.company_members set user_id = o where company_id = c2 and user_id = (r2 ->> 'o')::uuid;
  -- 29 links an hour ago almost, with the one of t10_new: 30
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, email_hash, issued_at, result, closed_at)
  select md5(g::text) || md5('a' || g), c, m, o, repeat('0', 64), now() - interval '59 minutes', 'replaced', now() from generate_series(1, 28) g;
  perform tests.set_claims(o);
  return next is(tests.t10_err(format(v_new, c2, 1)), null, 'the 30th link of the hour, in another company of his: made');
  return next is(tests.t10_err(format(v_new, c2, 2)), 'RATE_LIMITED', 'the 31st is refused, though each company is far from its own limit');
  return next is(tests.t10_err(format('select public.member_invite_reissue(%L, %L)', c, m)), 'RATE_LIMITED', '... a new link for an old invitation too');
  begin
    perform public.member_invite(c2, 'x3.t1010@x.test', 'accountant', null);
  exception when others then get stacked diagnostics v_detail = pg_exception_detail; end;
  return next is(v_detail::jsonb, '{"reason": "invites_hour", "max": 30}'::jsonb, '... with its own reason');
  perform tests.as_postgres();
  return next is(tests.t10_result(r ->> 'tok'), 'open:false', 'the link he has still works');
  update private.member_invite_tokens set issued_at = now() - interval '61 minutes' where issued_by = o;
  perform tests.set_claims(o);
  return next is(tests.t10_err(format(v_new, c2, 4)), null, 'an hour later he goes on');
  perform tests.as_postgres();
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, email_hash, issued_at, result, closed_at)
  select md5(g::text) || md5('b' || g), c, m, o, repeat('0', 64), now() - interval '20 hours', 'replaced', now() from generate_series(1, 69) g;
  perform tests.set_claims(o);
  v_detail := null;
  begin
    perform public.member_invite(c2, 'x5.t1010@x.test', 'accountant', null);
  exception when others then get stacked diagnostics v_detail = pg_exception_detail; end;
  return next is(v_detail::jsonb, '{"reason": "invites_day", "max": 100}'::jsonb, '100 a day');
  perform tests.as_postgres();
end $$;

-- a statement as Supabase Auth itself writes it
create or replace function tests.t10_auth(p_sql text)
returns text language plpgsql as $$
declare v text;
begin
  -- where this session may take the role (a stack whose postgres is its member). On Supabase's own image it may not: there the statement runs as postgres here, and
  -- e2e/invite.spec.ts drives the same two triggers through Supabase Auth itself, whose connection IS that role.
  begin
    perform set_config('role', 'supabase_auth_admin', true);
  exception when insufficient_privilege then null; end;
  begin
    execute p_sql;
  exception when others then v := sqlerrm; end;
  perform set_config('role', 'postgres', true);
  return v;
end $$;

-- ------------------------------------------------------------------ 11 the caller's own invitations, and joining from there
create or replace function tests.test_t10_11_own_invitations()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1011'); c uuid := (r ->> 'c')::uuid; m uuid := (r ->> 'm')::uuid; v_other uuid := tests.t10_user('other.t1011@x.test'); v_inv uuid; v jsonb; r2 jsonb;
  v_join text := format('select public.member_accept_invitation(%L)', r ->> 'm');
begin
  v_inv := tests.create_user('New.T1011@x.test');
  delete from public.profiles where user_id = v_inv;
  update auth.users set raw_user_meta_data = '{"full_name": "سارة"}' where id = v_inv;
  perform tests.set_claims(v_inv);
  return next is(public.my_invitations() -> 'invitations', '[]'::jsonb, 'an e-mail that is not confirmed hears of no invitation');
  return next is(tests.t10_err(v_join), 'NOT_FOUND', '... and joins nothing');
  perform tests.as_postgres();
  update auth.users set email_confirmed_at = now() where id = v_inv;
  perform tests.as_user(v_inv);
  v := public.my_invitations();
  perform tests.as_postgres();
  return next is((v -> 'invitations' -> 0) - 'expires_at', jsonb_build_object('member_id', m, 'company_name', 'شركة t1011', 'role', 'cashier', 'invited_email', r ->> 'email',
                 'inviter_name', 'المالك t1011', 'inviter_email', 'o.t1011@x.test', 'proved', false), 'confirmed: the company, the role, who invited');
  return next is(v - 'invitations', '{"name": null, "has_password": false, "password_fresh": false, "password_dropped": true}'::jsonb, '... and of his own account: no password yet');
  return next ok(v::text not like '%' || (r ->> 'tok') || '%' and v::text not like '%token%' and not (v -> 'invitations' -> 0) ? 'company_id', 'no token, no company id');
  -- nobody else
  perform tests.set_claims(v_other);
  return next is(public.my_invitations() -> 'invitations', '[]'::jsonb, 'another account hears nothing');
  return next is(tests.t10_err(v_join), 'NOT_FOUND', '... and cannot join by the id');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(tests.t10_err(v_join), 'NOT_FOUND', 'nor the inviter, who knows the id');
  perform tests.set_claims(null);
  return next is(tests.t10_err('select public.my_invitations()') || tests.t10_err(v_join), 'NOT_AUTHENTICATEDNOT_AUTHENTICATED', 'nor a visitor');
  return next ok(not has_function_privilege('anon', 'public.my_invitations()', 'execute') and not has_function_privilege('anon', 'public.member_accept_invitation(uuid)', 'execute'),
                 '... who has no grant');
  perform tests.as_postgres();
  -- past its end
  update public.company_members set invite_expires_at = now() - interval '1 second' where id = m;
  perform tests.set_claims(v_inv);
  return next is((public.my_invitations() -> 'invitations')::text || tests.t10_err(v_join), '[]NOT_FOUND', 'past its end: neither shown nor joined');
  perform tests.as_postgres();
  update public.company_members set invite_expires_at = now() + interval '1 day' where id = m;
  -- two-step on, first step only
  insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at) values (gen_random_uuid(), v_inv, 'totp', 'verified', now(), now());
  perform tests.set_claims(v_inv);
  return next is(tests.t10_err('select public.my_invitations()') || tests.t10_err(v_join), 'MFA_REQUIREDMFA_REQUIRED', 'two-step on: not before the second step');
  perform tests.as_postgres();
  delete from auth.mfa_factors where user_id = v_inv;
  -- H1: an OLD account of the address (the mailbox passed to somebody else) is not a proof: password, a code from before the link, a session that says nothing
  perform tests.t10_code(v_inv, null);
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:mailbox/unproved', 'signed in by the password alone: not joined');
  return next is(public.my_invitations() #> '{invitations,0,proved}', 'false'::jsonb, '... and the offer says that a code is needed');
  perform tests.t10_code(v_inv, '2 seconds');
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:mailbox/unproved', 'a code from before the link was issued: not joined');
  perform tests.t10_code(v_inv, '0');
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb - 'amr')::text, true);
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:mailbox/unproved', 'a session that does not say how it was opened: not joined');
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb || '{"amr": ["otp", {"method": "otp"}, {"method": "otp", "timestamp": "9999999999"}]}')::text, true);
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:mailbox/unproved', '... nor one that says it in another shape');
  -- a new link: the code of the one before is old
  perform tests.as_postgres();
  update private.member_invite_tokens set issued_at = now() + interval '5 seconds' where member_id = m and result = 'open';
  perform tests.t10_code(v_inv, '0');
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:mailbox/unproved', 'a link issued after his code asks for a new one');
  perform tests.as_postgres();
  update private.member_invite_tokens set issued_at = now() where member_id = m and result = 'open';
  -- one hour
  update private.member_invite_tokens set issued_at = now() - interval '2 days' where member_id = m and result = 'open';
  perform tests.t10_code(v_inv, '61 minutes');
  update private.member_invite_tokens set issued_at = now() - interval '2 days' where member_id = m and result = 'open';
  insert into private.account_password_set (user_id, set_at) values (v_inv, clock_timestamp());
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:mailbox/unproved', 'a code after the link, but typed more than an hour ago: a new one');
  return next is(public.my_invitations() #> '{invitations,0,proved}', 'false'::jsonb, '... and the page hears so');
  perform tests.t10_code(v_inv, '59 minutes');
  return next is(public.my_invitations() #> '{invitations,0,proved}', 'true'::jsonb, 'within the hour: proved');
  -- a password set after that proof
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:password/unchanged', 'the password of before the code: not joined');
  insert into private.account_password_set (user_id, set_at) values (v_inv, now() - interval '1 millisecond');
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:password/unchanged', 'one set just before the session began: not joined');
  -- the only session
  insert into auth.sessions (id, user_id, created_at, updated_at) values (gen_random_uuid(), v_inv, now(), now());
  update auth.users set encrypted_password = '$2a$10$a new one' where id = v_inv;
  perform tests.t10_auth(format('update auth.users set email_change = %L, email_change_token_new = %L where id = %L', 'mine.t1011@x.test', 'tok', v_inv));
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:password/unchanged', 'an e-mail change asked for after the new password, by whom nobody knows: a password again');
  perform tests.t10_auth(format('update auth.users set encrypted_password = %L where id = %L', '$2a$10$another', v_inv));
  return next is(public.my_invitations() -> 'password_fresh', 'true'::jsonb, 'a new password, written by the trigger alone, and the e-mail change over with it');
  return next is(tests.t10_err(v_join), 'VALIDATION_FAILED:session/others', 'another session of the account is alive: not joined');
  delete from auth.sessions where user_id = v_inv and id::text <> auth.jwt() ->> 'session_id';
  perform set_config('t10.claims', current_setting('request.jwt.claims'), true);
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb || jsonb_build_object('session_id', gen_random_uuid()))::text, true);
  return next is(tests.t10_err(v_join), 'NOT_AUTHENTICATED', 'a session that was closed: not joined');
  perform set_config('request.jwt.claims', (current_setting('request.jwt.claims')::jsonb - 'session_id')::text, true);
  return next is(tests.t10_err(v_join), 'NOT_AUTHENTICATED', '... nor one that has no name');
  perform set_config('request.jwt.claims', current_setting('t10.claims'), true);
  return next is(public.my_invitations() #> '{invitations,0,proved}', 'true'::jsonb, 'a code after the link: proved');
  return next is(public.member_accept_invitation(m), jsonb_build_object('company_id', c, 'member_id', m, 'branch_id', r ->> 'b1'), 'he joins without the link, and is told his one branch');
  return next is((public.my_invitations() -> 'invitations')::text || tests.t10_err(v_join), '[]NOT_FOUND', 'once');
  perform tests.as_postgres();
  return next is(tests.t10_result(r ->> 'tok'), 'accepted:true', 'the link is recorded as used');
  return next ok((select status = 'active' and accepted_at is not null and invite_token_hash is null from public.company_members where id = m)
             and (select full_name from public.profiles where user_id = v_inv) = 'سارة', 'active, with the time, and his name');
  perform tests.set_claims(v_inv);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_FOUND', 'the link accepts nothing afterwards');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 12 the two triggers on auth.users, as Supabase Auth itself writes (supabase_auth_admin)
create or replace function tests.test_t10_12_auth_triggers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1012'); v_planted uuid := tests.create_user('New.T1012@x.test'); v_free uuid := tests.create_user('free.t1012@x.test'); v_thief uuid := tests.t10_user('thief.t1012@x.test');
begin
  return next is((select string_agg(t.tgname, ' ' order by t.tgname collate "C") from pg_trigger t where t.tgrelid = 'auth.users'::regclass and t.tgname like 'mz\_%'),
                 'mz_invited_email_change mz_invited_password_unproved mz_joined_address_stays mz_metadata_limit mz_password_ends_email_change mz_password_of_live_session mz_password_set', 'the triggers of this release on auth.users, all of them');
  update auth.users set encrypted_password = 'planted' where id in (v_planted, v_free);
  return next is((select string_agg(p.proname || ':' || p.prosecdef::text, ' ' order by p.proname) from pg_trigger t join pg_proc p on p.oid = t.tgfoid
                   where t.tgrelid = 'auth.users'::regclass and t.tgname in ('mz_invited_password_unproved', 'mz_invited_email_change')),
                 'invited_email_change:true invited_password_unproved:true', 'both read the invitations with their owner''s rights: the auth role has none on them');
  return next is(tests.t10_auth(format('update auth.users set email_confirmed_at = now() where id = %L', v_planted)), null, 'Supabase Auth confirms the invited address');
  return next is((select encrypted_password from auth.users where id = v_planted), null, '... and the password somebody typed before the mailbox was proved is gone');
  return next is(tests.t10_auth(format('update auth.users set email_confirmed_at = now() where id = %L', v_free)), null, 'an address nobody invited is confirmed');
  return next is((select encrypted_password from auth.users where id = v_free), 'planted', '... and keeps its password, as ever');
  perform tests.t10_auth(format('update auth.users set encrypted_password = %L where id = %L', 'his own', v_planted));
  perform tests.t10_auth(format('update auth.users set email_confirmed_at = now() + interval %L where id = %L', '1 second', v_planted));
  return next is((select encrypted_password from auth.users where id = v_planted), 'his own', 'the password he chooses afterwards stays');
  -- an e-mail moved onto the invited address
  delete from auth.users where id = v_planted;
  return next is(tests.t10_auth(format('update auth.users set email = %L where id = %L', 'NEW.t1012@x.test', v_thief)), 'EMAIL_HAS_INVITATION', 'nobody moves his account onto an invited address');
  return next is((select email::text from auth.users where id = v_thief), 'thief.t1012@x.test', '... it stays where it was');
  return next is(tests.t10_auth(format('update auth.users set email = %L where id = %L', 'elsewhere.t1012@x.test', v_thief)), null, 'an address nobody invited is free to take');
  update public.company_members set invite_expires_at = now() - interval '1 second' where id = (r ->> 'm')::uuid;
  -- planted while invited, confirmed after the seven days, invited again later: the password must be gone by then
  v_planted := tests.create_user('New.T1012@x.test');
  update auth.users set encrypted_password = 'planted' where id = v_planted;
  perform tests.t10_auth(format('update auth.users set email_confirmed_at = now() where id = %L', v_planted));
  return next is((select encrypted_password from auth.users where id = v_planted), null, 'an invitation past its end drops an unproved password too');
  delete from auth.users where id = v_planted;
  return next is(tests.t10_auth(format('update auth.users set email = %L where id = %L', 'new.t1012@x.test', v_thief)), null, '... but keeps nobody from the address');
  delete from auth.users where id = v_thief;
  perform tests.set_claims((r ->> 'o')::uuid);
  perform public.member_invite_cancel((r ->> 'c')::uuid, (r ->> 'm')::uuid);
  perform tests.as_postgres();
  v_planted := tests.create_user('New.T1012@x.test');
  update auth.users set encrypted_password = 'his own' where id = v_planted;
  perform tests.t10_auth(format('update auth.users set email_confirmed_at = now() where id = %L', v_planted));
  return next is((select encrypted_password from auth.users where id = v_planted), 'his own', 'a cancelled one is no invitation: his password stays');
  -- the time of a password, and what it ends
  update auth.users set encrypted_password = '$2a$10$old' where id = v_planted;
  delete from private.account_password_set where user_id = v_planted;
  perform tests.t10_auth(format('update auth.users set last_sign_in_at = now(), encrypted_password = encrypted_password where id = %L', v_planted));
  return next ok(not exists (select 1 from private.account_password_set where user_id = v_planted), 'a write that leaves the password as it was is no new password');
  perform tests.t10_auth(format('update auth.users set email_change = %L, email_change_token_new = %L where id = %L', 'other.t1012@x.test', 'a', v_planted));
  return next is((select email_change from auth.users where id = v_planted), 'other.t1012@x.test', 'an e-mail change waits');
  return next is(tests.t10_auth(format('update auth.users set encrypted_password = %L where id = %L', '$2a$10$newer', v_planted)), null, 'Supabase Auth sets a new password');
  return next ok((select set_at > now() from private.account_password_set where user_id = v_planted), '... its time is written');
  return next is((select email_change || email_change_token_new from auth.users where id = v_planted), '', '... and the e-mail change is over');
  -- the same password stored anew: wrapped by Auth's own database encryption at a sign-in, or unwrapped
  delete from private.account_password_set where user_id = v_planted;
  perform tests.t10_auth(format('update auth.users set encrypted_password = %L where id = %L', h, v_planted))
     from unnest(array['{"key_id":"k","alg":"aes-gcm-hkdf","data":"x"}', '{"key_id":"k2","alg":"aes-gcm-hkdf","data":"y"}', '$2a$10$newer']) h;
  return next ok(not exists (select 1 from private.account_password_set where user_id = v_planted), 'a password stored anew is no new password');
  perform tests.t10_auth(format('update auth.users set encrypted_password = null where id = %L', v_planted));
  perform tests.t10_auth(format('update auth.users set encrypted_password = %L where id = %L', '$2a$10$first', v_planted));
  return next ok(exists (select 1 from private.account_password_set where user_id = v_planted), 'a first one is');
  return next is((select string_agg(attname, ',' order by attnum) from pg_attribute where attrelid = 'private.account_password_set'::regclass and attnum > 0), 'user_id,set_at', 'the account and the time: nothing of the password');
  return next ok(not has_table_privilege('authenticated', 'private.account_password_set', 'select') and not has_table_privilege('anon', 'private.account_password_set', 'select'), '... which no API role reads');
end $$;

-- ------------------------------------------------------------------ 13 one address's e-mails, from everybody together
/** a link issued and its e-mail claimed, sent and marked, as the app does it: {v: the answer of the issuing function, s: the answer to the claim} */
create or replace function tests.t10_mailed(p_owner uuid, p_company uuid, p_member uuid, p_email text)
returns jsonb language plpgsql as $$
declare v jsonb; s jsonb;
begin
  perform tests.set_claims(p_owner);
  v := case when p_member is null then public.member_invite(p_company, p_email, 'accountant', null) else public.member_invite_reissue(p_company, p_member) end;
  s := public.member_invite_mail_mark(p_company, (v ->> 'member_id')::uuid, (v ->> 'expires_at')::timestamptz);
  if (s ->> 'send')::boolean then perform public.member_invite_mail_mark(p_company, (v ->> 'member_id')::uuid, (v ->> 'expires_at')::timestamptz, true); end if;
  perform tests.as_postgres();
  return jsonb_build_object('v', v, 's', s);
end $$;
create or replace function tests.test_t10_13_recipient_cap()
returns setof text language plpgsql as $$
declare
  s1 jsonb := tests.t10_new('t1013'); s2 jsonb := tests.t10_new('t1013b'); s3 jsonb := tests.t10_new('t1013c'); s4 jsonb := tests.t10_new('t1013d'); v jsonb; v_to text := 'target.t1013@x.test'; i int; m uuid; v_row jsonb;
  v_hash text := encode(extensions.digest('target.t1013@x.test', 'sha256'), 'hex'); v_hash2 text := encode(extensions.digest('churn.t1013@x.test', 'sha256'), 'hex'); v_sends int := 0;
begin
  -- a stranger's five links with their e-mails: his own sixth is not e-mailed, the employer's first is
  v := tests.t10_mailed((s1 ->> 'o')::uuid, (s1 ->> 'c')::uuid, null, v_to); m := (v #>> '{v,member_id}')::uuid;
  for i in 1..4 loop v := tests.t10_mailed((s1 ->> 'o')::uuid, (s1 ->> 'c')::uuid, m, v_to); end loop;
  return next ok((v #>> '{s,send}')::boolean and (select count(*) = 5 from private.member_invite_tokens where email_hash = v_hash and mail_at is not null), 'five e-mails of one inviter to one address go');
  perform tests.set_claims((s1 ->> 'o')::uuid);
  select x into v_row from jsonb_array_elements(public.member_invites((s1 ->> 'c')::uuid) -> 'invites') x where x ->> 'invited_email' = v_to;
  return next is((v_row ->> 'email_status') || (v_row ->> 'email_capped'), 'senttrue', 'the last one went, and the list says that a new one will not');
  return next is(tests.t10_err(format('select public.member_invite_reissue(%L, %L)', s1 ->> 'c', m)), 'RATE_LIMITED', 'the sixth: refused, for the link he has works');
  return next is(tests.t10_anon(v #>> '{v,invite_token}') ->> 'state', 'open', '... and is not killed for nothing');
  v := tests.t10_mailed((s2 ->> 'o')::uuid, (s2 ->> 'c')::uuid, null, upper(v_to));
  return next ok((v #>> '{s,send}')::boolean, 'another inviter''s first e-mail goes all the same: of the stranger''s only two count against him');
  -- cancelling, before or after the outcome, gives nothing back
  for i in 1..8 loop
    perform tests.set_claims((s4 ->> 'o')::uuid);
    v := public.member_invite((s4 ->> 'c')::uuid, 'churn.t1013@x.test', 'accountant', null);
    v_row := public.member_invite_mail_mark((s4 ->> 'c')::uuid, (v ->> 'member_id')::uuid, (v ->> 'expires_at')::timestamptz);
    v_sends := v_sends + (v_row ->> 'send')::boolean::int;
    if i % 2 = 0 and (v_row ->> 'send')::boolean then perform public.member_invite_mail_mark((s4 ->> 'c')::uuid, (v ->> 'member_id')::uuid, (v ->> 'expires_at')::timestamptz, false); end if;
    perform public.member_invite_cancel((s4 ->> 'c')::uuid, (v ->> 'member_id')::uuid);
  end loop;
  return next is(v_sends, 5, 'invited and cancelled eight times, some said to have failed: five e-mails and no more');
  return next is(v_row - 'member_id', '{"send": false, "capped": true}'::jsonb, '... the eighth is told why');
  -- links alone are not e-mails
  perform tests.set_claims((s3 ->> 'o')::uuid);
  v := public.member_invite((s3 ->> 'c')::uuid, v_to, 'accountant', null);
  for i in 1..6 loop v := public.member_invite_reissue((s3 ->> 'c')::uuid, (v ->> 'member_id')::uuid); end loop;
  return next ok(not private.invite_mail_capped(v_hash, (s3 ->> 'o')::uuid), 'links that were never mailed are not counted');
  -- the cap for him: his own 5, or 2 + 2 of others and his own 1
  perform tests.as_postgres();
  update private.member_invite_tokens set mail_at = now() where token_hash = encode(extensions.digest(v ->> 'invite_token', 'sha256'), 'hex');
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, email_hash, result, closed_at, mail_at)
  values (repeat('d', 64), (s2 ->> 'c')::uuid, gen_random_uuid(), (s2 ->> 'o')::uuid, v_hash, 'replaced', now(), now());
  return next ok(private.invite_mail_capped(v_hash, (s3 ->> 'o')::uuid), 'two of each of two others and one of his own: five');
  -- an invitation past its end: there is no working link to keep, so a new one is made, without its e-mail
  update public.company_members set invite_expires_at = now() - interval '1 second' where id = (v ->> 'member_id')::uuid;
  v := tests.t10_mailed((s3 ->> 'o')::uuid, (s3 ->> 'c')::uuid, (v ->> 'member_id')::uuid, v_to);
  return next is((v -> 's') - 'member_id', '{"send": false, "capped": true}'::jsonb, 'expired: a new link, and its e-mail does not go');
  return next is(tests.t10_anon(v #>> '{v,invite_token}') ->> 'state', 'open', '... and it works');
  update private.member_invite_tokens set mail_at = now() - interval '25 hours' where email_hash in (v_hash, v_hash2);
  return next ok(not private.invite_mail_capped(v_hash, (s1 ->> 'o')::uuid), 'a day later they go again');
  return next ok(not exists (select 1 from private.member_invite_tokens t where t::text ilike '%t1013%'), 'the record holds no address');
end $$;

-- ------------------------------------------------------------------ 15 what a request to Supabase Auth begun before the join may still write after it
/** a statement of Supabase Auth to its end: what waits for the end of the transaction is looked at here */
create or replace function tests.t10_auth_done(p_sql text)
returns text language plpgsql as $$
declare v text;
begin
  begin
    v := tests.t10_auth(p_sql);
    set constraints all immediate;
    set constraints all deferred;
    return v;
  exception when others then return sqlerrm; end;
end $$;
create or replace function tests.test_t10_15_late_writes()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1015'); v_inv uuid := tests.t10_user('new.t1015@x.test'); v_other uuid := tests.t10_user('other.t1015@x.test'); v_live uuid;
  v_pw text := 'update auth.users set encrypted_password = %L where id = %L';
begin
  perform tests.set_claims_code(v_inv);
  v_live := (auth.jwt() ->> 'session_id')::uuid;
  perform public.member_accept_invite(r ->> 'tok');
  perform tests.as_postgres();
  return next is(tests.t10_auth_done(format(v_pw, '$2a$10$his next', v_inv)), null, 'the member''s own next password, his session alive: set');
  -- as Supabase Auth does it for a session that is gone: the password, then every session but that one
  return next is(tests.t10_auth_done(format('with s as (delete from auth.sessions where user_id = %2$L) update auth.users set encrypted_password = %1$L where id = %2$L', '$2a$10$former', v_inv)), 'SESSION_CLOSED', 'a password that leaves him no session came from a closed one: refused');
  return next is((select encrypted_password from auth.users where id = v_inv) || (select count(*) from auth.sessions where user_id = v_inv), '$2a$10$his next1', '... and nothing of it stays: his password, his session');
  return next is(tests.t10_auth_done(format('with s as (delete from auth.sessions where user_id = %1$L) update auth.users set encrypted_password = %2$L where id = %1$L', v_inv, '')), 'SESSION_CLOSED', '... an empty one too');
  -- the address
  return next is(tests.t10_auth_done(format('update auth.users set email_change = %L, email_change_token_new = %L where id = %L', 'mine.t1015@x.test', 'a', v_inv)), 'JUST_JOINED', 'a wish to change the e-mail: refused');
  return next is(tests.t10_auth_done(format('update auth.users set email = %L where id = %L', 'mine.t1015@x.test', v_inv)), 'JUST_JOINED', '... the change itself too');
  return next is(tests.t10_auth_done(format('update auth.users set phone = %L where id = %L', '249900000000', v_inv)), 'JUST_JOINED', '... and a phone');
  return next is(tests.t10_auth_done(format('update auth.users set last_sign_in_at = now(), raw_user_meta_data = %L where id = %L', '{"full_name": "x"}', v_inv)), null, 'the rest of an account is written as ever');
  -- others, and later
  delete from auth.sessions where user_id = v_other;
  return next is(tests.t10_auth_done(format(v_pw, '$2a$10$dashboard', v_other)) || tests.t10_auth_done(format('update auth.users set email_change = %L where id = %L', 'else.t1015@x.test', v_other)), null, 'an account that did not just join is not asked');
  update public.company_members set accepted_at = now() - interval '16 minutes' where user_id = v_inv;
  return next is(tests.t10_auth_done(format('update auth.users set email_change = %L where id = %L', 'mine.t1015@x.test', v_inv)), null, 'nor is he a quarter of an hour later');
  delete from auth.sessions where id = v_live;
  return next is(tests.t10_auth_done(format(v_pw, '$2a$10$dashboard', v_inv)), null, '... for a password set from the dashboard either');
end $$;

-- ------------------------------------------------------------------ 16 what somebody left behind on the account before the join
create or replace function tests.test_t10_16_left_behind()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1016'); v_inv uuid := tests.t10_user('new.t1016@x.test'); v_other uuid := tests.t10_user('other.t1016@x.test');
  v_limit text := pg_get_functiondef('private.metadata_limit()'::regprocedure); v_long text := jsonb_build_object('x', repeat('a', 8000))::text; v_meta text := 'update auth.users set raw_user_meta_data = %L where id = %L';
  v_factor text := 'insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at) values (gen_random_uuid(), %L, %L, ''totp'', ''unverified'', now(), now())';
  v_new text := 'insert into auth.users (id, instance_id, aud, role, email, raw_user_meta_data) values (gen_random_uuid(), ''00000000-0000-0000-0000-000000000000'', ''authenticated'', ''authenticated'', %L, %L)';
begin
  -- a sign-in begun from an e-mail and not finished (Supabase Auth's PKCE code)
  insert into auth.flow_state (id, user_id, auth_code, code_challenge_method, code_challenge, provider_type, authentication_method, created_at)
  select gen_random_uuid(), u, 'c' || u, 's256', 'x', 'recovery', 'recovery', now() from unnest(array[v_inv, v_other]) u;
  perform tests.t10_auth(format('update auth.users set last_sign_in_at = now() where id = %L', v_inv));
  return next is((select count(*)::int from auth.flow_state where user_id = v_inv), 1, 'it lives until the password changes');
  perform tests.t10_auth(format('update auth.users set encrypted_password = null where id = %L', v_inv));
  return next is(tests.t10_auth(format('update auth.users set encrypted_password = %L where id = %L', '$2a$10$his', v_inv)), null, 'a new password, as Supabase Auth writes it');
  return next is((select string_agg(user_id::text, ' ') from auth.flow_state where user_id in (v_inv, v_other)), v_other::text, '... ends what was begun for this account, and for no other');
  -- words on the account
  return next is(tests.t10_auth(format(v_meta, v_long, v_inv)), 'METADATA_TOO_LONG', '8 KB of words: refused');
  return next is(array(select tests.t10_auth(format(v_meta, jsonb_build_object('x', repeat(ch, 250)), v_inv)) from unnest(array['😀', 'س', '<', '&', U&'\2028', U&'\0001']) with ordinality u(ch, n) order by n), array[null, null] || array_fill('METADATA_TOO_LONG'::text, array[4]),
                 'counted as a token carries them: a sign that takes six there is six');
  return next is(tests.t10_auth(format(v_meta, jsonb_build_object('x', repeat('😀', 260)), v_inv)), 'METADATA_TOO_LONG', '... and in bytes, not in letters');
  return next is(tests.t10_auth(format(v_meta, jsonb_build_object('full_name', repeat('س', 120), 'mz_password_pending', null, 'email', 'new.t1016@x.test', 'email_verified', true, 'phone_verified', false, 'sub', v_inv), v_inv)), null,
                 'what the app and Supabase Auth write themselves, the longest name included: written');
  -- a row a stranger filled to the brim, every room of it, still takes what the invited person's page and Supabase Auth write
  return next is(tests.t10_auth(format(v_new, 'over.t1016@x.test', jsonb_build_object('x', repeat('a', 1016)))), 'METADATA_TOO_LONG', 'one byte over the room of the rest: refused');
  return next is(tests.t10_auth(format(v_new, 'over.t1016@x.test', jsonb_build_object('full_name', repeat('a', 511)))), 'METADATA_TOO_LONG', '... over the room of the name too');
  return next is(tests.t10_auth(format(v_new, 'over.t1016@x.test', '{"email_verified": "a"}')), 'METADATA_TOO_LONG', '... and a mark is yes, no or nothing');
  return next is(tests.t10_auth(format(v_new, 'brim.t1016@x.test', jsonb_build_object('x', repeat('a', 1015), 'full_name', repeat('a', 510), 'mz_password_pending', true))), null, 'filled to the limit: made');
  return next is((select private.metadata_size(raw_user_meta_data - array['full_name', 'mz_password_pending']) || ' ' || private.metadata_size(raw_user_meta_data -> 'full_name') from auth.users where email = 'brim.t1016@x.test'), '1024 512', '... to the byte');
  return next is(tests.t10_auth('update auth.users set raw_user_meta_data = raw_user_meta_data || ''{"email_verified": true, "phone_verified": false}'' where email = ''brim.t1016@x.test'''), null, 'the code confirms it');
  return next is(tests.t10_auth(format('update auth.users set encrypted_password = %L, raw_user_meta_data = raw_user_meta_data || %L where email = %L', '$2a$10$his', jsonb_build_object('full_name', repeat('س', 120), 'mz_password_pending', null), 'brim.t1016@x.test')), null, 'the longest name of the page and the password: set');
  return next is(tests.t10_auth(format(v_new, 'heavy.t1016@x.test', v_long)), 'METADATA_TOO_LONG', 'a sign-up that brings them: refused');
  return next is(tests.t10_auth(format(v_new, 'light.t1016@x.test', '{"full_name": "x"}')), null, 'an ordinary one: made');
  -- an account that was long before the rule (the rule is off for one statement: its function lets everything pass)
  create or replace function private.metadata_limit() returns trigger language plpgsql set search_path = '' as $f$ begin return new; end $f$;
  update auth.users set raw_user_meta_data = v_long::jsonb where id = v_other;
  execute v_limit;
  return next is(tests.t10_auth(format('update auth.users set raw_user_meta_data = raw_user_meta_data || %L where id = %L', '{"y": 1}', v_other)), 'METADATA_TOO_LONG', 'one that was long before: not longer');
  return next is(tests.t10_auth(format('update auth.users set raw_user_meta_data = %L where id = %L', '{}', v_other)), null, '... and may be emptied');
  -- the name of a second step
  return next is((select string_agg(t.tgname, ' ') from pg_trigger t where t.tgrelid = 'auth.mfa_factors'::regclass and t.tgname like 'mz\_%'), 'mz_factor_name_limit', 'the one trigger of this release on auth.mfa_factors');
  return next is(tests.t10_auth(format(v_factor, v_inv, repeat('a', 8000))), 'FACTOR_NAME_TOO_LONG', 'a second step with a name of 8,000 letters: refused');
  return next is(tests.t10_auth(format(v_factor, v_inv, repeat('😀', 25))), 'FACTOR_NAME_TOO_LONG', '... counted in bytes');
  return next is(tests.t10_auth(format(v_factor, v_inv, repeat(U&'\0001', 17))), 'FACTOR_NAME_TOO_LONG', '... and as the cookie writes them: a control character is six');
  return next is(tests.t10_auth(format(v_factor, v_inv, 'Mizan 1798143954744')), null, 'one with the app''s own name: begun');
  return next is(tests.t10_auth(format('update auth.mfa_factors set friendly_name = %L where user_id = %L', repeat('a', 99), v_inv)), 'FACTOR_NAME_TOO_LONG', '... and not renamed to a long one');
  return next is((select string_agg(coalesce(tests.t10_auth(format(v_factor, v_inv, 'n' || n)), 'made'), ' ' order by n) from generate_series(2, 11) n), repeat('made ', 9) || 'TOO_MANY_FACTORS', 'ten steps to an account, and no more');
  return next is(tests.t10_auth(format(v_factor, v_other, 'n')), null, '... each account by itself');
  return next is(tests.t10_auth(format('update auth.mfa_factors set updated_at = now() where user_id = %L', v_inv)), null, 'the rest of it is written as ever');
  perform tests.set_claims_code(v_inv);
  return next is(public.member_accept_invite(r ->> 'tok') ->> 'company_id', r ->> 'c', 'the join after a refused write');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 14 a session that was signed out, in a company just joined
create or replace function tests.test_t10_14_ended_session()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1014'); v_inv uuid := tests.t10_user('new.t1014@x.test'); v_live uuid; v_gone uuid := gen_random_uuid(); o uuid := (r ->> 'o')::uuid; v_sid uuid; v_seen text[] := '{}';
begin
  perform tests.set_claims_code(v_inv);
  v_live := (auth.jwt() ->> 'session_id')::uuid;
  perform public.member_accept_invite(r ->> 'tok');
  perform set_config('request.method', 'GET', true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_inv, 'role', 'authenticated', 'session_id', v_live)::text, true);
  return next lives_ok('select private.check_request()', 'the session that joined works');
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_inv, 'role', 'authenticated', 'session_id', v_gone)::text, true);
  return next throws_ok('select private.check_request()', 'PT401', 'NOT_AUTHENTICATED', 'one that was signed out is refused at once, on a reading too, though its token has not run out');
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_inv, 'role', 'authenticated', 'session_id', 'x')::text, true);
  return next throws_ok('select private.check_request()', 'PT401', 'NOT_AUTHENTICATED', '... and one that is no session');
  perform set_config('request.jwt.claims', jsonb_build_object('sub', o, 'role', 'authenticated', 'session_id', v_gone)::text, true);
  return next lives_ok('select private.check_request()', 'an account that did not just join is not asked');
  -- files: Storage does not run the hook, so its table asks the same question
  insert into storage.buckets (id, name) values ('t1014', 't1014');
  execute 'create policy t1014_all on storage.objects for all to authenticated using (bucket_id = ''t1014'') with check (bucket_id = ''t1014'')';
  insert into storage.objects (bucket_id, name) values ('t1014', 'a.png');
  foreach v_sid in array array[v_live, v_gone] loop
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_inv, 'role', 'authenticated', 'session_id', v_sid)::text, true);
    perform set_config('role', 'authenticated', true);
    v_seen := v_seen || (select count(*)::text from storage.objects where bucket_id = 't1014');
    v_seen := v_seen || coalesce(tests.t10_err(format('insert into storage.objects (bucket_id, name) values (%L, %L)', 't1014', v_sid)), 'wrote');
    perform tests.as_postgres();
  end loop;
  return next is(v_seen, array['1', 'wrote', '0', 'new row violates row-level security policy "live_session" for table "objects"'], 'a file: the live session reads and writes, the closed one does neither');
  return next is((select string_agg(policyname || ':' || permissive || ':' || cmd, ' ' order by policyname collate "C") from pg_policies where schemaname = 'storage' and tablename = 'objects' and permissive = 'RESTRICTIVE'),
                 'live_session:RESTRICTIVE:ALL mfa_aal2:RESTRICTIVE:ALL', 'the two questions every file answers');
  update public.company_members set accepted_at = now() - interval '8 days' where user_id = v_inv;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_inv, 'role', 'authenticated', 'session_id', v_gone)::text, true);
  return next lives_ok('select private.check_request()', 'nor a week later: such a token has run out');
  perform set_config('request.method', '', true);
end $$;

-- ------------------------------------------------------------------ 09 what a visitor may call
create or replace function tests.test_t10_09_anon_list()
returns setof text language plpgsql as $$
begin
  return next is(
    (select string_agg(n.nspname || '.' || p.proname, ', ' order by n.nspname collate "C", p.proname collate "C")
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('public', 'private', 'audit') and has_function_privilege('anon', p.oid, 'execute')
        and p.prorettype <> 'pg_catalog.event_trigger'::regtype
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')),
    'private.check_request, public.member_invite_preview, public.public_document_view',
    'anon executes the request hook, the share link and the invitation preview; nothing else');
end $$;
