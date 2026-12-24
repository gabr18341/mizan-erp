-- T010, 8: a session that was signed out opens nothing in a company its account has just joined.
--
-- The danger. Whoever joins by an invitation proves the mailbox, chooses a new password, and every OTHER session of the account is signed out before he
-- joins. But the access token of such a session is believed until it runs out (an hour; a week at the most Supabase allows), because nothing asks whether its
-- session still exists. The former holder of a shop's mailbox could thus stand in the company for that hour.
--
-- Decision. private.check_request, which runs before every request of the API, asks it for an account that accepted an invitation within the last seven days: its session
-- must still be there (auth.sessions), else NOT_AUTHENTICATED (401). Nobody else pays for the question, and a token without a session_id is not asked (Supabase Auth
-- writes it into every one).
-- Supabase Storage does not run this hook, so its own table asks the same question: the restrictive policy live_session on storage.objects, for reading, writing and
-- deleting alike, beside mfa_aal2. An hour is still enough for a link to a file that such a session signed BEFORE it was closed: the link names no session.
-- New: private.session_live(), private.require_live_session(), the policy live_session. Redefined: private.check_request.
set local lock_timeout = '5s';

create function private.session_live()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select auth.uid() is null or auth.jwt() ->> 'session_id' is null
      or not exists (select 1 from public.company_members m where m.user_id = auth.uid() and m.accepted_at > now() - interval '7 days')
      or exists (select 1 from auth.sessions s where s.id::text = lower(auth.jwt() ->> 'session_id') and s.user_id = auth.uid());
$$;
revoke all on function private.session_live() from public, anon;
grant execute on function private.session_live() to authenticated;   -- the policy below asks it as the caller; it tells him about his own session only

create policy live_session on storage.objects as restrictive for all to authenticated
  using ((select private.session_live())) with check ((select private.session_live()));

create function private.require_live_session()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.session_live() then
    raise exception using errcode = 'PT401', message = 'NOT_AUTHENTICATED';
  end if;
end $$;
revoke all on function private.require_live_session() from public, anon, authenticated;

-- ================================================================ private.check_request (latest earlier body: 20261126051042_platform_rate_limit.sql)
create or replace function private.check_request()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid   uuid;
  v_path  text;
  v_name  text;
  v_len   text;
  v_rule  record;
begin
/*T10>*/
  perform private.require_live_session();
/*<T10*/
  if coalesce(current_setting('request.method', true), '') <> 'POST' then
    return;
  end if;

  -- payload size (content-length header; ignored when absent or not a plain integer). Writes nothing.
  begin
    v_len := nullif(current_setting('request.headers', true), '')::json ->> 'content-length';
  exception when others then
    v_len := null;
  end;
  if v_len ~ '^[0-9]{1,18}$' and v_len::bigint > 2097152 then
    raise exception using errcode = 'PT413', message = 'PAYLOAD_TOO_LARGE';
  end if;

  -- read-only transaction (STABLE/IMMUTABLE RPC): nothing may be written
  if coalesce(current_setting('transaction_read_only', true), 'off') = 'on' then
    return;
  end if;

  -- internal callers are not limited
  if auth.role() = 'service_role' then
    return;
  end if;

  -- anonymous requests are not counted here (per-token limits in the RPC + Vercel IP rules)
  v_uid := auth.uid();
  if v_uid is null then
    return;
  end if;

  select r.max_hits, r.window_seconds into v_rule
    from private.rate_limit_rules r where r.scope = 'rpc:*';
  if found then
    perform private.hit('u:' || v_uid::text, v_rule.max_hits, v_rule.window_seconds);
  end if;

  -- per-RPC user-keyed rule (exact scope wins over a wildcard)
  v_path := current_setting('request.path', true);
  if v_path like '/rpc/%' then
    v_name := substr(v_path, 6);
    select r.max_hits, r.window_seconds into v_rule
      from private.rate_limit_rules r
     where r.key_type = 'user' and r.scope <> 'rpc:*'
       and ('rpc:' || v_name) like replace(replace(replace(r.scope, '\', '\\'), '_', '\_'), '*', '%')
     order by (r.scope = 'rpc:' || v_name) desc, length(r.scope) desc
     limit 1;
    if found then
      perform private.hit('u:' || v_uid::text || ':' || v_name, v_rule.max_hits, v_rule.window_seconds);
    end if;
  end if;
end $$;
revoke all on function private.check_request() from public;
grant execute on function private.check_request() to anon, authenticated, service_role;
