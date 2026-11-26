-- Task 8: settings, branches, warehouses, members and role-override RPCs (TRD 03 §3, PRD 01).
-- Every RPC filters by p_company_id explicitly (security definer bypasses RLS) and calls
-- private.authorize first, except member_accept_invite (caller has no membership yet).

-- ---------------------------------------------------------------- invite columns
-- Never granted to authenticated: company_members has column-level select grants, and
-- columns added later are invisible to API roles until granted explicitly. Do not grant these.
alter table public.company_members
  add column invite_token_hash text,
  add column invite_expires_at timestamptz;
create unique index company_members_invite_token_uq
  on public.company_members (invite_token_hash) where invite_token_hash is not null;

-- ================================================================ company_update_settings
create or replace function public.company_update_settings(p_company_id uuid, p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_clean jsonb := '{}'::jsonb;
  v_key text;
  v_val jsonb;
  v_ok boolean;
  v_modules constant text[] := array['accounting', 'inventory', 'sales', 'pos', 'purchases', 'hr', 'reports'];
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_settings is null or jsonb_typeof(p_settings) <> 'object' or p_settings = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'settings', 'code', 'invalid')))::text;
  end if;

  for v_key, v_val in select e.key, e.value from jsonb_each(p_settings) e loop
    if v_key = 'hidden_modules' then
      if jsonb_typeof(v_val) = 'array'
         and not exists (select 1 from jsonb_array_elements(v_val) x
                          where jsonb_typeof(x) <> 'string' or (x #>> '{}') <> all (v_modules)) then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'price_rounding_step' then
      v_ok := case when jsonb_typeof(v_val) = 'number'
                   then (v_val #>> '{}')::numeric between 0 and 1000000 else false end;
      if v_ok then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'invoice_footer' then
      if jsonb_typeof(v_val) = 'string' and char_length(v_val #>> '{}') <= 500 then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'print_lang' then
      if jsonb_typeof(v_val) = 'string' and (v_val #>> '{}') in ('ar', 'en') then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'logo_path' then
      if jsonb_typeof(v_val) = 'string'
         and left(v_val #>> '{}', char_length(p_company_id::text) + 1) = p_company_id::text || '/'
         and char_length(v_val #>> '{}') <= 300
         and position('..' in (v_val #>> '{}')) = 0 then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  update public.companies c
     set settings = c.settings || v_clean,
         logo_path = case when v_clean ? 'logo_path' then v_clean ->> 'logo_path' else c.logo_path end,
         updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id
  returning c.settings into v_result;

  return jsonb_build_object('settings', v_result);
end $$;

-- ================================================================ branch_upsert
create or replace function public.branch_upsert(p_company_id uuid, p_branch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.branches%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_address text;
  v_phone text;
  v_active boolean;
  v_max int;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_branch is null or jsonb_typeof(p_branch) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch', 'code', 'invalid')))::text;
  end if;

  if p_branch ? 'id' then
    begin
      if jsonb_typeof(p_branch -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_branch ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.branches b where b.id = v_id and b.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- code
  if p_branch ? 'code' or v_id is null then
    if jsonb_typeof(p_branch -> 'code') = 'string'
       and (p_branch ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_branch ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  -- name_ar
  if p_branch ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_branch -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_branch ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- optional text fields (json null clears)
  if p_branch ? 'name_en' then
    if jsonb_typeof(p_branch -> 'name_en') = 'string' and char_length(p_branch ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_branch ->> 'name_en'), '');
    elsif jsonb_typeof(p_branch -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'address' then
    if jsonb_typeof(p_branch -> 'address') = 'string' and char_length(p_branch ->> 'address') <= 300 then
      v_address := nullif(btrim(p_branch ->> 'address'), '');
    elsif jsonb_typeof(p_branch -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'phone' then
    if jsonb_typeof(p_branch -> 'phone') = 'string' and char_length(p_branch ->> 'phone') <= 40 then
      v_phone := nullif(btrim(p_branch ->> 'phone'), '');
    elsif jsonb_typeof(p_branch -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'is_active' then
    if jsonb_typeof(p_branch -> 'is_active') = 'boolean' then
      v_active := (p_branch ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise branch creation/activation per company so the limit cannot be raced
  select c.max_branches into v_max from public.companies c where c.id = p_company_id for update;

  if v_code is not null
     and exists (select 1 from public.branches b
                  where b.company_id = p_company_id and b.code = v_code and b.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if v_id is null then
    -- the branch's default sales warehouse reuses the code, and warehouse codes are company-unique
    if exists (select 1 from public.warehouses w where w.company_id = p_company_id and w.code = v_code) then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'code')::text;
    end if;
    if coalesce(v_active, true)
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;

    v_id := gen_random_uuid();
    insert into public.branches (id, company_id, code, name_ar, name_en, address, phone, is_active, created_by)
    values (v_id, p_company_id, v_code, v_name_ar, v_name_en, v_address, v_phone, coalesce(v_active, true), auth.uid());
    insert into public.warehouses (company_id, branch_id, code, name_ar, name_en, kind, is_default_sales, created_by)
    values (p_company_id, v_id, v_code, v_name_ar, v_name_en, 'normal', true, auth.uid());
  else
    if v_active is true and not v_cur.is_active
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;
    update public.branches b
       set code = coalesce(v_code, b.code),
           name_ar = coalesce(v_name_ar, b.name_ar),
           name_en = case when p_branch ? 'name_en' then v_name_en else b.name_en end,
           address = case when p_branch ? 'address' then v_address else b.address end,
           phone = case when p_branch ? 'phone' then v_phone else b.phone end,
           is_active = coalesce(v_active, b.is_active),
           updated_at = now(), updated_by = auth.uid()
     where b.id = v_id and b.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ warehouse_upsert
create or replace function public.warehouse_upsert(p_company_id uuid, p_warehouse jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_cur public.warehouses%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_default boolean;
  v_active boolean;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_warehouse is null or jsonb_typeof(p_warehouse) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'warehouse', 'code', 'invalid')))::text;
  end if;

  if p_warehouse ? 'id' then
    begin
      if jsonb_typeof(p_warehouse -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_warehouse ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if p_warehouse ? 'branch_id' or v_id is null then
    begin
      if jsonb_typeof(p_warehouse -> 'branch_id') <> 'string' then raise exception 'x'; end if;
      v_branch := (p_warehouse ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  end if;

  if p_warehouse ? 'code' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'code') = 'string'
       and (p_warehouse ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_warehouse ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_warehouse ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_en' then
    if jsonb_typeof(p_warehouse -> 'name_en') = 'string' and char_length(p_warehouse ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_warehouse ->> 'name_en'), '');
    elsif jsonb_typeof(p_warehouse -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_default_sales' then
    if jsonb_typeof(p_warehouse -> 'is_default_sales') = 'boolean' then
      v_default := (p_warehouse ->> 'is_default_sales')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default_sales', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_active' then
    if jsonb_typeof(p_warehouse -> 'is_active') = 'boolean' then
      v_active := (p_warehouse ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_cur from public.warehouses w where w.id = v_id and w.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.kind <> 'normal' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'kind', 'code', 'transit')))::text;
    end if;
    if v_branch is null and not (p_warehouse ? 'branch_id') then
      v_branch := v_cur.branch_id;
    end if;
    if v_branch is distinct from v_cur.branch_id then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'branch_id', 'code', 'immutable')))::text;
    end if;
  end if;

  -- branch scope (BRANCH_OUT_OF_SCOPE also covers a branch of another company)
  perform private.authorize(p_company_id, 'settings.manage', v_branch);

  if v_code is not null
     and exists (select 1 from public.warehouses w
                  where w.company_id = p_company_id and w.code = v_code and w.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if coalesce(v_active, case when v_id is null then true else v_cur.is_active end) is false
     and coalesce(v_default, case when v_id is null then false else v_cur.is_default_sales end) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'inactive')))::text;
  end if;

  if v_default is true then
    update public.warehouses w
       set is_default_sales = false, updated_at = now(), updated_by = auth.uid()
     where w.company_id = p_company_id and w.branch_id = v_branch and w.is_default_sales
       and w.id is distinct from v_id;
  end if;

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.warehouses (id, company_id, branch_id, code, name_ar, name_en, kind,
                                   is_default_sales, is_active, created_by)
    values (v_id, p_company_id, v_branch, v_code, v_name_ar, v_name_en, 'normal',
            coalesce(v_default, false), coalesce(v_active, true), auth.uid());
  else
    update public.warehouses w
       set code = coalesce(v_code, w.code),
           name_ar = coalesce(v_name_ar, w.name_ar),
           name_en = case when p_warehouse ? 'name_en' then v_name_en else w.name_en end,
           is_default_sales = coalesce(v_default, w.is_default_sales),
           is_active = coalesce(v_active, w.is_active),
           updated_at = now(), updated_by = auth.uid()
     where w.id = v_id and w.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ member_invite
create or replace function public.member_invite(
  p_company_id uuid, p_email text, p_role text, p_branch_ids uuid[])
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_email text;
  v_branches uuid[];
  v_all boolean;
  v_token text;
  v_exp timestamptz := now() + interval '7 days';
  v_open public.company_members%rowtype;
  v_member uuid;
  v_has_open boolean;
begin
  perform private.authorize(p_company_id, 'members.manage');
  perform private.hit('c:' || p_company_id::text || ':invite', 30, 3600);

  v_email := lower(btrim(coalesce(p_email, '')));
  if char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    v_errors := v_errors || jsonb_build_object('field', 'email', 'code', 'invalid');
  end if;

  if p_role is null or p_role = 'owner'
     or not exists (select 1 from public.roles r where r.code = p_role) then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  end if;

  select coalesce(array_agg(distinct x), '{}'::uuid[]) into v_branches
    from unnest(coalesce(p_branch_ids, '{}'::uuid[])) x;
  if cardinality(v_branches) > 0
     and (select count(*) from public.branches b
           where b.company_id = p_company_id and b.id = any (v_branches)) <> cardinality(v_branches) then
    v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
  elsif cardinality(v_branches) = 0
        and p_role is not null and p_role not in ('owner', 'accountant', 'external_accountant', 'hr') then
    v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'required');
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  v_all := cardinality(v_branches) = 0;

  -- already a member (active or suspended)
  if exists (select 1 from public.company_members m join auth.users u on u.id = m.user_id
              where m.company_id = p_company_id and lower(u.email) = v_email
                and m.status in ('active', 'suspended')) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'email')::text;
  end if;

  select * into v_open from public.company_members m
   where m.company_id = p_company_id and m.user_id is null and lower(m.invited_email) = v_email
   for update;
  v_has_open := found;
  if v_has_open and v_open.invite_expires_at > now() then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'email')::text;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');

  begin
  if v_has_open then
    -- an expired invite is re-issued in place (the unique index allows one open row per email)
    v_member := v_open.id;
    update public.company_members m
       set role = p_role, all_branches = v_all, status = 'invited',
           invite_token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex'),
           invite_expires_at = v_exp, updated_at = now(), updated_by = auth.uid()
     where m.id = v_member and m.company_id = p_company_id;
    delete from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = v_member;
  else
    v_member := gen_random_uuid();
    insert into public.company_members (id, company_id, user_id, invited_email, role, all_branches, status,
                                        invite_token_hash, invite_expires_at, created_by)
    values (v_member, p_company_id, null, v_email, p_role, v_all, 'invited',
            encode(extensions.digest(v_token, 'sha256'), 'hex'), v_exp, auth.uid());
  end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'email')::text;
  end;

  insert into public.member_branches (company_id, member_id, branch_id)
  select p_company_id, v_member, x from unnest(v_branches) x;

  return jsonb_build_object('member_id', v_member, 'invite_token', v_token, 'expires_at', v_exp);
end $$;

-- ================================================================ member_accept_invite
-- No p_company_id and no authorize: the caller is not a member yet. Same NOT_FOUND for an unknown
-- token, an expired one, a used one and a token issued to another email (no oracle).
create or replace function public.member_accept_invite(p_token text)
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

  select * into v_m from public.company_members m
   where p_token is not null
     and m.invite_token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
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

  perform set_config('mizan.member_id', v_m.id::text, true);
  update public.company_members m
     set user_id = v_uid, status = 'active', invite_token_hash = null, invite_expires_at = null,
         updated_at = now(), updated_by = v_uid
   where m.id = v_m.id and m.company_id = v_m.company_id;

  return jsonb_build_object('company_id', v_m.company_id, 'member_id', v_m.id);
end $$;

-- ================================================================ member_set_pin
-- Own membership only; authorize with a null permission checks active membership + subscription.
-- Digits are ASCII only: the UI normalises Arabic-Indic digits before sending.
create or replace function public.member_set_pin(p_company_id uuid, p_pin text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
begin
  v_member := private.authorize(p_company_id, null, null, true);

  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'pin', 'code', 'invalid')))::text;
  end if;

  update public.company_members m
     set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 10)),
         pin_failed_count = 0, pin_locked_until = null, updated_at = now(), updated_by = auth.uid()
   where m.id = v_member and m.company_id = p_company_id;

  return jsonb_build_object('ok', true);
