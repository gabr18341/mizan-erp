-- T010, 1: the record of the invitation links, and how far an invited person got (docs/tasks/T010-invite-flow.md §6.1-6.3).
--
-- Decisions
--   A. private.member_invite_tokens keeps one row for every link that was issued: the sha256 of its token, never the token. The row outlives the
--      invite (a cancelled invite deletes its company_members row, a new link replaces the hash there), so a dead link can say why it is dead.
--      No API role reads it; member_invite, member_invite_reissue, member_invite_cancel and member_accept_invite write it (20270124000002).
--   B. A member has at most one open link: a unique index says so, not only the functions.
--   C. member_id has no foreign key: the invite it names may be deleted. company_id has one.
--   D. The stamps are columns of company_members, never granted to authenticated (the table is read column by column): only an RPC that asks for
--      members.manage shows them. They start again with every new link: invite_email_status, invite_email_at, invite_opened_at, invite_code_at (a code was asked
--      for on the page of this link), invite_proved_at (the invited account itself read this link after it had proved the mailbox). Every one is written by a function
--      of ours for a step taken THROUGH this invitation. Supabase Auth's own times of an account (when it was made, confirmed, signed in) are never shown for an
--      invitation: whoever invites an address would otherwise read there whether a stranger has an account, and when he comes and goes.
--   E. Invitations that are open today get their row (BACKFILL T10-TOKENS), so their links keep working and answer as the new ones do. The block first closes an open
--      row whose link is no longer the member's: the released functions, which know nothing of this table, may issue a new link or accept one while the files are applied.
--   F. A person issues at most 30 links an hour and 100 a day, new ones and re-issued ones together, over ALL his companies (private.invite_quota). The
--      30 an hour of member_invite is per company, and making companies is free. The record itself is what is counted, so a cancelled invitation
--      counts too. Refused as RATE_LIMITED with {reason: invites_hour | invites_day, max}: the app has words for each.
--   G. One ADDRESS gets at most 5 invitation e-mails a day, from everybody together (private.invite_mail_capped). The app CLAIMS an e-mail before it sends it
--      (member_invite_mail_mark without an outcome, 20270124000004): the claim counts from then on, whatever becomes of the e-mail or of the invitation. Links that were
--      never mailed do not count. Of another person's e-mails at most two count, so that one stranger cannot use up the day of somebody he does not want to be invited
--      (three can: known). Over the cap an invitation is made all the same, with its link: only its e-mail is withheld. A new link for an invitation that is open is
--      refused then (RATE_LIMITED, reason recipient_day): it would kill the link the inviter copied and send nothing.
--      The address is kept as a hash: the row outlives the invite.
--   H. private.password_chosen: Supabase gives an account made by a code a random password nobody knows. The app marks such an account when it is made
--      (user metadata mz_password_pending) and clears the mark when one of its pages sets a password. «Has a password» everywhere in T010 means
--      one that was chosen. The mark is the person's own to change: it opens nothing, it only decides which question the page asks him.
--   I. EVERY join asks for a FRESH proof of the invited mailbox (the owner's decision, 2026-12-24), by the link and without it: the session was opened by a code or a
--      link that came by e-mail, after this invitation's link was issued AND within the last hour. An old account of the address and its password are not enough: a
--      shop's mailbox passes from one employee to the next, and the first still knows his password. And two-step, where the account has it (MFA_REQUIRED).
--   J. AND a password that was set after that proof, by the first password of a new account and by a NEW one of an old account alike: whoever held the address before
--      may know the old one, also when the mailbox was handed over together with it. The database does not take the page's word: a trigger on auth.users
--      (mz_password_set) writes the time of every change to private.account_password_set (the account and the time; no password, no hash).
--      Supabase Auth can also store an UNCHANGED password anew: at a sign-in, when encryption of its database is on (the hash becomes a wrapped text). That is
--      no new password. A change counts only from one bare bcrypt hash (or none) to another, which only a new password makes. An account whose hash is of another kind (an
--      imported one) is asked for a new password twice: the first makes it bcrypt, the second counts. On a project that wraps its hashes nobody could join, which the
--      release checks beforehand (docs/tasks/T010-owner-steps.md §5).
--      The same trigger ends every sign-in that was begun from an e-mail and not finished (auth.flow_state, a PKCE code of five minutes): Supabase Auth clears the
--      codes and links of an account with a new password, but not those, and whoever pressed such a link before the join would exchange it after it for a session
--      of the account. Here and not in the doors: an exchange that has already found its code is stopped only while the password itself is written.
--   K. AND no other session of the account: private.require_mailbox_proof takes the account's row first, so a change of its password or a sign-in that is under way
--      ends before it looks, then the caller's own session must exist and be the only one.
-- New: private.invite_mail_capped, private.mailbox_proved_for, private.password_fresh, private.require_mailbox_proof, private.password_chosen, private.account_password_set, private.member_invite_tokens, private.invite_token_open, private.invite_token_close, private.invite_accepted, private.invite_quota, private.person_name.
set local lock_timeout = '5s';

create table private.member_invite_tokens (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  company_id uuid not null references public.companies (id) on delete restrict,
  member_id  uuid not null,
  issued_by  uuid,
  issued_at  timestamptz not null default now(),
  email_hash text not null check (email_hash ~ '^[0-9a-f]{64}$'),
  mail_at    timestamptz,
  result     text not null default 'open' check (result in ('open', 'accepted', 'cancelled', 'replaced')),
  closed_at  timestamptz,
  check ((result = 'open') = (closed_at is null))
);
comment on table private.member_invite_tokens is 'T010: every invitation link that was issued (sha256 of its token) and what became of it.';
create index member_invite_tokens_member_idx on private.member_invite_tokens (company_id, member_id);
create unique index member_invite_tokens_open_uq on private.member_invite_tokens (member_id) where result = 'open';
create index member_invite_tokens_issued_idx on private.member_invite_tokens (issued_by, issued_at);
create index member_invite_tokens_email_idx on private.member_invite_tokens (email_hash, mail_at) where mail_at is not null;
alter table private.member_invite_tokens enable row level security;
revoke all on private.member_invite_tokens from public, anon, authenticated;

alter table public.company_members
  add column invite_email_status text not null default 'none' check (invite_email_status in ('none', 'sent', 'failed')),
  add column invite_email_at     timestamptz,
  add column invite_opened_at    timestamptz,
  add column invite_code_at      timestamptz,
  add column invite_proved_at    timestamptz,
  add column accepted_at         timestamptz,
  add column first_seen_at       timestamptz;
comment on column public.company_members.first_seen_at is 'T010: the first time a member who joined by an invitation opened the company (member_first_seen).';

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

-- ================================================================ private.person_name (new)
-- A name a person typed about himself: trimmed, without control or direction characters, 120 at most; null when nothing is left.
create function private.person_name(p_text text)
returns text
language sql immutable set search_path = ''
as $$
  select nullif(left(private.trim_ws(pg_catalog.regexp_replace(coalesce(p_text, ''), '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]', '', 'g')), 120), '');
$$;
revoke all on function private.person_name(text) from public, anon, authenticated;

-- ================================================================ private.invite_token_close (new)
-- The open link of an invite, if there is one, gets its end. The caller holds the invite's row.
create function private.invite_token_close(p_company uuid, p_member uuid, p_result text)
returns void
language sql volatile security definer set search_path = ''
as $$
  update private.member_invite_tokens t set result = p_result, closed_at = now()
   where t.company_id = p_company and t.member_id = p_member and t.result = 'open';
$$;
revoke all on function private.invite_token_close(uuid, uuid, text) from public, anon, authenticated;

-- ================================================================ private.invite_mail_capped (new, G)
create function private.invite_mail_capped(p_email_hash text, p_inviter uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(sum(case when x.issued_by is not distinct from p_inviter then x.n else least(x.n, 2) end), 0) >= 5
    from (select t.issued_by, count(*) as n from private.member_invite_tokens t
           where t.email_hash = p_email_hash and t.mail_at > now() - interval '1 day'
           group by t.issued_by) x;
$$;
revoke all on function private.invite_mail_capped(text, uuid) from public, anon, authenticated;

-- ================================================================ private.invite_token_open (new)
-- A new link for an invite: the one before it, if still open, was replaced by it.
create function private.invite_token_open(p_token text, p_company uuid, p_member uuid)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  perform private.invite_token_close(p_company, p_member, 'replaced');
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, email_hash)
  select encode(extensions.digest(p_token, 'sha256'), 'hex'), p_company, p_member, auth.uid(), encode(extensions.digest(lower(m.invited_email), 'sha256'), 'hex')
    from public.company_members m where m.company_id = p_company and m.id = p_member;
end $$;
revoke all on function private.invite_token_open(text, uuid, uuid) from public, anon, authenticated;

-- ================================================================ private.password_chosen (new, H)
create function private.password_chosen(p_uid uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from auth.users u where u.id = p_uid and coalesce(u.encrypted_password, '') <> ''
                    and coalesce(u.raw_user_meta_data ->> 'mz_password_pending', '') <> 'true');
$$;
revoke all on function private.password_chosen(uuid) from public, anon, authenticated;

-- ================================================================ private.mailbox_proved_for (new, I)
-- This session proved the invited mailbox after the open link of this invitation was issued, and not more than an hour ago. Supabase writes every way a session was proved, with its time, into the
-- token's amr. «otp» is a code or a link that came by e-mail (also the one of «forgot your password»), and ALSO a code that came by SMS: the claim does not say which. So
-- the project's Phone provider must stay off (docs/tasks/T010-owner-steps.md); no account of this app has a phone. Whole seconds there, so the link's time is cut to them.
create function private.mailbox_proved_for(p_member uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
      from private.member_invite_tokens t
      cross join lateral jsonb_array_elements(case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end) a
     where t.member_id = p_member and t.result = 'open' and a ->> 'method' = 'otp'
       and case when jsonb_typeof(a -> 'timestamp') = 'number' then (a ->> 'timestamp')::numeric else 0 end >= greatest(floor(extract(epoch from t.issued_at)), extract(epoch from now() - interval '1 hour')));
$$;
revoke all on function private.mailbox_proved_for(uuid) from public, anon, authenticated;

-- ================================================================ private.account_password_set (new, J)
create table private.account_password_set (
  user_id uuid primary key references auth.users (id) on delete cascade,
  set_at  timestamptz not null
);
comment on table private.account_password_set is 'T010: when the password of an account was last set. No password and no hash.';
alter table private.account_password_set enable row level security;
revoke all on private.account_password_set from public, anon, authenticated;

create function private.note_password_set()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  delete from auth.flow_state f where f.user_id = new.id;
  insert into private.account_password_set as s (user_id, set_at) values (new.id, clock_timestamp())
  on conflict (user_id) do update set set_at = excluded.set_at;
  return null;
end $$;
revoke all on function private.note_password_set() from public, anon, authenticated;
create trigger mz_password_set after update of encrypted_password on auth.users
  for each row when (new.encrypted_password is distinct from old.encrypted_password and new.encrypted_password ~ '^\$2[aby]\$\d\d\$'
                     and (coalesce(old.encrypted_password, '') = '' or old.encrypted_password ~ '^\$2[aby]\$\d\d\$'))
  execute function private.note_password_set();

-- ================================================================ private.password_fresh (new, J)
-- The caller's password was set in the session he is in. Every code or link that comes by e-mail opens a session of its own, so where private.mailbox_proved_for holds, «since
-- the session began» is «after the mailbox was proved», and to the microsecond, which the token's whole seconds are not. An e-mail change that waits for its press was then
-- asked for AFTER that password (mz_password_ends_email_change ends the ones before it), by whom nobody knows: such a password does not count, and a new one ends it.
create function private.password_fresh()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from auth.sessions s join private.account_password_set p on p.user_id = s.user_id
                  where s.user_id = auth.uid() and s.id::text = lower(auth.jwt() ->> 'session_id') and p.set_at >= s.created_at)
     and not exists (select 1 from auth.users u where u.id = auth.uid() and coalesce(u.email_change, '') <> '');
