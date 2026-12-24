-- T010, 1: the record of the invitation links, and how far an invited person got (docs/tasks/T010-invite-flow.md §6.1-6.3).
--
-- Decisions
--   A. private.member_invite_tokens keeps one row for every link that was issued: the sha256 of its token, never the token. The row outlives the
--      invite (a cancelled invite deletes its company_members row, a new link replaces the hash there), so a dead link can say why it is dead.
--      No API role reads it; member_invite, member_invite_reissue, member_invite_cancel and member_accept_invite write it (20270124000002).
--   B. A member has at most one open link: a unique index says so, not only the functions.
--   C. member_id has no foreign key: the invite it names may be deleted. company_id has one.
--   D. The stamps are columns of company_members, never granted to authenticated (the table is read column by column): only an RPC that asks for
--      members.manage shows them. They start again with every new link: invite_email_status, invite_email_at, invite_opened_at.
--      «Began to sign up» needs no column: Supabase Auth already holds it (an account not confirmed yet, with the time of its code), and
--      member_invites reads it there (20270124000004).
--   E. Invitations that are open today get their row (BACKFILL T10-TOKENS), so their links keep working and answer as the new ones do.
-- New: private.member_invite_tokens, private.invite_token_open, private.invite_token_close.
set local lock_timeout = '5s';

create table private.member_invite_tokens (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  company_id uuid not null references public.companies (id) on delete restrict,
  member_id  uuid not null,
  issued_by  uuid,
  issued_at  timestamptz not null default now(),
  result     text not null default 'open' check (result in ('open', 'accepted', 'cancelled', 'replaced')),
  closed_at  timestamptz,
  check ((result = 'open') = (closed_at is null))
);
comment on table private.member_invite_tokens is 'T010: every invitation link that was issued (sha256 of its token) and what became of it.';
create index member_invite_tokens_member_idx on private.member_invite_tokens (company_id, member_id);
create unique index member_invite_tokens_open_uq on private.member_invite_tokens (member_id) where result = 'open';
alter table private.member_invite_tokens enable row level security;
revoke all on private.member_invite_tokens from public, anon, authenticated;

alter table public.company_members
  add column invite_email_status text not null default 'none' check (invite_email_status in ('none', 'sent', 'failed')),
  add column invite_email_at     timestamptz,
  add column invite_opened_at    timestamptz,
  add column accepted_at         timestamptz,
  add column first_seen_at       timestamptz;
comment on column public.company_members.first_seen_at is 'T010: the first time a member who joined by an invitation opened the company (member_first_seen).';

-- ==== BEGIN BACKFILL T10-TOKENS ====
insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, issued_at)
select m.invite_token_hash, m.company_id, m.id, coalesce(m.updated_by, m.created_by), coalesce(m.invite_expires_at - interval '7 days', m.created_at)
  from public.company_members m
 where m.status = 'invited' and m.user_id is null and m.invite_token_hash is not null
on conflict do nothing;
-- ==== END BACKFILL T10-TOKENS ====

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

-- ================================================================ private.invite_token_open (new)
-- A new link for an invite: the one before it, if still open, was replaced by it.
create function private.invite_token_open(p_token text, p_company uuid, p_member uuid)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  perform private.invite_token_close(p_company, p_member, 'replaced');
  insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by)
  values (encode(extensions.digest(p_token, 'sha256'), 'hex'), p_company, p_member, auth.uid());
end $$;
revoke all on function private.invite_token_open(text, uuid, uuid) from public, anon, authenticated;