end $$;

-- ================================================================ member_update
create or replace function public.member_update(p_company_id uuid, p_member_id uuid, p_patch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_caller_role text;
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_cur public.company_members%rowtype;
  v_role text;
  v_all boolean;
  v_ids uuid[];
  v_has_ids boolean := false;
  v_final_count int;
begin
  v_caller := private.authorize(p_company_id, 'members.manage');
  select m.role into v_caller_role from public.company_members m
   where m.id = v_caller and m.company_id = p_company_id;

  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'patch', 'code', 'invalid')))::text;
  end if;

  for v_key in select k from jsonb_object_keys(p_patch) k loop
    if v_key not in ('role', 'all_branches', 'branch_ids') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  if p_patch ? 'role' then
    if jsonb_typeof(p_patch -> 'role') = 'string'
       and exists (select 1 from public.roles r where r.code = p_patch ->> 'role') then
      v_role := p_patch ->> 'role';
    else
      v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
    end if;
  end if;
  if p_patch ? 'all_branches' then
    if jsonb_typeof(p_patch -> 'all_branches') = 'boolean' then
      v_all := (p_patch ->> 'all_branches')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'all_branches', 'code', 'invalid');
    end if;
  end if;
  if p_patch ? 'branch_ids' then
    v_has_ids := true;
    begin
      if jsonb_typeof(p_patch -> 'branch_ids') <> 'array' then raise exception 'x'; end if;
      select coalesce(array_agg(distinct (x #>> '{}')::uuid), '{}'::uuid[]) into v_ids
        from jsonb_array_elements(p_patch -> 'branch_ids') x;
      if exists (select 1 from jsonb_array_elements(p_patch -> 'branch_ids') x where jsonb_typeof(x) <> 'string') then
        raise exception 'x';
      end if;
    exception when others then
      v_has_ids := false;
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    end;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise owner changes per company (last-owner rule)
  perform 1 from public.companies c where c.id = p_company_id for update;
  select * into v_cur from public.company_members m
   where m.id = p_member_id and m.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_role is not null and v_cur.role = 'owner' and v_role <> 'owner' then
    -- demoting an owner: never the last active owner, and only an owner may do it
    if v_cur.status = 'active' and not exists (
         select 1 from public.company_members o
          where o.company_id = p_company_id and o.role = 'owner' and o.status = 'active' and o.id <> v_cur.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'role', 'code', 'last_owner')))::text;
    end if;
    if v_caller_role <> 'owner' then
      raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
        detail = jsonb_build_object('permission', 'owner')::text;
    end if;
  end if;

  -- only an owner may grant (or keep granting) the owner role
  if v_role = 'owner' and v_cur.role <> 'owner' and v_caller_role <> 'owner' then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  if v_has_ids and cardinality(v_ids) > 0
     and (select count(*) from public.branches b
           where b.company_id = p_company_id and b.id = any (v_ids)) <> cardinality(v_ids) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch_ids', 'code', 'invalid')))::text;
  end if;

  -- final branch scope
  if v_all is null then
    v_all := case when v_has_ids and cardinality(v_ids) > 0 then false else v_cur.all_branches end;
  end if;
  if v_all and v_has_ids and cardinality(v_ids) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch_ids', 'code', 'conflict')))::text;
  end if;
  if v_all and coalesce(v_role, v_cur.role) not in ('owner', 'accountant', 'external_accountant', 'hr') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch_ids', 'code', 'required')))::text;
  end if;
  if not v_all then
    v_final_count := case when v_has_ids then cardinality(v_ids)
                          else (select count(*) from public.member_branches mb
                                 where mb.company_id = p_company_id and mb.member_id = v_cur.id) end;
    if v_final_count = 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'branch_ids', 'code', 'required')))::text;
    end if;
  end if;

  update public.company_members m
     set role = coalesce(v_role, m.role), all_branches = v_all, updated_at = now(), updated_by = auth.uid()
   where m.id = v_cur.id and m.company_id = p_company_id;

  if v_all or v_has_ids then
    delete from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = v_cur.id;
    if not v_all then
      insert into public.member_branches (company_id, member_id, branch_id)
      select p_company_id, v_cur.id, x from unnest(v_ids) x;
    end if;
  end if;

  return jsonb_build_object('id', v_cur.id);
