-- Convention: trailing revokes target only this migration's functions; never blanket-revoke private
-- (it would remove the RLS helper grants from Task 4).
-- Task 6: request rate limiting in Postgres (TRD 07 §1.2-1.5). PostgREST calls
-- private.check_request() before every request (db-pre-request hook).
--
-- What the hook does: only POST requests are inspected. It
--   1. rejects bodies > 2 MB by content-length (sqlstate PT413 => HTTP 413); chunked bodies without a
--      content-length header skip this check (the gateway limit applies);
--   2. returns without writing when the transaction is READ ONLY (PostgREST runs POST /rpc to
--      STABLE/IMMUTABLE functions read-only; a counter insert would fail with 25006). Rate-limited RPCs
--      must therefore be VOLATILE (invariant 13 enforces this);
--   3. returns for service_role (internal callers) and for anonymous requests (auth.uid() is null):
--      anonymous protection is the per-token limit inside public_document_view (T004) plus the
--      Vercel IP firewall (TRD 07 §1.6);
--   4. counts the request per user ('u:<uid>') against rule 'rpc:*', and, for /rpc/<name>, also
--      'u:<uid>:<name>' against the best matching user-keyed rule (exact scope beats a wildcard such as
--      'rpc:report_*').
-- Rules keyed by company/terminal/token/ip are NOT enforced by the hook (it does not parse bodies);
-- the RPCs that own them call private.hit() themselves.
--
-- Counting is append-only and lock-free (private.rate_hits: one row per hit, sliding window counted with
-- count(*)), so concurrent POSTs of one user never serialize on a counter row. Under concurrency a few
-- extra requests may be admitted; that is accepted.
--
-- KNOWN LIMITATION: the hook runs in the same transaction as the RPC. If the RPC later raises, the
-- hit rows roll back, so the per-request limit counts only requests that succeed. Brute-force paths must
-- use non-raising designs (e.g. approval_request locks the approver per TRD 01 §8 and returns a result
-- instead of raising) or the Vercel IP firewall.

-- ------------------------------------------------------------------ tables

-- Hits are disposable: unlogged (no WAL), truncated on crash recovery.
create unlogged table private.rate_hits (
  key    text        not null,
  hit_at timestamptz not null default clock_timestamp()
);
create index rate_hits_key_hit_at_idx on private.rate_hits (key, hit_at);

-- Configuration: a regular (logged) table, because it is seeded by this migration and must survive a crash.
create table private.rate_limit_rules (
  scope          text primary key,
  key_type       text not null check (key_type in ('user', 'company', 'terminal', 'token', 'ip')),
  max_hits       int  not null check (max_hits > 0),
  window_seconds int  not null check (window_seconds between 1 and 3600)
);

revoke all on private.rate_hits from public, anon, authenticated;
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

-- Sliding window over private.rate_hits. Raises PT429 / RATE_LIMITED with detail {"retry_after": seconds}
-- once more than p_max hits of p_key fall within the last p_window seconds.
create or replace function private.hit(p_key text, p_max int, p_window int)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_count int;
  v_min   timestamptz;
begin
  if p_key is null or p_max is null or p_max < 1 or p_window is null or p_window not between 1 and 3600 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED';
  end if;

  insert into private.rate_hits (key) values (p_key);

  select count(*), min(h.hit_at) into v_count, v_min
    from private.rate_hits h
   where h.key = p_key and h.hit_at > now() - p_window * interval '1 second';

  -- probabilistic bounded cleanup (1% of calls), no pg_cron needed
  if random() < 0.01 then
    delete from private.rate_hits
     where ctid = any (array(select r.ctid from private.rate_hits r
                              where r.hit_at < now() - interval '1 hour'
                              limit 1000 for update skip locked));
  end if;

  if v_count > p_max then
    raise exception using errcode = 'PT429', message = 'RATE_LIMITED',
      detail = json_build_object('retry_after',
                 greatest(1, least(p_window,
                   ceil(p_window - extract(epoch from (now() - v_min)))::int)))::text;
  end if;
end $$;

-- ------------------------------------------------------------------ hook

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

-- ------------------------------------------------------------------ grants (only this migration's functions)

revoke all on function private.hit(text, int, int) from public, anon, authenticated;
revoke all on function private.check_request() from public;
grant usage on schema private to anon;   -- authenticated already has it (Task 4); needed to resolve the hook
grant usage on schema private to service_role;
grant execute on function private.check_request() to anon, authenticated, service_role;

alter role authenticator set pgrst.db_pre_request = 'private.check_request';
notify pgrst, 'reload config';
