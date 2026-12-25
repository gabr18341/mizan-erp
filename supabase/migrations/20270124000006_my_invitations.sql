-- T010, 6: a person's own open invitations, and joining from there: nobody who was invited is told to «create a company» without being shown his invitation.
--
-- Decisions
--   A. my_invitations(): the open invitations of the CALLER's own confirmed e-mail and of no other: what member_invite_preview tells the holder of the link,
--      with member_id in place of a token, and has_password and name of his own account. Nothing about dead ones. It writes nothing: reading
--      the list is no step through any one of them, so no inviter learns of it.
--      proved: this session may join that invitation at once (private.mailbox_proved_for), once password_fresh is true as well. inviter_email: the inviter's own proved address beside the name he typed.
--   B. member_accept_invitation(p_member_id): member_accept_invite without its link: the invited, confirmed e-mail, an open invitation not past its end, and
--      the same fresh proof of the mailbox (private.require_mailbox_proof: the mailbox, the new password, the only session). Another person's id, unknown, accepted, cancelled, expired = NOT_FOUND, one
--      answer. The same consequences (private.invite_accepted).
--   C. Both refuse an account with two-step on below its second step (MFA_REQUIRED), as every company RPC does.
-- New: public.my_invitations(), public.member_accept_invitation(uuid) (scripts/rpc-signatures.json 203 -> 205).
set local lock_timeout = '5s';

create function public.my_invitations()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_u auth.users%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not private.mfa_satisfied() then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  select * into v_u from auth.users u where u.id = auth.uid() and u.email_confirmed_at is not null;
  return jsonb_build_object(
    'invitations', (select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'company_name', c.name, 'role', m.role, 'invited_email', m.invited_email,
             'inviter_name', (select coalesce(private.person_name(p.full_name), i.email) from private.member_invite_tokens t
                                join auth.users i on i.id = t.issued_by left join public.profiles p on p.user_id = i.id
                               where t.member_id = m.id and t.result = 'open'),
             'inviter_email', (select i.email from private.member_invite_tokens t join auth.users i on i.id = t.issued_by where t.member_id = m.id and t.result = 'open'),
             'proved', private.mailbox_proved_for(m.id), 'expires_at', m.invite_expires_at) order by m.invite_expires_at desc, m.id), '[]'::jsonb)
        from public.company_members m join public.companies c on c.id = m.company_id
       where lower(m.invited_email) = lower(v_u.email) and m.status = 'invited' and m.user_id is null and m.invite_expires_at > now()
         and not exists (select 1 from public.company_members x where x.company_id = m.company_id and x.user_id = v_u.id)),
    'has_password', private.password_chosen(v_u.id), 'password_fresh', private.password_fresh(), 'password_dropped', private.password_dropped(v_u.id),
    'name', (select private.person_name(p.full_name) from public.profiles p where p.user_id = v_u.id));
end $$;
revoke execute on function public.my_invitations() from public, anon;
grant execute on function public.my_invitations() to authenticated;

create function public.member_accept_invitation(p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_m public.company_members%rowtype;
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not private.mfa_satisfied() then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;

  select * into v_m from public.company_members m
   where m.id = p_member_id
     and m.status = 'invited' and m.user_id is null
     and m.invite_expires_at > now()
     and lower(m.invited_email) = lower((select u.email from auth.users u where u.id = v_uid and u.email_confirmed_at is not null))
   for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if exists (select 1 from public.company_members m
              where m.company_id = v_m.company_id and m.user_id = v_uid) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'user')::text;
  end if;

  perform private.require_mailbox_proof(v_m.id);
  perform set_config('mizan.member_id', v_m.id::text, true);
  update public.company_members m
     set user_id = v_uid, status = 'active', invite_token_hash = null, invite_expires_at = null, accepted_at = now(),
         updated_at = now(), updated_by = v_uid
   where m.id = v_m.id and m.company_id = v_m.company_id;

  return jsonb_build_object('company_id', v_m.company_id, 'member_id', v_m.id, 'branch_id', private.invite_accepted(v_m.company_id, v_m.id, v_uid));
end $$;
revoke execute on function public.member_accept_invitation(uuid) from public, anon;
grant execute on function public.member_accept_invitation(uuid) to authenticated;