end $$;

-- ================================================================ member_suspend
create or replace function public.member_suspend(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_caller_role text;
  v_cur public.company_members%rowtype;
begin
  v_caller := private.authorize(p_company_id, 'members.manage');
  select m.role into v_caller_role from public.company_members m
   where m.id = v_caller and m.company_id = p_company_id;

  perform 1 from public.companies c where c.id = p_company_id for update;
  select * into v_cur from public.company_members m
   where m.id = p_member_id and m.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_cur.id = v_caller then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'member_id', 'code', 'self')))::text;
  end if;
  if v_cur.status = 'invited' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'member_id', 'code', 'not_active')))::text;
  end if;
  if v_cur.status = 'suspended' then
    return jsonb_build_object('id', v_cur.id);
  end if;

  if v_cur.role = 'owner' then
    if not exists (select 1 from public.company_members o
                    where o.company_id = p_company_id and o.role = 'owner' and o.status = 'active'
                      and o.id <> v_cur.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'role', 'code', 'last_owner')))::text;
    end if;
    if v_caller_role <> 'owner' then
      raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
        detail = jsonb_build_object('permission', 'owner')::text;
    end if;
  end if;

  update public.company_members m
     set status = 'suspended', updated_at = now(), updated_by = auth.uid()
   where m.id = v_cur.id and m.company_id = p_company_id;

  return jsonb_build_object('id', v_cur.id);
