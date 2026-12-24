-- T010, 4: the invitation e-mail's outcome, and how far each invited person got, for who manages the members (docs/tasks/T010-invite-flow.md §4.1).
--
-- Decisions
--   A. member_invite_mail_mark(p_company_id, p_member_id, p_expires_at, p_sent): the app says whether the e-mail of the invite's present link left (members.manage,
--      as member_invite). Only for an invite still open: one accepted or cancelled in the meantime is refused {member_id: not_invited} and
--      nothing is lost. p_expires_at names the link (each one has its own, as member_invite answered it): an e-mail that ends after a newer link was
--      issued says nothing about the newer one, {expires_at: replaced}. Audited as 'member_invite_mail' with the member and the outcome: no address, no link.
--   B. member_invites (members.manage) gains, for each invite, email_status, email_at, opened_at, signup_at and confirmed_at, and beside the invites a second
--      list, members: name, accepted_at, first_seen_at and last_sign_in_at (the account's last sign-in) of every member who has an account.
--   C. signup_at is not a stamp of ours. Supabase Auth has it: an account of the invited e-mail that is not confirmed, with the time its last code
--      was sent. It is shown only after this link was opened and when the code is younger than the link, so an old, forgotten sign-up of the same
--      address says nothing here. confirmed_at follows it: his mailbox was proved after the link was issued and he has not joined yet, so the
--      progress never falls back to «opened».
--   D. Each member carries his name (profiles.full_name), for the list beside his e-mail.
-- New: public.member_invite_mail_mark(uuid, uuid, timestamptz, boolean) (scripts/rpc-signatures.json 201 -> 202). Redefined: public.member_invites.
set local lock_timeout = '5s';

create function public.member_invite_mail_mark(p_company_id uuid, p_member_id uuid, p_expires_at timestamptz, p_sent boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_m public.company_members%rowtype;
  v_status text := case when p_sent then 'sent' else 'failed' end;
begin
  perform private.authorize(p_company_id, 'members.manage');
  if p_sent is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'sent', 'code', 'required')))::text;
  end if;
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
  update private.member_invite_tokens t set mail_result = v_status
   where t.member_id = p_member_id and t.result = 'open' and t.mail_result is distinct from 'sent';   -- sent stays sent: it counts for the address (20270124000001, G)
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
             'signup_at', (select case when u.email_confirmed_at is null then u.confirmation_sent_at else u.recovery_sent_at end from auth.users u join private.member_invite_tokens t on t.member_id = m.id and t.result = 'open'
                            where lower(u.email) = lower(m.invited_email) and m.invite_opened_at is not null
                              and case when u.email_confirmed_at is null then u.confirmation_sent_at else u.recovery_sent_at end >= t.issued_at limit 1),
             'email_capped', exists (select 1 from private.member_invite_tokens t where t.member_id = m.id and t.result = 'open' and not t.mail_ok
                                        and private.invite_mail_capped(t.email_hash, auth.uid())),
             'confirmed_at', (select case when u.email_confirmed_at >= t.issued_at then u.email_confirmed_at else u.last_sign_in_at end
                                from auth.users u join private.member_invite_tokens t on t.member_id = m.id and t.result = 'open'
                               where lower(u.email) = lower(m.invited_email) and m.invite_opened_at is not null
                                 -- an account of before the link: he asked for the code after it, and came in after that
                                 and (u.email_confirmed_at >= t.issued_at or (u.recovery_sent_at >= t.issued_at and u.last_sign_in_at >= u.recovery_sent_at)) limit 1)/*<T10*/)
           order by m.created_at, m.id), '[]'::jsonb)
      from public.company_members m
     where m.company_id = p_company_id and m.status = 'invited' and m.user_id is null)/*T10>*/,
    'members', (
    select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'accepted_at', m.accepted_at, 'first_seen_at', m.first_seen_at,
             'last_sign_in_at', u.last_sign_in_at, 'name', nullif(private.trim_ws(p.full_name), '')) order by m.created_at, m.id), '[]'::jsonb)
      from public.company_members m join auth.users u on u.id = m.user_id left join public.profiles p on p.user_id = m.user_id
     where m.company_id = p_company_id)/*<T10*/);
end $$;
revoke execute on function public.member_invites(uuid) from public, anon;
grant execute on function public.member_invites(uuid) to authenticated;
