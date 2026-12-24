-- T010, 3: member_invite_preview(p_token, p_code_asked): what the invitation page shows to whoever holds a link (docs/tasks/T010-invite-flow.md §4.2, §4.3).
--
-- Decisions
--   A. The second function anon executes, after public_document_view (000_invariants pins the list). The token alone names the invitation.
--   B. A malformed token and one that was never issued answer alike: {state: 'unknown'}, and nothing is written for them.
--   C. An open link: {state: 'open', company_name, role, invited_email, inviter_name, expires_at, viewer}. Whether the address has an account is NOT said: the
--      page asks everybody for the code of the mailbox first. To the invited person himself (viewer 'invited') it also says, of his own account and session:
--      has_password (one that was chosen), password_dropped (he chose one on another page before the mailbox was proved, and it was not kept), name, proved (private.mailbox_proved_for)
--      and password_fresh (it was set after that): both true, and he may join at once.
--      viewer = none | invited (this session's confirmed e-mail is the invited one) | other | member (an active member of this company already).
--   D. A dead link: {state: 'expired' | 'cancelled' | 'replaced' | 'accepted', company_name} and nothing else. One exception: to an active member of
--      that company an accepted link also says viewer 'member' and company_id, his own company, so that its button leads there.
--   E. It accepts nothing and uses nothing up. The first reading of an open link by anyone but a member of the company stamps invite_opened_at, once
--      (the row's audit shows it). A member who tries the link he copied does not count.
--      Likewise, once each: invite_code_at when the page says it has just asked for a code (p_code_asked), and invite_proved_at when the invited account itself
--      reads the link with its mailbox proved. These three are all an inviter learns of an open invitation (20270124000001, D).
--   F. Limits: a signed-in caller is counted by private.check_request (120 requests a minute for all RPCs). The hook does not count anon, so the
--      function counts itself (rule 'rpc:member_invite_preview'): 3000 readings a minute of one link, by everybody together, one row each. It bounds what a known link can
--      write, and that is all it is for. The app reads for everybody from its own server's address, and without a secret between the two nothing it
--      passes on about a visitor could be told from what a caller invents: so readings are not told apart by address, and a holder of the link who sends
--      fifty a second for as long can still keep the invited person out. That is the network firewall's to stop, not this function's.
-- New: public.member_invite_preview(text, boolean) (scripts/rpc-signatures.json 200 -> 201).
set local lock_timeout = '5s';

insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:member_invite_preview', 'token', 3000, 60);

create function public.member_invite_preview(p_token text, p_code_asked boolean default false)
returns jsonb
language plpgsql volatile security definer set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_uid     uuid := auth.uid();
  v_hash    text;
  v_t       private.member_invite_tokens%rowtype;
  v_m       public.company_members%rowtype;
  v_rule    record;
  v_company text;
  v_state   text;
  v_member  boolean;
  v_viewer  text := 'none';
  v_own     jsonb := '{}'::jsonb;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return jsonb_build_object('state', 'unknown');
  end if;
  v_hash := encode(extensions.digest(p_token, 'sha256'), 'hex');
  select * into v_t from private.member_invite_tokens t where t.token_hash = v_hash;
  if not found then
    return jsonb_build_object('state', 'unknown');
  end if;

  select r.max_hits, r.window_seconds into v_rule from private.rate_limit_rules r where r.scope = 'rpc:member_invite_preview';
  if found then
    perform private.hit('inv:' || left(v_hash, 32), v_rule.max_hits, v_rule.window_seconds);
  end if;

  select c.name into v_company from public.companies c where c.id = v_t.company_id;
  v_member := v_uid is not null and exists (select 1 from public.company_members m
                                             where m.company_id = v_t.company_id and m.user_id = v_uid and m.status = 'active');
  v_state := v_t.result;
  if v_state = 'open' then
    -- the invite's own row decides, as in member_accept_invite
    select * into v_m from public.company_members m
     where m.company_id = v_t.company_id and m.id = v_t.member_id and m.invite_token_hash = v_hash and m.status = 'invited' and m.user_id is null;
    if not found then
      v_state := 'cancelled';
    elsif not coalesce(v_m.invite_expires_at > now(), false) then
      v_state := 'expired';
    end if;
  end if;

  if v_state <> 'open' then
    return jsonb_build_object('state', v_state, 'company_name', v_company)
      || case when v_state = 'accepted' and v_member then jsonb_build_object('viewer', 'member', 'company_id', v_t.company_id) else '{}'::jsonb end;
  end if;

  if v_member then
    v_viewer := 'member';
  elsif v_uid is not null then
    v_viewer := case when exists (select 1 from auth.users u where u.id = v_uid and u.email_confirmed_at is not null
                                     and lower(u.email) = lower(v_m.invited_email)) then 'invited' else 'other' end;
    if v_viewer = 'invited' then
      select jsonb_build_object('has_password', private.password_chosen(u.id), 'proved', private.mailbox_proved_for(v_m.id), 'password_fresh', private.password_fresh(),
                                'password_dropped', private.password_dropped(u.id), 'name', private.person_name(p.full_name))
        into v_own from auth.users u left join public.profiles p on p.user_id = u.id where u.id = v_uid;
    end if;
  end if;

  if v_viewer <> 'member' and (v_m.invite_opened_at is null or (coalesce(p_code_asked, false) and v_m.invite_code_at is null)
                               or (coalesce((v_own ->> 'proved')::boolean, false) and v_m.invite_proved_at is null)) then
    update public.company_members m
       set invite_opened_at = coalesce(m.invite_opened_at, now()),
           invite_code_at   = case when coalesce(p_code_asked, false) then coalesce(m.invite_code_at, now()) else m.invite_code_at end,
           invite_proved_at = case when coalesce((v_own ->> 'proved')::boolean, false) then coalesce(m.invite_proved_at, now()) else m.invite_proved_at end
     where m.id = v_m.id and m.company_id = v_m.company_id and m.invite_token_hash = v_hash;
  end if;

  return jsonb_build_object('state', 'open', 'company_name', v_company, 'role', v_m.role, 'invited_email', v_m.invited_email,
    'inviter_name', (select coalesce(nullif(private.trim_ws(p.full_name), ''), u.email) from auth.users u left join public.profiles p on p.user_id = u.id
                      where u.id = v_t.issued_by),
    'expires_at', v_m.invite_expires_at,
    'viewer', v_viewer) || v_own
    || case when v_member then jsonb_build_object('company_id', v_t.company_id) else '{}'::jsonb end;
end $$;
revoke all on function public.member_invite_preview(text, boolean) from public;
grant execute on function public.member_invite_preview(text, boolean) to anon, authenticated;