end $$;

-- ================================================================ role_override_set
create or replace function public.role_override_set(
  p_company_id uuid, p_role text, p_permission text, p_granted boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_errors jsonb := '[]'::jsonb;
begin
  v_caller := private.authorize(p_company_id, 'settings.manage');
  if not exists (select 1 from public.company_members m
                  where m.id = v_caller and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  if p_permission is null
     or p_permission not in ('pos.price.override', 'sales.discount.approve', 'inventory.cost.view') then
    v_errors := v_errors || jsonb_build_object('field', 'permission', 'code', 'invalid');
  end if;
  if p_role is null or p_role = 'owner' or not exists (select 1 from public.roles r where r.code = p_role) then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  end if;
  if p_granted is null then
    v_errors := v_errors || jsonb_build_object('field', 'granted', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.company_role_overrides (company_id, role_code, permission, granted, updated_by)
  values (p_company_id, p_role, p_permission, p_granted, auth.uid())
  on conflict (company_id, role_code, permission)
  do update set granted = excluded.granted, updated_at = now(), updated_by = auth.uid();

  return jsonb_build_object('role', p_role, 'permission', p_permission, 'granted', p_granted);
end $$;

-- ================================================================ grants (only the functions created here)
revoke execute on function public.company_update_settings(uuid, jsonb) from public, anon;
revoke execute on function public.branch_upsert(uuid, jsonb) from public, anon;
revoke execute on function public.warehouse_upsert(uuid, jsonb) from public, anon;
revoke execute on function public.member_invite(uuid, text, text, uuid[]) from public, anon;
revoke execute on function public.member_accept_invite(text) from public, anon;
revoke execute on function public.member_set_pin(uuid, text) from public, anon;
revoke execute on function public.member_update(uuid, uuid, jsonb) from public, anon;
revoke execute on function public.member_suspend(uuid, uuid) from public, anon;
revoke execute on function public.role_override_set(uuid, text, text, boolean) from public, anon;

grant execute on function public.company_update_settings(uuid, jsonb) to authenticated;
grant execute on function public.branch_upsert(uuid, jsonb) to authenticated;
grant execute on function public.warehouse_upsert(uuid, jsonb) to authenticated;
grant execute on function public.member_invite(uuid, text, text, uuid[]) to authenticated;
grant execute on function public.member_accept_invite(text) to authenticated;
grant execute on function public.member_set_pin(uuid, text) to authenticated;
grant execute on function public.member_update(uuid, uuid, jsonb) to authenticated;
grant execute on function public.member_suspend(uuid, uuid) to authenticated;
grant execute on function public.role_override_set(uuid, text, text, boolean) to authenticated;
