-- T010, 4: the invitation e-mail's outcome, and how far each invited person got, for who manages the members (docs/tasks/T010-invite-flow.md §4.1).
--
-- Decisions
--   A. member_invite_mail_mark(p_company_id, p_member_id, p_expires_at, p_sent) (members.manage, as member_invite) is called twice for each e-mail. BEFORE it, without
--      p_sent: «I am about to send it». It counts for the address from that moment (20270124000001, G) and answers {send: true}; or {send: false}, and nothing may be
--      sent: the address had its e-mails of the day (capped: true), or this link was mailed already (one link, one e-mail). AFTER it, with p_sent: whether it left.
--      Only for an invite still open: one accepted or cancelled in the meantime is refused {member_id: not_invited} and nothing is lost. p_expires_at names the link
--      (each one has its own, as member_invite answered it): an e-mail that ends after a newer link was issued says nothing about the newer one, {expires_at:
--      replaced}. The outcome is audited as 'member_invite_mail' with the member and the outcome: no address, no link.
--   B. member_invites (members.manage) gains, for each invite, email_status, email_at, email_capped (a new e-mail to the address would be refused today), opened_at,
--      code_at and proved_at, and beside the invites a second list, members: name, accepted_at, first_seen_at and, of an ACTIVE member, last_sign_in_at (the
--      account's last sign-in) of every member who has an account.
--   C. Nothing of Supabase Auth is read for an invite: only the stamps of its own link (20270124000001, D).
--   D. Each member carries his name (profiles.full_name), for the list beside his e-mail.
-- New: public.member_invite_mail_mark(uuid, uuid, timestamptz, boolean) (scripts/rpc-signatures.json 201 -> 202). Redefined: public.member_invites.
set local lock_timeout = '5s';

create function public.member_invite_mail_mark(p_company_id uuid, p_member_id uuid, p_expires_at timestamptz, p_sent boolean default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_m public.company_members%rowtype;
  v_status text := case when p_sent then 'sent' else 'failed' end;
  v_t private.member_invite_tokens%rowtype;
  v_capped boolean;
begin
  perform private.authorize(p_company_id, 'members.manage');
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_m.status <> 'invited' or v_m.user_id is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'not_invited')))::text;
  end if;
  if v_m.invite_expires_at is distinct from p_expires_at then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'expires_at', 'code', 'replaced')))::text;
  end if;
  if p_sent is null then
    select * into v_t from private.member_invite_tokens t where t.member_id = p_member_id and t.result = 'open';
    -- the e-mails of one address one after another, whoever sends them: the count holds. The last lock taken here.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('invite-mail:' || v_t.email_hash, 0));
    v_capped := private.invite_mail_capped(v_t.email_hash, auth.uid());
    if v_t.mail_at is null and not v_capped then
      update private.member_invite_tokens t set mail_at = clock_timestamp() where t.token_hash = v_t.token_hash;
      return jsonb_build_object('member_id', p_member_id, 'send', true);
    end if;
    return jsonb_build_object('member_id', p_member_id, 'send', false, 'capped', v_capped);
  end if;
  update public.company_members m set invite_email_status = v_status, invite_email_at = now(), updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'member_invite_mail', 'company_members', p_member_id, null,
    jsonb_build_object('member_id', p_member_id, 'status', v_status));
  return jsonb_build_object('member_id', p_member_id, 'email_status', v_status);
end $$;
revoke execute on function public.member_invite_mail_mark(uuid, uuid, timestamptz, boolean) from public, anon;
grant execute on function public.member_invite_mail_mark(uuid, uuid, timestamptz, boolean) to authenticated;

-- ================================================================ public.member_invites (latest earlier body: 20270113000010_platform_invites_members.sql)
create or replace function public.member_invites(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform private.authorize(p_company_id, 'members.manage', null, false);
  return jsonb_build_object('invites', (
    select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'invited_email', m.invited_email, 'role', m.role, 'all_branches', m.all_branches,
             'branch_ids', (select coalesce(jsonb_agg(mb.branch_id order by mb.branch_id), '[]'::jsonb) from public.member_branches mb
                             where mb.company_id = m.company_id and mb.member_id = m.id),
             'expires_at', m.invite_expires_at, 'expired', not coalesce(m.invite_expires_at > now(), false), 'created_at', m.created_at/*T10>*/,
             'email_status', m.invite_email_status, 'email_at', m.invite_email_at, 'opened_at', m.invite_opened_at,
             'code_at', m.invite_code_at, 'proved_at', m.invite_proved_at,
             'email_capped', private.invite_mail_capped(encode(extensions.digest(lower(m.invited_email), 'sha256'), 'hex'), auth.uid())/*<T10*/)
           order by m.created_at, m.id), '[]'::jsonb)
      from public.company_members m
     where m.company_id = p_company_id and m.status = 'invited' and m.user_id is null)/*T10>*/,
    'members', (
    select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'accepted_at', m.accepted_at, 'first_seen_at', m.first_seen_at,
             'last_sign_in_at', case when m.status = 'active' then u.last_sign_in_at end, 'name', nullif(private.trim_ws(p.full_name), '')) order by m.created_at, m.id), '[]'::jsonb)
      from public.company_members m join auth.users u on u.id = m.user_id left join public.profiles p on p.user_id = m.user_id
     where m.company_id = p_company_id)/*<T10*/);
end $$;
revoke execute on function public.member_invites(uuid) from public, anon;
grant execute on function public.member_invites(uuid) to authenticated;