$$;
revoke all on function private.password_fresh() from public, anon, authenticated;

-- ================================================================ private.require_mailbox_proof (new, I, J, K)
-- The last conditions of both ways in. Only who is signed in as the invited e-mail of an open invitation ever comes here, so its answers tell a stranger nothing.
create function private.require_mailbox_proof(p_member uuid)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_uid   uuid := auth.uid();
  v_sid   text := lower(auth.jwt() ->> 'session_id');
  v_own   boolean;
  v_other boolean;
  v_miss  jsonb;
begin
  if not private.mfa_satisfied() then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  -- the account stands still from here to the end: a password change under way ends first, and no session can be added (its foreign key waits for this row)
  perform 1 from auth.users u where u.id = v_uid for update;
  select coalesce(bool_or(s.id::text = v_sid), false), coalesce(bool_or(s.id::text is distinct from v_sid), false) into v_own, v_other
    from auth.sessions s where s.user_id = v_uid;
  if not v_own then
    raise exception using errcode = 'PT401', message = 'NOT_AUTHENTICATED';
  end if;
  v_miss := case when not private.mailbox_proved_for(p_member) then '{"field": "mailbox", "code": "unproved"}'::jsonb
                 when not private.password_fresh() then '{"field": "password", "code": "unchanged"}'::jsonb
                 when v_other then '{"field": "session", "code": "others"}'::jsonb end;
  if v_miss is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(v_miss))::text;
  end if;
