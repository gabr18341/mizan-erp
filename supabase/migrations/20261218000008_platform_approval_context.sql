-- T003 Task AP: approval tokens bound to the document they approve (owner instruction 2026-12-02; controller ruling R34).
-- Why: a token issued with a manager's PIN was bound to company, permission, approver and requesting user, but not to a document, so a
-- receiver holding a fresh token for transfer A could spend it on transfer B. A token may now carry a CONTEXT {type, id, reason?}
-- and a consumer that passes a context only accepts a token whose stored context is jsonb-equal to it.
-- Live-production constraint: the two approval functions were shipped by 20261125112522_platform_authz.sql, which production has applied.
-- That file is NOT edited; every body below is "the latest earlier body + additions only" (marked `-- AP+`; nothing else differs).
--   1. private.approval_tokens gains `context jsonb` (nullable: every token issued before this migration has none).
--   2. public.approval_request(uuid, uuid, text, text) is NOT touched (same definition, same grants, same snapshot entry): the deployed
--      app calls it with four named arguments through PostgREST and the rpc-signatures guard forbids changing a shipped signature.
--      It stays the LEGACY, context-less issuer. A new public.approval_request_v2(..., p_context jsonb) (context REQUIRED, no default,
--      so no overload ambiguity exists) issues bound tokens. DUPLICATION over factoring, on purpose: the shared part (authorize, PIN
--      check, lockout, token insert) is short, and factoring would mean redefining the live function (its observable behaviour and its
--      order of checks must not move; the tests pin its body by md5).
--   3. private.verify_approval(uuid, jsonb, text) is replaced by verify_approval(uuid, jsonb, text, p_context jsonb default null).
--      The old form is DROPPED (two overloads would make every three-argument call ambiguous); the only consumer today,
--      stock_transfer_receive, calls it by name at run time (PL/pgSQL binds late), and a three-argument call still resolves to the new
--      function. private is not exposed through PostgREST and is not in the rpc-signatures snapshot.
-- Context rules: issue: a JSON object <= 1 KB with string `type` (non-empty), string `id` (uuid text) and optional string `reason`,
-- no other key; anything else => VALIDATION_FAILED {errors:[{field:'context', code:'invalid'}]} (checked BEFORE the PIN, so a malformed
-- request neither counts a PIN failure nor reveals anything). Verify: the token's context must be equal (jsonb) to the consumer's, where
-- "no context" equals "no context": a context-less consumer accepts only context-less (legacy) tokens, a context consumer only the equal
-- one. A mismatch is INVALID_APPROVER exactly like an unknown token (no oracle on which part differed).
-- What happens to a token after a refusal: unchanged from today. verify_approval raises, the caller's transaction rolls back, and the
-- update that sets used_at never ran (and would be rolled back with it), so a refused attempt never consumes the token; only a
-- successful verification followed by a commit does. A refusal AFTER a successful verification (the caller raises later, e.g. the
-- transfer finds the approver does not cover the source branch) rolls back too, including used_at.
-- Audit (new, only when a context is given; the legacy path writes none): 'approval_issued' (approval_request_v2) and 'approval_used'
-- (verify_approval, on success) on table approval_tokens, record = the token's id, payload {approver_member_id, requested_by,
-- permission, context}: ids and the reason only, never the PIN or the token. approval_used is written inside the consumer's
-- transaction, so it exists only if the consumer's work commits.
-- Rate limit: approval_request_v2 gets the same user rule as approval_request (20 per minute); without a row of its own it would fall
-- under rpc:* (120 per minute).

-- ------------------------------------------------------------------ 1. the context column
alter table private.approval_tokens add column context jsonb;

-- ------------------------------------------------------------------ 3. verify_approval (drop the three-argument form first)
drop function private.verify_approval(uuid, jsonb, text);

-- Consumes a token issued by approval_request / approval_request_v2. Raises INVALID_APPROVER on any problem.
create or replace function private.verify_approval(p_company uuid, p_approval jsonb, p_perm text, p_context jsonb default null)  -- AP+: p_context
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_tok text;
  v_t private.approval_tokens%rowtype;
