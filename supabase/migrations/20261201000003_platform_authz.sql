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

  if not private.role_grants(p_company, v_role, p_perm) then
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

-- Non-raising core. Returns the approver member id, or null on any failure. Failed PIN attempts
-- are counted (5 => locked 5 minutes) and PERSIST with the caller's transaction, because this
-- function does not raise. private.verify_approval is the raising wrapper (see its comment).
create or replace function private.check_approval(p_company uuid, p_approval jsonb, p_perm text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_pin text;
  v_m public.company_members%rowtype;
begin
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

-- Raising wrapper required by the RPC contract. NOTE: raising aborts the statement/transaction,
-- so a failed attempt's counter increment made inside this call is rolled back with it. Callers
-- that need the counter to persist must call check_approval and decide how to report failure.
create or replace function private.verify_approval(p_company uuid, p_approval jsonb, p_perm text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_approver uuid;
begin
  v_approver := private.check_approval(p_company, p_approval, p_perm);
  if v_approver is null then
    raise exception using errcode = 'P0001', message = 'INVALID_APPROVER';
  end if;
  return v_approver;
end $$;

revoke execute on all functions in schema private, audit from public, anon, authenticated;
