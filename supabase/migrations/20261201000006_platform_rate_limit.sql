-- Convention: trailing revokes target only this migration's functions; never blanket-revoke private
-- (it would remove the RLS helper grants from Task 4).
-- Task 6: request rate limiting in Postgres (TRD 07 §1.2-1.5). PostgREST calls
-- private.check_request() before every request (db-pre-request hook).
--
-- What the hook does: only POST requests are inspected (GET/HEAD run in a read-only transaction and
-- cannot write counters). It rejects bodies > 2 MB (sqlstate PT413 => HTTP 413), counts the request
-- per user ('u:<uid>', 'anon' for anonymous callers) against rule 'rpc:*', and, for /rpc/<name>,
-- additionally counts 'u:<uid>:<name>' against a matching user-keyed rule (exact 'rpc:<name>' or a
-- wildcard such as 'rpc:report_*'). Rules keyed by company/terminal/token/ip are NOT enforced by the
-- hook (it does not parse bodies); the RPCs that own them call private.hit() themselves.
--
-- KNOWN LIMITATION: the hook runs in the same transaction as the RPC. If the RPC later raises, the
-- counter increments roll back, so the per-request limit counts only requests that succeed.
-- Brute-force paths must therefore use non-raising designs (e.g. approval_request locks the approver
-- per TRD 01 §8 and returns a result instead of raising) or the Vercel IP firewall (TRD 07 §1.6).
--
-- Anonymous POSTs share the single key 'anon' under 'rpc:*' (120/min across ALL anonymous callers):
-- deliberately coarse; per-token limits for public_document_view live inside that RPC (private.hit)
-- and per-IP limits in Vercel Firewall. A separate anon rule can be added later without code changes
-- only by extending check_request, so it is not seeded here.

-- ------------------------------------------------------------------ tables

-- Counters are disposable: unlogged (no WAL), truncated on crash recovery.
create unlogged table private.rate_counters (
  key          text        not null,
  window_start timestamptz not null,
  hits         int         not null,
  primary key (key, window_start)
);

-- Configuration: a regular (logged) table, because it is seeded by this migration and must survive a crash.
create table private.rate_limit_rules (
  scope          text primary key,
  key_type       text not null check (key_type in ('user', 'company', 'terminal', 'token', 'ip')),
  max_hits       int  not null check (max_hits > 0),
  window_seconds int  not null check (window_seconds between 1 and 3600)
);

revoke all on private.rate_counters from public, anon, authenticated;
revoke all on private.rate_limit_rules from public, anon, authenticated;

insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values
  ('rpc:*',                    'user',     120, 60),
  ('rpc:pos_sync',             'terminal',  30, 60),
  ('rpc:pos_bootstrap',        'terminal',   6, 3600),
  ('rpc:report_*',             'user',      30, 60),
  ('rpc:import_*_apply',       'company',   10, 3600),
  ('rpc:member_invite',        'company',   30, 3600),
  ('rpc:public_document_view', 'token',    120, 60),
  ('rpc:member_set_pin',       'user',       5, 3600),
  ('rpc:exchange_rate_set',    'company',   60, 3600),
  ('rpc:approval_request',     'user',      20, 60);

-- ------------------------------------------------------------------ hit

-- Fixed-window counter. Raises PT429 / RATE_LIMITED with detail {"retry_after": seconds} past p_max.
create or replace function private.hit(p_key text, p_max int, p_window int)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_start timestamptz;
  v_hits  int;
begin
  if p_window is null or p_window < 1 then
    raise exception using errcode = 'P0001', message = 'INVALID_RATE_WINDOW';
  end if;
  v_start := date_bin(make_interval(secs => p_window), now(), timestamptz 'epoch');

  insert into private.rate_counters as c (key, window_start, hits)
  values (p_key, v_start, 1)
  on conflict (key, window_start) do update set hits = c.hits + 1
  returning c.hits into v_hits;

  -- probabilistic cleanup (1% of calls), no pg_cron needed
  if random() < 0.01 then
    delete from private.rate_counters
     where window_start < now() - greatest(interval '1 hour', make_interval(secs => 2 * p_window));
  end if;

  if v_hits > p_max then
    raise exception using errcode = 'PT429', message = 'RATE_LIMITED',
      detail = json_build_object('retry_after',
                 greatest(1, ceil(extract(epoch from (v_start + make_interval(secs => p_window) - now())))::int))::text;
  end if;
end $$;

-- ------------------------------------------------------------------ hook

create or replace function private.check_request()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_key     text;
  v_path    text := current_setting('request.path', true);
  v_name    text;
  v_len     text;
  v_rule    record;
begin
  if coalesce(current_setting('request.method', true), '') <> 'POST' then
    return;
  end if;

  -- payload size (content-length header; ignored when absent or not a plain integer)
  begin
    v_len := nullif(current_setting('request.headers', true), '')::json ->> 'content-length';
  exception when others then
    v_len := null;
  end;
  if v_len ~ '^[0-9]{1,18}$' and v_len::bigint > 2097152 then
    raise exception using errcode = 'PT413', message = 'PAYLOAD_TOO_LARGE';
  end if;

  v_key := case when v_uid is null then 'anon' else 'u:' || v_uid::text end;

  select r.max_hits, r.window_seconds into v_rule
    from private.rate_limit_rules r where r.scope = 'rpc:*';
  if found then
    perform private.hit(v_key, v_rule.max_hits, v_rule.window_seconds);
  end if;

  -- per-RPC user-keyed rule (exact scope wins over a wildcard)
  if v_uid is not null and v_path like '/rpc/%' then
    v_name := substr(v_path, 6);
    select r.max_hits, r.window_seconds into v_rule
      from private.rate_limit_rules r
     where r.key_type = 'user' and r.scope <> 'rpc:*'
       and ('rpc:' || v_name) like replace(replace(replace(r.scope, '\', '\\'), '_', '\_'), '*', '%')
     order by (r.scope = 'rpc:' || v_name) desc, length(r.scope) desc
     limit 1;
    if found then
      perform private.hit(v_key || ':' || v_name, v_rule.max_hits, v_rule.window_seconds);
    end if;
  end if;
end $$;

-- ------------------------------------------------------------------ grants (only this migration's functions)

revoke all on function private.hit(text, int, int) from public, anon, authenticated;
revoke all on function private.check_request() from public;
grant usage on schema private to anon;   -- authenticated already has it (Task 4); needed to resolve the hook
grant execute on function private.check_request() to anon, authenticated;

alter role authenticator set pgrst.db_pre_request = 'private.check_request';
notify pgrst, 'reload config';
