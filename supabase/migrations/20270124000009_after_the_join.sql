-- T010, 9: a request to Supabase Auth that was begun BEFORE a join and ends AFTER it. And the last run of the links' record.
--
-- The danger. Supabase Auth looks at the session when a request arrives, reads its body afterwards, and writes without looking again; a request may take ten seconds. A
-- former holder of the mailbox, signed in with the old password, can hold «set my password» half sent while the invited person chooses his own and joins. Then his
-- write lands: the password is his, the new person is signed out, and he signs in as the member. The doors (20270124000001, J and K) cannot see it: it comes after them.
--
-- Decisions. Both rules ask only about an account that accepted an invitation within the last fifteen minutes (a request lives ten seconds).
--   A. mz_password_of_live_session: a password change must leave the account at least one session. Supabase Auth keeps the session that asked and closes all others, so
--      where none is left, the one that asked was closed already. Looked at when the transaction ends (a deferred constraint trigger), for the sessions are closed after
--      the password is written. The member's own change keeps his session and passes; so does «forgot your password», whose link opens a session first. What it costs:
--      a new password set from the Supabase dashboard is refused in those minutes.
--   B. mz_joined_address_stays: the account's e-mail and phone, and a wish to change the e-mail, stand still. Supabase Auth's connection does not say which session asks, so this
--      refuses the member himself as well; no page of the app offers it.
--   C. mz_metadata_limit, for every account and at any time. The words on an account (raw_user_meta_data) travel in every access token, so in the cookie of every request: at
--      8 KB the app's server refuses each page (431), for the new owner of the account too, for a new password does not clear them. A sign-up counts: whoever signs
--      up first with an invited address writes them before its owner comes. What others and the app write have rooms of their own, so that a row somebody filled to the brim
--      still takes the name and the password of the invited person: his name (full_name) 512 bytes; the marks of the app and of Supabase Auth (mz_password_pending,
--      email_verified, phone_verified) yes, no or nothing; everything else together 1,024. What was longer before may shrink and not grow. The app writes no other key.
--   D. mz_factor_name_limit, on auth.mfa_factors: the same by another field. Supabase Auth puts every second step of an account, one never confirmed too, with its name into the
--      session it answers, so into the cookie, and does not limit the name, until it deletes the step after a day. 100 bytes as the cookie writes them (a control
--      character is six there); the app's own names have 19 letters. And ten steps at most: Supabase Auth has that limit too, but counts before its transaction, so
--      requests sent at the same moment all pass it (sixty were stored); the trigger counts them one after the other.
--      Everything that reaches the cookie, the limit of each and the worst total: docs/tasks/T010-invite-flow.md §5.2.
-- Nothing else that such a request can write opens the account: a second factor is refused by Supabase Auth itself when the session is gone (the verification writes
-- its proof to that session), and an unverified one counts nowhere. The whole list: docs/tasks/T010-invite-flow.md §5.1.
--
-- BACKFILL T10-TOKENS runs again here, last: an invitation that the released functions made between file 1 and file 2 has no record of its link, and one they issued
-- again has the record of its old link.
-- New: private.just_joined(uuid), private.password_of_live_session(), private.joined_address_stays(), private.metadata_size(jsonb), private.metadata_limit(), private.factor_name_limit().
set local lock_timeout = '5s';

create function private.just_joined(p_uid uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.company_members m where m.user_id = p_uid and m.accepted_at > now() - interval '15 minutes');
$$;
revoke all on function private.just_joined(uuid) from public, anon, authenticated;

create function private.password_of_live_session()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if private.just_joined(new.id) and not exists (select 1 from auth.sessions s where s.user_id = new.id) then
    raise exception using errcode = 'P0001', message = 'SESSION_CLOSED';
  end if;
  return null;
end $$;
revoke all on function private.password_of_live_session() from public, anon, authenticated;
create constraint trigger mz_password_of_live_session after update of encrypted_password on auth.users
  deferrable initially deferred
  for each row when (new.encrypted_password is distinct from old.encrypted_password)
  execute function private.password_of_live_session();

create function private.joined_address_stays()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if private.just_joined(new.id) then
    raise exception using errcode = 'P0001', message = 'JUST_JOINED';
  end if;
  return new;
end $$;
revoke all on function private.joined_address_stays() from public, anon, authenticated;
create trigger mz_joined_address_stays before update of email, email_change, phone on auth.users
  for each row when (lower(new.email) is distinct from lower(old.email) or coalesce(new.phone, '') <> coalesce(old.phone, '')
                     or (coalesce(new.email_change, '') <> '' and new.email_change is distinct from old.email_change))
  execute function private.joined_address_stays();

-- the length of these words as a token carries them: in bytes, and «<», «>», «&», U+2028 and U+2029 take six there
create function private.metadata_size(p_meta jsonb)
returns int
language sql immutable set search_path = ''
as $$
  select coalesce(octet_length(pg_catalog.regexp_replace(p_meta::text, '[<>&\u2028\u2029]', '------', 'g')), 0);
$$;
revoke all on function private.metadata_size(jsonb) from public, anon, authenticated;
create function private.metadata_limit()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_new jsonb := case when jsonb_typeof(new.raw_user_meta_data) = 'object' then new.raw_user_meta_data else '{}' end;
  v_old jsonb := case when tg_op = 'UPDATE' and jsonb_typeof(old.raw_user_meta_data) = 'object' then old.raw_user_meta_data else '{}' end;
  c_marks constant text[] := array['mz_password_pending', 'email_verified', 'phone_verified'];
  v_k text;
begin
  if private.metadata_size(v_new - c_marks - 'full_name') > greatest(1024, private.metadata_size(v_old - c_marks - 'full_name'))
     or private.metadata_size(v_new -> 'full_name') > greatest(512, private.metadata_size(v_old -> 'full_name')) then
    raise exception using errcode = 'P0001', message = 'METADATA_TOO_LONG';
  end if;
  foreach v_k in array c_marks loop
    if jsonb_typeof(v_new -> v_k) not in ('boolean', 'null') and v_new -> v_k is distinct from v_old -> v_k then
      raise exception using errcode = 'P0001', message = 'METADATA_TOO_LONG';
    end if;
  end loop;
  return new;
end $$;
revoke all on function private.metadata_limit() from public, anon, authenticated;
create trigger mz_metadata_limit before insert or update of raw_user_meta_data on auth.users
  for each row execute function private.metadata_limit();

create function private.factor_name_limit()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if octet_length(to_json(new.friendly_name)::text) > 100 and (tg_op = 'INSERT' or new.friendly_name is distinct from old.friendly_name) then
    raise exception using errcode = 'P0001', message = 'FACTOR_NAME_TOO_LONG';
  end if;
  if tg_op = 'INSERT' then
    -- Supabase Auth counts before its transaction: requests sent at once all pass its limit of ten
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mz_factors:' || new.user_id::text, 0));
    if (select count(*) from auth.mfa_factors f where f.user_id = new.user_id) >= 10 then
      raise exception using errcode = 'P0001', message = 'TOO_MANY_FACTORS';
    end if;
  end if;
  return new;
end $$;
revoke all on function private.factor_name_limit() from public, anon, authenticated;
create trigger mz_factor_name_limit before insert or update of friendly_name on auth.mfa_factors
  for each row execute function private.factor_name_limit();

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
