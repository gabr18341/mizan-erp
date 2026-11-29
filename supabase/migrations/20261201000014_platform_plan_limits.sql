-- Subscription plans and limits (owner decision 2026-11-29).
--   dukkan   1 branch /  1 terminal / 3 users   12 USD/month
--   matjar   3 branches / 5 terminals / 10 users 29 USD/month
--   muassasa 10 branches / unlimited / unlimited 59 USD/month
-- Trial companies (14 days): 3 branches, 5 terminals, 10 users. Prices are USD, paid in SDG at the day's rate.
-- Annual billing (12 months for the price of 10) is an admin action (p_months) and needs no schema.
-- NULL max_terminals / max_users means unlimited. Function bodies below are exact copies of their latest
-- definitions except for the lines marked "plan limits".

-- ---------------------------------------------------------------- columns
alter table public.plans
  add column max_terminals int check (max_terminals is null or max_terminals > 0),
  add column max_users     int check (max_users is null or max_users > 0);

alter table public.companies
  add column max_terminals int check (max_terminals is null or max_terminals > 0),
  add column max_users     int check (max_users is null or max_users > 0);

comment on column public.plans.max_terminals is 'Active POS terminals allowed. NULL = unlimited.';
comment on column public.plans.max_users is 'Active members plus open invites allowed. NULL = unlimited.';
comment on column public.companies.max_terminals is 'Active POS terminals allowed (copied from the plan). NULL = unlimited.';
comment on column public.companies.max_users is 'Active members plus open invites allowed (copied from the plan). NULL = unlimited.';

-- ---------------------------------------------------------------- plan seed
insert into public.plans (code, name, max_branches, max_terminals, max_users, price_monthly, currency, is_active)
values ('dukkan',   'دكان',  1,  1,    3,    12, 'USD', true),
       ('matjar',   'متجر',  3,  5,    10,   29, 'USD', true),
       ('muassasa', 'مؤسسة', 10, null, null, 59, 'USD', true)
on conflict (code) do update
  set name = excluded.name, max_branches = excluded.max_branches, max_terminals = excluded.max_terminals,
      max_users = excluded.max_users, price_monthly = excluded.price_monthly, currency = excluded.currency,
      is_active = excluded.is_active;

-- ---------------------------------------------------------------- onboarding_create_company
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;

-- ---------------------------------------------------------------- member_invite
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
  v_max_users int;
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

  -- Lock order is companies, then company_members (as member_update and member_suspend do), so a re-issue
  -- of an expired invite cannot deadlock with them. FOR NO KEY UPDATE serialises concurrent invites (it
  -- conflicts with itself and with the other functions' FOR UPDATE, which keeps the ordering guarantee) without
  -- blocking the FOR KEY SHARE that inserts of child rows (company_id foreign keys) take.
  select c.max_users into v_max_users from public.companies c where c.id = p_company_id for no key update;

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

  -- plan limits: seats = active members + open (unexpired) invites. An expired invite is not counted, so
  -- re-issuing it to the same email (same row) never double counts.
  -- (An 'invited' row with user_id set cannot normally exist, since accept sets status and user_id together;
  -- the user_id test is only a safeguard.)
  if v_max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = p_company_id and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) >= v_max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'max_users', 'code', 'limit')))::text;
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

-- ---------------------------------------------------------------- terminal_approve
create or replace function public.terminal_approve(p_company_id uuid, p_terminal_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_t public.pos_terminals%rowtype;
  v_max_terminals int;
begin
  perform private.authorize(p_company_id, 'terminals.manage');   -- membership + permission first
  select t.* into v_t from public.pos_terminals t
   where t.id = p_terminal_id and t.company_id = p_company_id
     for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'terminals.manage', v_t.branch_id);   -- branch scope

  if v_t.status = 'revoked' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'status', 'code', 'revoked')))::text;
  end if;
  if v_t.status = 'pending' then
    -- plan limits: only active terminals count (pending ones do not). FOR NO KEY UPDATE on the company row
    -- serialises approvals (it conflicts with itself and with FOR UPDATE) without blocking child-row inserts.
    select c.max_terminals into v_max_terminals from public.companies c where c.id = p_company_id for no key update;
    if v_max_terminals is not null
       and (select count(*) from public.pos_terminals t
             where t.company_id = p_company_id and t.status = 'active') >= v_max_terminals then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_terminals', 'code', 'limit')))::text;
    end if;
    update public.pos_terminals t
       set status = 'active', approved_by = auth.uid(), approved_at = now(),
           updated_at = now(), updated_by = auth.uid()
     where t.id = p_terminal_id and t.company_id = p_company_id;
  end if;
  return jsonb_build_object('id', p_terminal_id, 'status', 'active');