end $$;
revoke all on function private.require_mailbox_proof(uuid) from public, anon, authenticated;

-- ================================================================ private.password_dropped (new, H)
-- An account without a password that our invitation page did not make: he signed up elsewhere, and what he (or somebody) typed there was not kept. For the words only.
create function private.password_dropped(p_uid uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from auth.users u where u.id = p_uid and coalesce(u.encrypted_password, '') = ''
                    and coalesce(u.raw_user_meta_data ->> 'mz_password_pending', '') <> 'true');
$$;
revoke all on function private.password_dropped(uuid) from public, anon, authenticated;

-- ================================================================ private.invite_quota (new, F)
create function private.invite_quota()
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  c_hour constant int := 30;
  c_day  constant int := 100;
  v_hour int;
  v_day  int;
begin
  -- one person's invitations one after another, also from two companies at once: the count below holds
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('invite:' || auth.uid()::text, 0));
  select count(*) filter (where t.issued_at > now() - interval '1 hour'), count(*) into v_hour, v_day
    from private.member_invite_tokens t where t.issued_by = auth.uid() and t.issued_at > now() - interval '1 day';
  if v_hour >= c_hour or v_day >= c_day then
    raise exception using errcode = 'PT429', message = 'RATE_LIMITED',
      detail = jsonb_build_object('reason', case when v_day >= c_day then 'invites_day' else 'invites_hour' end,
                                  'max', case when v_day >= c_day then c_day else c_hour end)::text;
  end if;