begin
  perform set_config('mizan.approver_id', '', true);
  if p_approval is not null and jsonb_typeof(p_approval) = 'object' then
    v_tok := p_approval ->> 'token';
  end if;
  if v_tok is not null and p_perm is not null and auth.uid() is not null then
    select * into v_t from private.approval_tokens
     where token_hash = encode(extensions.digest(v_tok, 'sha256'), 'hex')
     for update;
    if found
       and v_t.company_id = p_company
       and v_t.permission = p_perm
       and v_t.requested_by = auth.uid()
       and v_t.used_at is null
       and v_t.expires_at > now()
       and v_t.context is not distinct from p_context                                   -- AP+: the token is bound to this document (or to none)
       and exists (select 1 from public.company_members m
                    where m.id = v_t.approver_member_id and m.company_id = p_company
                      and m.status = 'active' and private.role_grants(p_company, m.role, p_perm)) then
      update private.approval_tokens set used_at = now() where id = v_t.id;
      perform set_config('mizan.approver_id', v_t.approver_member_id::text, true);
      if p_context is not null then                                                      -- AP+: audit the use of a bound token
        perform private.audit_event(p_company, 'approval_used', 'approval_tokens', v_t.id, null,
          jsonb_build_object('approver_member_id', v_t.approver_member_id, 'requested_by', v_t.requested_by,
                             'permission', v_t.permission, 'context', v_t.context));
      end if;
      return v_t.approver_member_id;
    end if;
  end if;
  raise exception using errcode = 'P0001', message = 'INVALID_APPROVER';
end $$;

revoke execute on function private.verify_approval(uuid, jsonb, text, jsonb) from public, anon, authenticated;

-- ------------------------------------------------------------------ 2. approval_request_v2
-- Public RPC: public.approval_request + a REQUIRED context (see above). Checks the PIN (never raises on a bad PIN so the failure counter
-- commits) and issues a 120-second single-use token bound to company, permission, the requesting user and the context.
create or replace function public.approval_request_v2(
  p_company_id uuid, p_approver_member_id uuid, p_pin text, p_permission text, p_context jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_approver uuid;
  v_token text;
  v_exp timestamptz := now() + interval '120 seconds';
  v_locked timestamptz;
  v_ok boolean := true;                                                                -- AP+
  v_tid uuid;                                                                          -- AP+
begin
  perform private.authorize(p_company_id, null, null, false);

  -- AP+: the context must be {type: string, id: uuid text, reason?: string}, at most 1 KB, no other key
  if p_context is null or jsonb_typeof(p_context) <> 'object' or octet_length(p_context::text) > 1024 then
    v_ok := false;
  else
    if exists (select 1 from jsonb_object_keys(p_context) k where k not in ('type', 'id', 'reason'))
       or jsonb_typeof(p_context -> 'type') is distinct from 'string' or (p_context ->> 'type') = ''
       or jsonb_typeof(p_context -> 'id') is distinct from 'string'
       or (p_context ? 'reason' and jsonb_typeof(p_context -> 'reason') <> 'string') then
      v_ok := false;
    else
      begin
        perform (p_context ->> 'id')::uuid;
      exception when invalid_text_representation then
        v_ok := false;
      end;
    end if;
  end if;
  if not v_ok then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'context', 'code', 'invalid')))::text;
  end if;

  v_approver := private.check_approval(p_company_id,
    jsonb_build_object('approver_member_id', p_approver_member_id, 'pin', p_pin), p_permission);
  if v_approver is null then
    select m.pin_locked_until into v_locked from public.company_members m
     where m.id = p_approver_member_id and m.company_id = p_company_id and m.pin_locked_until > now();
    return jsonb_build_object('ok', false, 'code', 'INVALID_APPROVER')
        || case when v_locked is not null then jsonb_build_object('locked_until', v_locked) else '{}'::jsonb end;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into private.approval_tokens (token_hash, company_id, approver_member_id, permission, requested_by, expires_at, context)  -- AP+: context
  values (encode(extensions.digest(v_token, 'sha256'), 'hex'), p_company_id, v_approver, p_permission, auth.uid(), v_exp, p_context)
  returning id into v_tid;                                                             -- AP+
  perform set_config('mizan.approver_id', '', true);
  perform private.audit_event(p_company_id, 'approval_issued', 'approval_tokens', v_tid, null,        -- AP+: audit the issue
    jsonb_build_object('approver_member_id', v_approver, 'requested_by', auth.uid(),
                       'permission', p_permission, 'context', p_context));
  return jsonb_build_object('ok', true, 'approval_token', v_token, 'expires_at', v_exp);
end $$;

revoke execute on function public.approval_request_v2(uuid, uuid, text, text, jsonb) from public, anon;
grant execute on function public.approval_request_v2(uuid, uuid, text, text, jsonb) to authenticated;

-- ------------------------------------------------------------------ rate limit (same rule as approval_request)
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:approval_request_v2', 'user', 20, 60);
