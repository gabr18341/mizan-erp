-- T010, 3: member_invite_preview(p_token): what the invitation page shows to whoever holds a link (docs/tasks/T010-invite-flow.md §4.2, §4.3).
--
-- Decisions
--   A. The second function anon executes, after public_document_view (000_invariants pins the list). The token alone names the invitation.
--   B. A malformed token and one that was never issued answer alike: {state: 'unknown'}, and nothing is written for them.
--   C. An open link: {state: 'open', company_name, role, invited_email, inviter_name, expires_at, has_account, viewer}. has_account = an account of
--      this e-mail that is confirmed AND has a password: only that one is asked for its password. An address whose sign-up was never confirmed
--      (abandoned, or begun by somebody else) and an account without a password both answer false: the page proves the mailbox by a code. Which of
--      them it is, a holder of the link is not told. To the invited person himself (viewer 'invited') it also says has_password and name, his own.
--      viewer = none | invited (this session's confirmed e-mail is the invited one) | other | member (an active member of this company already).
--   D. A dead link: {state: 'expired' | 'cancelled' | 'replaced' | 'accepted', company_name} and nothing else. One exception: to an active member of
--      that company an accepted link also says viewer 'member' and company_id, his own company, so that its button leads there.
--   E. It accepts nothing and uses nothing up. The first reading of an open link by anyone but a member of the company stamps invite_opened_at, once
--      (the row's audit shows it). A member who tries the link he copied does not count.
--   F. Limits: a signed-in caller is counted by private.check_request (120 requests a minute for all RPCs). The hook does not count anon, so the
--      function counts itself: 60 readings a minute of one link by one address (rule 'rpc:member_invite_preview'; the key holds a part of the
--      link's hash and a digest of both, so it shows neither). So whoever else holds the link cannot use up the invited person's.
--      The address is the one the app passes on (x-mizan-visitor, for its server calls for everybody) or the gateway's; a caller who invents one
--      only spares himself his own limit.
--      A token has 256 random bits: guessing is not a threat, and floods meet the firewall per address, as for the share links.
-- New: public.member_invite_preview(text) (scripts/rpc-signatures.json 200 -> 201).
set local lock_timeout = '5s';

insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:member_invite_preview', 'token', 60, 60);

create function public.member_invite_preview(p_token text)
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
  v_from    text;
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
    begin
      select coalesce(nullif(h ->> 'x-mizan-visitor', ''), nullif(h ->> 'cf-connecting-ip', ''), nullif(h ->> 'x-forwarded-for', ''), '') into v_from
        from (select nullif(current_setting('request.headers', true), '')::jsonb as h) x;
    exception when others then
      v_from := null;
    end;
    perform private.hit('inv:' || left(v_hash, 32) || ':' || left(md5(v_hash || coalesce(v_from, '')), 12), v_rule.max_hits, v_rule.window_seconds);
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
      select jsonb_build_object('has_password', coalesce(u.encrypted_password, '') <> '',
                                'name', coalesce(private.person_name(p.full_name), private.person_name(u.raw_user_meta_data ->> 'full_name')))
        into v_own from auth.users u left join public.profiles p on p.user_id = u.id where u.id = v_uid;
    end if;
  end if;

  if v_viewer <> 'member' and v_m.invite_opened_at is null then
    update public.company_members m set invite_opened_at = now()
     where m.id = v_m.id and m.company_id = v_m.company_id and m.invite_token_hash = v_hash and m.invite_opened_at is null;
  end if;

  return jsonb_build_object('state', 'open', 'company_name', v_company, 'role', v_m.role, 'invited_email', v_m.invited_email,
    'inviter_name', (select coalesce(nullif(private.trim_ws(p.full_name), ''), u.email) from auth.users u left join public.profiles p on p.user_id = u.id
                      where u.id = v_t.issued_by),
    'expires_at', v_m.invite_expires_at,
    'has_account', exists (select 1 from auth.users u where lower(u.email) = lower(v_m.invited_email) and u.email_confirmed_at is not null
                             and coalesce(u.encrypted_password, '') <> ''),
    'viewer', v_viewer) || v_own
    || case when v_member then jsonb_build_object('company_id', v_t.company_id) else '{}'::jsonb end;
end $$;
revoke all on function public.member_invite_preview(text) from public;
grant execute on function public.member_invite_preview(text) to anon, authenticated;