end $$;

-- ---------------------------------------------------------------- admin_company_list
-- p_filters: {status?, q?, limit? (1..100, default 50), after_name?, after_id?}. Keyset on (name, id).
create or replace function public.admin_company_list(p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_status text;
  v_q text;
  v_limit int;
  v_after_name text;
  v_after_id uuid;
  v_rows jsonb;
  v_next jsonb := null;
  v_count int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;

  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  begin
    v_status := nullif(v_f ->> 'status', '');
    v_q := nullif(btrim(coalesce(v_f ->> 'q', '')), '');
    v_limit := coalesce((v_f ->> 'limit')::int, 50);
    v_after_name := v_f ->> 'after_name';
    v_after_id := nullif(v_f ->> 'after_id', '')::uuid;
    if v_limit < 1 or v_limit > 100
       or (v_status is not null and v_status not in ('trial', 'active', 'past_due', 'read_only', 'suspended'))
       or (v_q is not null and char_length(v_q) > 100)
       or ((v_after_name is null) <> (v_after_id is null)) then
      raise invalid_parameter_value;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.name, x.id), '[]'::jsonb), count(*) into v_rows, v_count
    from (
      select c.id, c.name, c.status, c.plan_code, c.trial_ends_at, c.subscription_ends_at, c.max_branches,
             c.max_terminals, c.max_users
        from public.companies c
       where (v_status is null or c.status = v_status)
         and (v_q is null or c.name ilike '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%')
         and (v_after_id is null or (c.name, c.id) > (v_after_name, v_after_id))
       order by c.name, c.id
       limit v_limit + 1
    ) x;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;   -- drop the probe row
    v_next := jsonb_build_object('after_name', v_rows -> (v_limit - 1) ->> 'name',
                                 'after_id', v_rows -> (v_limit - 1) ->> 'id');
  end if;
  return jsonb_build_object('items', v_rows, 'next', v_next);
end $$;

-- ---------------------------------------------------------------- admin_subscription_activate
create or replace function public.admin_subscription_activate(
  p_company_id uuid, p_plan_code text, p_months int, p_payment_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_plan public.plans%rowtype;
  v_note text := nullif(btrim(coalesce(p_payment_note, '')), '');
  v_ends timestamptz;
  v_errors jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;

  if p_months is null or p_months < 1 or p_months > 36 then
    v_errors := v_errors || jsonb_build_object('field', 'months', 'code', 'invalid');
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    v_errors := v_errors || jsonb_build_object('field', 'payment_note', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select p.* into v_plan from public.plans p where p.code = p_plan_code and p.is_active;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'plan_code')::text;
  end if;

  perform 1 from public.companies c where c.id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'company_id')::text;
  end if;

  v_ends := now() + make_interval(months => p_months);
  update public.companies c
     set status = 'active', plan_code = v_plan.code, subscription_ends_at = v_ends,
         max_branches = v_plan.max_branches, max_terminals = v_plan.max_terminals, max_users = v_plan.max_users,
         updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id;

  insert into public.subscription_events (company_id, event, plan_code, period_start, period_end, payment_note, created_by)
  values (p_company_id, 'activated', v_plan.code, current_date, v_ends::date, v_note, auth.uid());

  return jsonb_build_object('company_id', p_company_id, 'status', 'active', 'plan_code', v_plan.code,
                            'subscription_ends_at', v_ends, 'max_branches', v_plan.max_branches,
                            'max_terminals', v_plan.max_terminals, 'max_users', v_plan.max_users);
end $$;

revoke execute on function public.member_invite(uuid, text, text, uuid[]) from public, anon;
revoke execute on function public.terminal_approve(uuid, uuid) from public, anon;
revoke execute on function public.admin_company_list(jsonb) from public, anon;
revoke execute on function public.admin_subscription_activate(uuid, text, int, text) from public, anon;

grant execute on function public.member_invite(uuid, text, text, uuid[]) to authenticated;
grant execute on function public.terminal_approve(uuid, uuid) to authenticated;
grant execute on function public.admin_company_list(jsonb) to authenticated;
grant execute on function public.admin_subscription_activate(uuid, text, int, text) to authenticated;

-- ---------------------------------------------------------------- dev data
-- Existing trial companies get the trial limits (production has no companies yet; this aligns dev data).
update public.companies set max_terminals = 5, max_users = 10, updated_at = now()
 where status = 'trial' and max_terminals is null and max_users is null;
