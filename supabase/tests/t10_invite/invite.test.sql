-- T010 (migrations 20270124000001 to 20270124000007): the invitation from the link to inside the company. The preview for every state and every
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
    'inviter_name', 'المالك t1001', 'has_account', false, 'viewer', 'none'), 'a visitor: the company, the role, the e-mail, who invited, no account');
  return next ok((v ->> 'expires_at')::timestamptz > now() + interval '6 days', '... and when it ends');
  return next is(tests.t10_as(v_other, r ->> 'tok') ->> 'viewer', 'other', 'signed in with another account: other');
  return next ok(not tests.t10_as(v_other, r ->> 'tok') ? 'company_id', '... who learns no company id');
  v := tests.t10_as((r ->> 'o')::uuid, r ->> 'tok');
  return next is(v ->> 'viewer' || ':' || (v ->> 'company_id'), 'member:' || (r ->> 'c'), 'the owner on his own link: a member already');
  -- the account appears unconfirmed (it waits for its code), then confirmed
  v_inv := tests.create_user('New.T1001@x.test');
  return next is(tests.t10_anon(r ->> 'tok') -> 'has_account', 'false'::jsonb, 'an account that waits for its code is not an account yet');
  return next is(tests.t10_as(v_inv, r ->> 'tok') ->> 'viewer', 'other', 'a session whose e-mail is not confirmed is not the invited one');
  update auth.users set email_confirmed_at = now(), encrypted_password = null, raw_user_meta_data = '{"full_name": " سارة "}' where id = v_inv;
  delete from public.profiles where user_id = v_inv;
  return next is(tests.t10_anon(r ->> 'tok') -> 'has_account', 'false'::jsonb, 'confirmed without a password: a visitor hears the same, there is no password to ask for');
  return next ok(not tests.t10_anon(r ->> 'tok') ? 'has_password' and not tests.t10_as(v_other, r ->> 'tok') ? 'has_password', '... and not which of them it is');
  v := tests.t10_as(v_inv, r ->> 'tok');
  return next is(v ->> 'viewer' || (v ->> 'has_password') || (v ->> 'name'), 'invitedfalseسارة', 'the invited person himself: he has no password yet, and his name');
  update auth.users set encrypted_password = 'x' where id = v_inv;
  return next is(tests.t10_anon(r ->> 'tok') -> 'has_account', 'true'::jsonb, 'confirmed with a password: he has an account (any letter case)');
  v := tests.t10_as(v_inv, r ->> 'tok');
  return next is(v ->> 'viewer' || (v ->> 'has_password'), 'invitedtrue', 'signed in as the invited e-mail');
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
  perform tests.set_claims(v_inv);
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
  -- 60 readings a minute of one link by one address
  perform set_config('request.headers', '{"x-forwarded-for": "203.0.113.7"}', true);
  for i in 1..60 loop perform tests.t10_anon(v ->> 'invite_token'); end loop;
  return next is(tests.t10_err(format($q$select tests.t10_anon(%L)$q$, v ->> 'invite_token')), 'RATE_LIMITED', 'the 61st reading of one link in a minute is refused');
  perform tests.as_postgres();
  perform set_config('request.headers', '{"x-forwarded-for": "203.0.113.8"}', true);
  return next is(tests.t10_anon(v ->> 'invite_token') ->> 'state', 'open', '... by that address: another one reads it all the same');
  perform set_config('request.headers', '{"x-forwarded-for": "203.0.113.7", "x-mizan-visitor": "203.0.113.9"}', true);
  return next is(tests.t10_anon(v ->> 'invite_token') ->> 'state', 'open', '... the app, which calls for everybody, names the visitor');
  perform set_config('request.headers', '', true);
  return next ok(not exists (select 1 from private.rate_hits where position('203.0.113' in key) > 0), 'the counter holds no address');
  return next ok(not exists (select 1 from private.rate_hits where position(v ->> 'invite_token' in key) > 0), 'the counter holds no token');
  return next is((select provolatile::text || prosecdef::text from pg_proc where oid = 'public.member_invite_preview(text)'::regprocedure), 'vtrue', 'volatile (counted) and security definer');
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
  perform tests.set_claims(v_inv);
  return next is(tests.t10_err(format($q$select public.member_accept_invite(%L)$q$, r ->> 'tok')), 'NOT_FOUND', 'the replaced link accepts nothing');
  perform public.member_accept_invite(v ->> 'invite_token');
  perform tests.as_postgres();
  return next is(tests.t10_result(v ->> 'invite_token'), 'accepted:true', 'accepting closes it');
  return next throws_ok(format($q$insert into private.member_invite_tokens (token_hash, company_id, member_id) values (%L, %L, %L), (%L, %L, %L)$q$,
    repeat('a', 64), c, m, repeat('b', 64), c, m), '23505', null, 'two open links of one invite cannot exist');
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
  perform tests.set_claims(v_inv);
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
  perform tests.set_claims(v_inv);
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
  perform tests.set_claims(null);
  return next is(tests.t10_err(v_sql), 'NOT_AUTHENTICATED', 'nor a visitor');
  return next ok(not has_function_privilege('anon', 'public.member_invite_mail_mark(uuid, uuid, timestamptz, boolean)', 'execute'), '... who has no grant');
  perform tests.set_claims((r ->> 'o')::uuid);
  return next is(tests.t10_err(format($q$select public.member_invite_mail_mark(%L, %L, now(), null)$q$, c, m)), 'VALIDATION_FAILED:sent/required', 'an outcome is needed');
  return next is(tests.t10_err(format($q$select public.member_invite_mail_mark(%L, %L, %L::timestamptz - interval '1 minute', false)$q$, c, m, r ->> 'exp')),
                 'VALIDATION_FAILED:expires_at/replaced', 'the end of an older link''s e-mail says nothing about the link he has now');
  return next is(tests.t10_row(r) ->> 'email_status', 'sent', '... and changes nothing');
  perform tests.as_postgres();
  v_inv := tests.t10_user(r ->> 'email');
  perform tests.set_claims(v_inv);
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
  return next is(v ->> 'email_status' || (v -> 'opened_at')::text || (v -> 'signup_at')::text || (v -> 'expired')::text, 'nonenullnullfalse', 'nothing yet');
  -- an account that waited for its code since before the link says nothing
  v_inv := tests.create_user(r ->> 'email');
  delete from public.profiles where user_id = v_inv;
  update auth.users set confirmation_sent_at = now() - interval '1 day' where id = v_inv;
  perform tests.t10_anon(r ->> 'tok');
  v := tests.t10_row(r);
  return next ok(v ->> 'opened_at' is not null and v ->> 'signup_at' is null, 'opened; an older, forgotten sign-up of the address is not his progress here');
  update auth.users set confirmation_sent_at = now() where id = v_inv;
  return next ok(tests.t10_row(r) ->> 'signup_at' is not null, 'he asked for his code: began to sign up');
  -- the mailbox is proved, he has not joined yet
  return next is(tests.t10_row(r) ->> 'confirmed_at', null, 'not confirmed yet');
  update auth.users set email_confirmed_at = now(), confirmation_sent_at = null where id = v_inv;
  return next ok(tests.t10_row(r) ->> 'confirmed_at' is not null, 'confirmed, not joined: the step stays, though his sign-up is over');
  update auth.users set email_confirmed_at = now() - interval '1 year' where id = v_inv;
  return next is(tests.t10_row(r) ->> 'confirmed_at', null, 'an account from before the link is not told');
  update auth.users set email_confirmed_at = null, confirmation_sent_at = now() where id = v_inv;
  update public.company_members set invite_opened_at = null where id = m;
  return next is(tests.t10_row(r) ->> 'signup_at', null, 'a sign-up that did not come through this link is not told');
  update auth.users set email_confirmed_at = now(), last_sign_in_at = now() where id = v_inv;
  perform tests.set_claims(v_inv);
  perform public.member_accept_invite(r ->> 'tok');
  return next is(tests.t10_row(r), null, 'accepted: no longer among the invites');
  perform tests.set_claims((r ->> 'o')::uuid);
  select x into v from jsonb_array_elements(public.member_invites(c) -> 'members') x where x ->> 'member_id' = m::text;
  return next ok(v ? 'name', 'his name is there, for the list');
  return next ok(v ->> 'accepted_at' is not null and v ->> 'last_sign_in_at' is not null and v -> 'first_seen_at' = 'null'::jsonb, 'among the members: accepted, signed in, not entered yet');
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
begin
  c := tests.create_company_fixture(o, 1);
  -- the row as the earlier release left it, then the statement of the migration (BACKFILL T10-TOKENS)
  insert into public.company_members (id, company_id, invited_email, role, all_branches, status, invite_token_hash, invite_expires_at, created_by)
  values (m, c, 'old.t1008@x.test', 'accountant', true, 'invited', encode(extensions.digest(v_tok, 'sha256'), 'hex'), now() + interval '3 days', o);
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, issued_at)
  select x.invite_token_hash, x.company_id, x.id, coalesce(x.updated_by, x.created_by), coalesce(x.invite_expires_at - interval '7 days', x.created_at)
    from public.company_members x
   where x.status = 'invited' and x.user_id is null and x.invite_token_hash is not null
  on conflict do nothing;
  return next is((select count(*)::int from private.member_invite_tokens where company_id = c), 1, 'it has its record');
  v := tests.t10_as(v_inv, v_tok);
  return next is(v ->> 'state' || ':' || (v ->> 'viewer') || ':' || (v ->> 'inviter_name'), 'open:invited:o.t1008', 'its link opens the page');
  perform tests.set_claims(v_inv);
  return next is((public.member_accept_invite(v_tok)) ->> 'company_id', c::text, 'and joins');
  return next is(tests.t10_result(v_tok), 'accepted:true', '... and is recorded as used');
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
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, issued_at, result, closed_at)
  select md5(g::text) || md5('a' || g), c, m, o, now() - interval '59 minutes', 'replaced', now() from generate_series(1, 28) g;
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
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, issued_at, result, closed_at)
  select md5(g::text) || md5('b' || g), c, m, o, now() - interval '20 hours', 'replaced', now() from generate_series(1, 69) g;
  perform tests.set_claims(o);
  v_detail := null;
  begin
    perform public.member_invite(c2, 'x5.t1010@x.test', 'accountant', null);
  exception when others then get stacked diagnostics v_detail = pg_exception_detail; end;
  return next is(v_detail::jsonb, '{"reason": "invites_day", "max": 100}'::jsonb, '100 a day');
  perform tests.as_postgres();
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
                 'inviter_name', 'المالك t1011'), 'confirmed: the company, the role, who invited');
  return next is((v - 'invitations')::text, '{"name": "سارة", "has_password": false}', '... and of his own account: his name, no password yet');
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
  -- he joins
  perform tests.set_claims(v_inv);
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
create or replace function tests.test_t10_12_auth_triggers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.t10_new('t1012'); v_planted uuid := tests.create_user('New.T1012@x.test'); v_free uuid := tests.create_user('free.t1012@x.test'); v_thief uuid := tests.t10_user('thief.t1012@x.test');
begin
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
  return next is(tests.t10_auth(format('update auth.users set email = %L where id = %L', 'new.t1012@x.test', v_thief)), null, '... an invitation past its end holds nothing');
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
