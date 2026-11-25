-- Task 3: authorization functions (TRD 01 §4, TRD 03 §1).
-- Every RPC calls private.authorize first. Identity comes from auth.uid() (JWT claims), never
-- from current_user. All functions are security definer (they read tables RLS will hide) with an
-- empty search_path and fully-qualified names; execute is revoked from API roles at the end.

alter table public.company_members
  add column pin_failed_count int not null default 0,
  add column pin_locked_until timestamptz;

-- ------------------------------------------------------------------ helpers (read-only)

-- Does a role hold a permission in a company? Role grant, then the company override wins.
create or replace function private.role_grants(p_company uuid, p_role text, p_perm text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select o.granted from public.company_role_overrides o
      where o.company_id = p_company and o.role_code = p_role and o.permission = p_perm),
    exists (select 1 from public.role_permissions rp
             where rp.role_code = p_role and rp.permission = p_perm),
    false);
$$;

create or replace function private.is_member(p_company uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.company_members m
     where m.company_id = p_company and m.user_id = auth.uid() and m.status = 'active');
$$;

-- null branch = company-level row: any active member may see it.
create or replace function private.can_access_branch(p_company uuid, p_branch uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.company_members m
     where m.company_id = p_company and m.user_id = auth.uid() and m.status = 'active'
       and (p_branch is null
            or (exists (select 1 from public.branches b
                         where b.company_id = p_company and b.id = p_branch)
                and (m.all_branches
                     or exists (select 1 from public.member_branches mb
                                 where mb.company_id = p_company and mb.member_id = m.id
                                   and mb.branch_id = p_branch)))));
$$;

create or replace function private.has_permission(p_company uuid, p_perm text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select private.role_grants(p_company, m.role, p_perm)
       from public.company_members m
      where m.company_id = p_company and m.user_id = auth.uid() and m.status = 'active'),
    false);
$$;

-- trial: trial_ends_at + 3 days; active/past_due: coalesce(subscription_ends_at, trial_ends_at) + 3 days.
create or replace function private.company_write_allowed(p_company uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select case c.status
              when 'trial' then c.trial_ends_at + interval '3 days' > now()
              when 'active' then coalesce(c.subscription_ends_at, c.trial_ends_at) + interval '3 days' > now()
              when 'past_due' then coalesce(c.subscription_ends_at, c.trial_ends_at) + interval '3 days' > now()
              else false
            end
       from public.companies c where c.id = p_company),
    false);
$$;

-- ------------------------------------------------------------------ authorize

create or replace function private.authorize(
  p_company uuid, p_perm text, p_branch uuid default null, p_write boolean default true)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_role text;
  v_all boolean;
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  select m.id, m.role, m.all_branches into v_member, v_role, v_all
    from public.company_members m
   where m.company_id = p_company and m.user_id = v_uid and m.status = 'active';
  if v_member is null then
    raise exception using errcode = 'P0001', message = 'NOT_A_MEMBER';
  end if;

  -- p_perm null = membership-only check (used by approval_request)
  if p_perm is not null and not private.role_grants(p_company, v_role, p_perm) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', p_perm)::text;
  end if;

  if p_branch is not null then
    if not (exists (select 1 from public.branches b where b.company_id = p_company and b.id = p_branch)
            and (v_all or exists (select 1 from public.member_branches mb
                                   where mb.company_id = p_company and mb.member_id = v_member
                                     and mb.branch_id = p_branch))) then
      raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
    end if;
  end if;

  if p_write and not private.company_write_allowed(p_company) then
    raise exception using errcode = 'P0001', message = 'SUBSCRIPTION_READ_ONLY';
  end if;

  perform set_config('mizan.member_id', v_member::text, true);
  return v_member;
end $$;

-- ------------------------------------------------------------------ approvals
-- Why tokens: every action RPC raises on failure, which rolls back any PIN-failure counter written
-- in the same transaction. So the PIN is checked ONLY in public.approval_request, which never
-- raises on a bad PIN (the counter commits), and returns a short-lived single-use token. Action
-- RPCs then call private.verify_approval({"token": ...}), which never looks at a PIN.

create table private.approval_tokens (
  id                 uuid primary key default gen_random_uuid(),
  token_hash         text not null unique,
  company_id         uuid not null references public.companies (id) on delete restrict,
  approver_member_id uuid not null,
  permission         text not null,
  requested_by       uuid not null,
  expires_at         timestamptz not null,
  used_at            timestamptz,
  created_at         timestamptz not null default now(),
  foreign key (company_id, approver_member_id)
    references public.company_members (company_id, id) on delete restrict
);
create index approval_tokens_company_approver_idx on private.approval_tokens (company_id, approver_member_id);
revoke all on private.approval_tokens from public, anon, authenticated;

