-- T010, 7: THREE TRIGGERS (mz_password_set is in 20270124000001, three more in 20270124000009) ON SUPABASE'S OWN TABLE auth.users. They stand behind the invitation page, for what does not pass through it.
--
-- The danger. «His confirmed e-mail is the invited one» is the wall of an invitation, so a confirmed account of the invited address must belong to whoever owns
-- the mailbox. Supabase keeps the password of the FIRST sign-up of an address, whoever made it, and pressing the link of its confirmation e-mail confirms the
-- account WITH that password (supabase/auth verify.go signupVerify). Somebody who signs up on the public page with an invited address could thus sign in to
-- the account its owner confirmed. The invitation page itself does not use that way: it proves the mailbox by a code first (magic_link.go clears an unproved
-- password) and sets the password afterwards.
--
--   1. mz_invited_password_unproved: in the UPDATE that confirms an address with an invitation not yet accepted or cancelled, one past its seven days included (it may be sent
--      again tomorrow), the password it carries is dropped. Its owner is signed in by that very step, is shown his invitation and chooses a password there. An
--      address without one is confirmed as ever. An invitation being written in the same instant is not seen: that gap is known and accepted.
--   2. mz_invited_email_change: an account may not change its e-mail ONTO an address with an open invitation. Otherwise somebody moves his own account, with his
--      own password, there, and one press by the mailbox's owner on the e-mail he receives makes it «confirmed». Refused when the change would
--      take effect, not when it is asked for: asking must not tell who is invited.
--
--   3. mz_password_ends_email_change: whoever holds a session of an account can ask for its e-mail to become his own address; the change waits for a press on a link in his
--      mailbox. Supabase closes the other sessions when the password changes and leaves that request alive. Here it ends with the old password. (Its owner, who
--      changes both on one day, asks for the e-mail again.)
--
-- They fire only on those columns, read one index, and touch no other row. Supabase Auth's code is not changed. The invitation page works without them (private.password_chosen
-- does not ask what they did), but then a password that a stranger put on an invited address before its owner confirmed it is a key again: do not remove them.
set local lock_timeout = '5s';

create function private.address_invited(p_email text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.company_members m
                  where lower(m.invited_email) = lower(p_email) and m.status = 'invited' and m.user_id is null and m.invite_expires_at > now());
$$;
revoke all on function private.address_invited(text) from public, anon, authenticated;
create index company_members_open_invite_email_idx on public.company_members (lower(invited_email)) where user_id is null;

create function private.invited_password_unproved()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if exists (select 1 from public.company_members m where lower(m.invited_email) = lower(new.email) and m.status = 'invited' and m.user_id is null) then
    new.encrypted_password := null;
  end if;
  return new;
end $$;
revoke all on function private.invited_password_unproved() from public, anon, authenticated;
create trigger mz_invited_password_unproved before update of email_confirmed_at on auth.users
  for each row when (old.email_confirmed_at is null and new.email_confirmed_at is not null)
  execute function private.invited_password_unproved();

create function private.invited_email_change()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if private.address_invited(new.email) then
    raise exception using errcode = 'P0001', message = 'EMAIL_HAS_INVITATION';
  end if;
  return new;
end $$;
revoke all on function private.invited_email_change() from public, anon, authenticated;
create trigger mz_invited_email_change before update of email on auth.users
  for each row when (lower(new.email) is distinct from lower(old.email))
  execute function private.invited_email_change();

create function private.password_ends_email_change()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  new.email_change := '';
  new.email_change_token_new := '';
  return new;
end $$;
revoke all on function private.password_ends_email_change() from public, anon, authenticated;
create trigger mz_password_ends_email_change before update of encrypted_password on auth.users
  for each row when (new.encrypted_password is distinct from old.encrypted_password and coalesce(old.email_change, '') <> '')
  execute function private.password_ends_email_change();