end $$;
revoke all on function private.invite_quota() from public, anon, authenticated;

-- ================================================================ private.invite_accepted (new)
-- What follows an acceptance, for both ways in (member_accept_invite, and member_accept_invitation of 20270124000006): the link is recorded as accepted, the
-- name on the account becomes his name in the system when he has none, and the answer is his one active branch, or null when he has several.
create function private.invite_accepted(p_company uuid, p_member uuid, p_uid uuid)
returns uuid
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_name text;
  v_branch uuid;
begin
  perform private.invite_token_close(p_company, p_member, 'accepted');
  select private.person_name(u.raw_user_meta_data ->> 'full_name') into v_name from auth.users u where u.id = p_uid;
  if v_name is not null then
    insert into public.profiles as p (user_id, full_name) values (p_uid, v_name)
    on conflict (user_id) do update set full_name = excluded.full_name, updated_at = now() where nullif(private.trim_ws(p.full_name), '') is null;
  end if;
  select case when count(*) = 1 then min(b.id::text)::uuid end into v_branch
    from public.branches b join public.company_members m on m.company_id = b.company_id and m.id = p_member
   where b.company_id = p_company and b.is_active
     and (m.all_branches or exists (select 1 from public.member_branches mb where mb.company_id = p_company and mb.member_id = p_member and mb.branch_id = b.id));
  return v_branch;
end $$;
revoke all on function private.invite_accepted(uuid, uuid, uuid) from public, anon, authenticated;