-- Non-raising PIN checker (used only by approval_request). Returns the approver member id or null.
-- Counting/locking persists with the caller's transaction because nothing here raises.
create or replace function private.check_approval(p_company uuid, p_approval jsonb, p_perm text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_pin text;
  v_m public.company_members%rowtype;
begin
  perform set_config('mizan.approver_id', '', true);
  if p_approval is null or jsonb_typeof(p_approval) <> 'object' then
    return null;
  end if;
  begin
    v_id := (p_approval ->> 'approver_member_id')::uuid;
  exception when others then
    return null;
  end;
  v_pin := p_approval ->> 'pin';
  if v_id is null or v_pin is null or p_perm is null then
    return null;
  end if;

  select * into v_m from public.company_members
   where id = v_id and company_id = p_company and status = 'active'
   for update;
  if not found or v_m.pin_hash is null or not private.role_grants(p_company, v_m.role, p_perm) then
    return null;
  end if;

  -- while locked: always refuse, do not count, do not extend
  if v_m.pin_locked_until is not null and v_m.pin_locked_until > now() then
    return null;
  end if;

  if extensions.crypt(v_pin, v_m.pin_hash) = v_m.pin_hash then
    if v_m.pin_failed_count <> 0 or v_m.pin_locked_until is not null then
      update public.company_members set pin_failed_count = 0, pin_locked_until = null where id = v_m.id;
    end if;
    perform set_config('mizan.approver_id', v_m.id::text, true);
    return v_m.id;
  end if;

  if v_m.pin_failed_count + 1 >= 5 then
    update public.company_members
       set pin_failed_count = 0, pin_locked_until = now() + interval '5 minutes' where id = v_m.id;
  else
    update public.company_members
       set pin_failed_count = v_m.pin_failed_count + 1, pin_locked_until = null where id = v_m.id;
  end if;
  return null;
end $$;

-- Consumes a token issued by approval_request. Raises INVALID_APPROVER on any problem.
create or replace function private.verify_approval(p_company uuid, p_approval jsonb, p_perm text)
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
       and exists (select 1 from public.company_members m
                    where m.id = v_t.approver_member_id and m.company_id = p_company
                      and m.status = 'active' and private.role_grants(p_company, m.role, p_perm)) then
      update private.approval_tokens set used_at = now() where id = v_t.id;
      perform set_config('mizan.approver_id', v_t.approver_member_id::text, true);
      return v_t.approver_member_id;
    end if;
  end if;
  raise exception using errcode = 'P0001', message = 'INVALID_APPROVER';
end $$;

-- Public RPC: checks the PIN (never raises on a bad PIN so the failure counter commits) and issues
-- a 120-second single-use token bound to company, permission and the requesting user.
create or replace function public.approval_request(
  p_company_id uuid, p_approver_member_id uuid, p_pin text, p_permission text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_approver uuid;
  v_token text;
  v_exp timestamptz := now() + interval '120 seconds';
  v_locked timestamptz;
begin
  perform private.authorize(p_company_id, null, null, false);

  v_approver := private.check_approval(p_company_id,
    jsonb_build_object('approver_member_id', p_approver_member_id, 'pin', p_pin), p_permission);
  if v_approver is null then
    select m.pin_locked_until into v_locked from public.company_members m
     where m.id = p_approver_member_id and m.company_id = p_company_id and m.pin_locked_until > now();
    return jsonb_build_object('ok', false, 'code', 'INVALID_APPROVER')
        || case when v_locked is not null then jsonb_build_object('locked_until', v_locked) else '{}'::jsonb end;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into private.approval_tokens (token_hash, company_id, approver_member_id, permission, requested_by, expires_at)
  values (encode(extensions.digest(v_token, 'sha256'), 'hex'), p_company_id, v_approver, p_permission, auth.uid(), v_exp);
  perform set_config('mizan.approver_id', '', true);
  return jsonb_build_object('ok', true, 'approval_token', v_token, 'expires_at', v_exp);
end $$;

revoke execute on function public.approval_request(uuid, uuid, text, text) from public, anon;
grant execute on function public.approval_request(uuid, uuid, text, text) to authenticated;

revoke execute on all functions in schema private, audit from public, anon, authenticated;
