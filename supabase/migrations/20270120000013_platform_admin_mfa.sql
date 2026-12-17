-- T005 Task 13b part A: two-step verification (TOTP, Supabase Auth MFA) is mandatory for PLATFORM ADMINS (owner-approved 2026-12-17;
-- plan-T005 task-13b brief). Task 13's performance indexes move to 20270120000014.
-- Decisions:
--  A. Every platform-admin path needs an aal2 session: the 13 public admin_* RPCs (the complete list; pgTAP platform_mfa/mfa_01 fails when a
--     new admin_* function is added without joining it) and private.is_platform_admin() (the subscription-receipts storage policy). They
--     share no helper today, so each is redefined from its LATEST body with ONE marked block (`-- T13b: CHANGED (MFA)`) right after the
--     existing platform_admins test: `coalesce(auth.jwt() ->> 'aal', '') <> 'aal2'` => MFA_REQUIRED. A token without an aal claim counts as
--     aal1 (Supabase: "JWTs without an aal claim are at the aal1 level"). No new helper (common.md), no new signature, grants unchanged
--     (create or replace keeps them).
--  B. Order of the checks: NOT_AUTHENTICATED, then INSUFFICIENT_PERMISSION (not in platform_admins), then MFA_REQUIRED. A non-admin is
--     answered exactly as before and learns nothing about the second step; only a real admin is sent to /two-step.
--  C. New top-level error code MFA_REQUIRED (src/lib/actions/result.ts ERROR_CODES, ar/en messages with the link to /two-step).
--  D. Company members: two-step is OPTIONAL and is not enforced by the database in this task (the app gate in src/proxy.ts sends an aal1
--     session of a member with a verified factor to the challenge). Enforcing it in private.authorize / RLS is a follow-up (report).
--  E. Recovery of an admin who lost the device: manual, by the owner in the Supabase dashboard (docs/ops/security.md). No backdoor here.
--  F. (final fix wave A3) admin_subscription_activate, admin_subscription_extend and admin_subscription_request_approve lock the company FOR NO
--     KEY UPDATE (as admin_subscription_request_submit and _reject already do; they change no key column): a plain FOR UPDATE conflicts with
--     the KEY SHARE lock every sales / POS insert takes on companies through its foreign key and made them wait for the admin. The one marked
--     line (`-- final fix wave A3: CHANGED (lock)`) is the only other difference from the latest earlier body in these three.
-- Redefined (latest earlier body in each section header): admin_billing_overview, admin_company_list, admin_company_suspend,
--   admin_member_clear_pins, admin_member_find, admin_payment_method_upsert, admin_plan_upsert, admin_platform_settings_set,
--   admin_subscription_activate, admin_subscription_extend, admin_subscription_request_approve, admin_subscription_request_reject,
--   admin_subscription_requests; private.is_platform_admin (latest earlier body: 20270120000011_platform_subscriptions.sql).
-- No new table, column, policy, permission, function or backfill.
set local lock_timeout = '5s';

-- ================================================================ private.is_platform_admin (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function private.is_platform_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select auth.uid() is not null and exists (select 1 from public.platform_admins a where a.user_id = auth.uid())
         and coalesce(auth.jwt() ->> 'aal', '') = 'aal2';   -- T13b: CHANGED (MFA) a password-only session is not a platform admin
$$;

-- ================================================================ admin_billing_overview (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_billing_overview()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  return jsonb_build_object(
    'plans', coalesce((select jsonb_agg(jsonb_build_object(
                'code', p.code, 'name', p.name, 'name_en', p.name_en, 'max_branches', p.max_branches, 'max_users', p.max_users,
                'max_terminals', p.max_terminals, 'price_monthly', p.price_monthly, 'price_yearly', p.price_yearly,
                'extra_branch_monthly', p.extra_branch_monthly, 'extra_user_monthly', p.extra_user_monthly, 'currency', p.currency,
                'is_active', p.is_active, 'sort', p.sort) order by p.sort, p.code) from public.plans p), '[]'::jsonb),
    'methods', coalesce((select jsonb_agg(to_jsonb(m) - 'created_by' - 'updated_by' order by m.sort, m.name_ar)
                from private.payment_methods m), '[]'::jsonb),
    'settings', (select jsonb_build_object('whatsapp_number', s.whatsapp_number) from private.platform_settings s where s.id),
    'pending_count', (select count(*) from public.subscription_requests r where r.status = 'pending'),
    -- 10c (decision L): every company holding (or having held) a credit: the balance per currency and its last 10 movements
    'credits', coalesce((select jsonb_agg(to_jsonb(x) order by x.company_name, x.company_id, x.currency) from (
        select m.company_id, c.name as company_name, m.currency, sum(m.amount) as balance,
               (select jsonb_agg(to_jsonb(y) order by y.created_at desc) from (
                  select z.amount, z.reason, z.created_at, q.number as request_number
                    from public.company_credit_movements z join public.subscription_requests q on q.id = z.request_id
                   where z.company_id = m.company_id and z.currency = m.currency order by z.created_at desc limit 10) y) as movements
          from public.company_credit_movements m join public.companies c on c.id = m.company_id
         group by m.company_id, c.name, m.currency
         order by c.name, m.company_id, m.currency limit 200) x), '[]'::jsonb),
    -- (fix round 1, m7) more than 200 company/currency balances: the list above is cut
    'credits_truncated', (select count(*) > 200 from (select 1 from public.company_credit_movements m group by m.company_id, m.currency) g));
end $$;

-- ================================================================ admin_company_list (latest earlier body: 20261201000014_platform_plan_limits.sql)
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
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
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

-- ================================================================ admin_company_suspend (latest earlier body: 20261126101011_platform_rpc_terminals_admin.sql)
create or replace function public.admin_company_suspend(p_company_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_plan text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;

  if v_reason is null or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select c.plan_code into v_plan from public.companies c where c.id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'company_id')::text;
  end if;

  update public.companies c set status = 'suspended', updated_at = now(), updated_by = auth.uid() where c.id = p_company_id;
  insert into public.subscription_events (company_id, event, plan_code, payment_note, created_by)
  values (p_company_id, 'suspended', v_plan, v_reason, auth.uid());

  return jsonb_build_object('company_id', p_company_id, 'status', 'suspended');
end $$;

-- ================================================================ admin_member_clear_pins (latest earlier body: 20270120000001_platform_launch_gaps.sql)
create or replace function public.admin_member_clear_pins(p_company_id uuid, p_member_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := private.trim_ws(coalesce(p_reason, ''));
  v_m public.company_members%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', case when v_reason = '' then 'required' else 'too_long' end)))::text;
  end if;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'member_id')::text;
  end if;
  update public.company_members m
     set pin_hash = null, pin_failed_count = 0, pin_locked_until = null,
         pos_pin_hash = null, pos_pin_failed_count = 0, pos_pin_locked_until = null,
         updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'support_pin_clear', 'company_members', p_member_id, null,
    jsonb_build_object('member_id', p_member_id, 'had_pin', v_m.pin_hash is not null, 'had_pos_pin', v_m.pos_pin_hash is not null, 'reason', v_reason));
  return jsonb_build_object('ok', true, 'member_id', p_member_id, 'had_pin', v_m.pin_hash is not null, 'had_pos_pin', v_m.pos_pin_hash is not null);
end $$;

-- ================================================================ admin_member_find (latest earlier body: 20270120000001_platform_launch_gaps.sql)
create or replace function public.admin_member_find(p_company_id uuid, p_query text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_q text := private.trim_ws(coalesce(p_query, ''));
  v_kind text;
  v_digits text;
  v_res jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  v_q := translate(v_q, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
  if v_q ~ '^[^@[:space:]]+@[^@[:space:]]+$' and char_length(v_q) <= 254 then
    v_kind := 'email';
  else
    v_digits := regexp_replace(v_q, '[^0-9]', '', 'g');
    if v_q ~ '^[+0-9][0-9 ()+-]{3,29}$' and char_length(v_digits) >= 6 then
      v_kind := 'phone';
    end if;
  end if;
  if v_kind is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'query', 'code', 'invalid')))::text;
  end if;
  if not exists (select 1 from public.companies c where c.id = p_company_id) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'company_id')::text;
  end if;
  select coalesce(jsonb_agg(x.j order by x.n, x.id), '[]'::jsonb) into v_res
    from (select m.id, coalesce(p.full_name, '') as n,
                 jsonb_build_object('member_id', m.id, 'role', m.role, 'status', m.status, 'full_name', p.full_name,
                                    'email', coalesce(u.email, m.invited_email), 'has_pin', m.pin_hash is not null,
                                    'has_pos_pin', m.pos_pin_hash is not null) as j
            from public.company_members m
            left join auth.users u on u.id = m.user_id
            left join public.profiles p on p.user_id = m.user_id
           where m.company_id = p_company_id
             and case when v_kind = 'email' then lower(u.email) = lower(v_q) or lower(m.invited_email) = lower(v_q)
                      else regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g') = v_digits end
           order by 2, 1
           limit 5) x;
  perform private.audit_event(p_company_id, 'support_member_lookup', 'company_members', null, null,
    jsonb_build_object('query_kind', v_kind, 'query', v_q, 'matches', jsonb_array_length(v_res)));
  return jsonb_build_object('members', v_res);
end $$;

-- ================================================================ admin_payment_method_upsert (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_payment_method_upsert(p_method jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_method, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_id uuid;
  v_old private.payment_methods%rowtype;
  v_new private.payment_methods%rowtype;
  v_txt text;
  v_max int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'method', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('id', 'name_ar', 'name_en', 'bank_name', 'account_holder', 'account_number', 'instructions_ar', 'instructions_en',
                     'is_active', 'sort') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_p -> 'id'), 'null') <> 'null' then
    begin
      v_id := (v_p ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select m.* into v_old from private.payment_methods m where m.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'id')::text;
    end if;
  end if;
  v_new := v_old;

  foreach v_key in array array['name_ar', 'name_en', 'bank_name', 'account_holder', 'account_number', 'instructions_ar', 'instructions_en'] loop
    if v_p ? v_key or (v_key = 'name_ar' and v_id is null) then
      v_max := case when v_key like 'instructions%' then 1000 when v_key = 'account_number' then 60 else 120 end;
      if coalesce(jsonb_typeof(v_p -> v_key), 'null') = 'null' then
        v_txt := null;
      elsif jsonb_typeof(v_p -> v_key) = 'string' then
        v_txt := nullif(private.trim_ws(v_p ->> v_key), '');
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
        continue;
      end if;
      if (v_key = 'name_ar' and v_txt is null) or char_length(coalesce(v_txt, '')) > v_max then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', case when v_txt is null then 'required' else 'too_long' end);
        continue;
      end if;
      case v_key when 'name_ar' then v_new.name_ar := v_txt; when 'name_en' then v_new.name_en := v_txt;
                 when 'bank_name' then v_new.bank_name := v_txt; when 'account_holder' then v_new.account_holder := v_txt;
                 when 'account_number' then v_new.account_number := v_txt; when 'instructions_ar' then v_new.instructions_ar := v_txt;
                 else v_new.instructions_en := v_txt; end case;
    end if;
  end loop;
  if v_p ? 'is_active' then
    if jsonb_typeof(v_p -> 'is_active') = 'boolean' then v_new.is_active := (v_p ->> 'is_active')::boolean;
    else v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid'); end if;
  end if;
  if v_p ? 'sort' then
    if jsonb_typeof(v_p -> 'sort') = 'number' and (v_p ->> 'sort')::numeric = trunc((v_p ->> 'sort')::numeric)
       and (v_p ->> 'sort')::numeric between 0 and 1000 then
      v_new.sort := (v_p ->> 'sort')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'sort', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    insert into private.payment_methods (name_ar, name_en, bank_name, account_holder, account_number, instructions_ar, instructions_en,
                                         is_active, sort, created_by, updated_by)
    values (v_new.name_ar, v_new.name_en, v_new.bank_name, v_new.account_holder, v_new.account_number, v_new.instructions_ar,
            v_new.instructions_en, coalesce(v_new.is_active, true), coalesce(v_new.sort, 0), auth.uid(), auth.uid())
    returning id into v_id;
  else
    update private.payment_methods m
       set name_ar = v_new.name_ar, name_en = v_new.name_en, bank_name = v_new.bank_name, account_holder = v_new.account_holder,
           account_number = v_new.account_number, instructions_ar = v_new.instructions_ar, instructions_en = v_new.instructions_en,
           is_active = v_new.is_active, sort = v_new.sort, updated_at = now(), updated_by = auth.uid()
     where m.id = v_id;
  end if;
  select m.* into v_new from private.payment_methods m where m.id = v_id;
  perform private.audit_event(null, 'payment_method_upsert', 'payment_methods', v_id, null,
    jsonb_build_object('old', case when v_old.id is null then null else to_jsonb(v_old) end, 'new', to_jsonb(v_new)));
  return to_jsonb(v_new) - 'created_by' - 'updated_by';
end $$;

-- ================================================================ admin_plan_upsert (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_plan_upsert(p_plan jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_plan, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_old public.plans%rowtype;
  v_new public.plans%rowtype;
  v_code text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'plan', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('code', 'name', 'name_en', 'max_branches', 'max_terminals', 'max_users', 'price_monthly', 'price_yearly',
                     'extra_branch_monthly', 'extra_user_monthly', 'currency', 'is_active', 'sort') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  v_code := case when jsonb_typeof(v_p -> 'code') = 'string' then v_p ->> 'code' end;
  if v_code is null or v_code !~ '^[a-z][a-z0-9_]{1,29}$' then
    v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
  end if;
  select p.* into v_old from public.plans p where p.code = v_code for update;
  v_new := v_old;
  v_new.code := v_code;

  if v_p ? 'name' or v_old.code is null then
    if jsonb_typeof(v_p -> 'name') = 'string' and char_length(btrim(v_p ->> 'name')) between 1 and 120 then
      v_new.name := btrim(v_p ->> 'name');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'name_en' then
    if jsonb_typeof(v_p -> 'name_en') = 'null' or (v_p ->> 'name_en') = '' then v_new.name_en := null;
    elsif jsonb_typeof(v_p -> 'name_en') = 'string' and char_length(v_p ->> 'name_en') <= 120 then v_new.name_en := btrim(v_p ->> 'name_en');
    else v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'max_branches' or v_old.code is null then
    if jsonb_typeof(v_p -> 'max_branches') = 'number' and (v_p ->> 'max_branches')::numeric = trunc((v_p ->> 'max_branches')::numeric)
       and (v_p ->> 'max_branches')::numeric between 1 and 1000 then
      v_new.max_branches := (v_p ->> 'max_branches')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_branches', 'code', 'invalid');
    end if;
  end if;
  -- optional counts: json null = unlimited
  foreach v_key in array array['max_terminals', 'max_users'] loop
    if v_p ? v_key then
      if jsonb_typeof(v_p -> v_key) = 'null' then
        if v_key = 'max_terminals' then v_new.max_terminals := null; else v_new.max_users := null; end if;
      elsif jsonb_typeof(v_p -> v_key) = 'number' and (v_p ->> v_key)::numeric = trunc((v_p ->> v_key)::numeric)
            and (v_p ->> v_key)::numeric between 1 and 100000 then
        if v_key = 'max_terminals' then v_new.max_terminals := (v_p ->> v_key)::int; else v_new.max_users := (v_p ->> v_key)::int; end if;
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    end if;
  end loop;
  -- prices: >= 0, < 1e9, at most 2 decimals; price_monthly required, the others json null = unset
  foreach v_key in array array['price_monthly', 'price_yearly', 'extra_branch_monthly', 'extra_user_monthly'] loop
    if v_p ? v_key or (v_key = 'price_monthly' and v_old.code is null) then
      if jsonb_typeof(v_p -> v_key) = 'null' and v_key <> 'price_monthly' then
        case v_key when 'price_yearly' then v_new.price_yearly := null;
                   when 'extra_branch_monthly' then v_new.extra_branch_monthly := null;
                   else v_new.extra_user_monthly := null; end case;
      elsif jsonb_typeof(v_p -> v_key) = 'number' and (v_p ->> v_key)::numeric >= 0 and (v_p ->> v_key)::numeric < 1000000000
            and (v_p ->> v_key)::numeric = round((v_p ->> v_key)::numeric, 2) then
        case v_key when 'price_monthly' then v_new.price_monthly := (v_p ->> v_key)::numeric;
                   when 'price_yearly' then v_new.price_yearly := (v_p ->> v_key)::numeric;
                   when 'extra_branch_monthly' then v_new.extra_branch_monthly := (v_p ->> v_key)::numeric;
                   else v_new.extra_user_monthly := (v_p ->> v_key)::numeric; end case;
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    end if;
  end loop;
  if v_p ? 'currency' or v_old.code is null then
    if coalesce(v_p ->> 'currency', 'USD') in ('USD', 'SDG') and coalesce(jsonb_typeof(v_p -> 'currency'), 'string') = 'string' then
      v_new.currency := coalesce(v_p ->> 'currency', 'USD');
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'is_active' then
    if jsonb_typeof(v_p -> 'is_active') = 'boolean' then v_new.is_active := (v_p ->> 'is_active')::boolean;
    else v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid'); end if;
  end if;
  if v_p ? 'sort' then
    if jsonb_typeof(v_p -> 'sort') = 'number' and (v_p ->> 'sort')::numeric = trunc((v_p ->> 'sort')::numeric)
       and (v_p ->> 'sort')::numeric between 0 and 1000 then
      v_new.sort := (v_p ->> 'sort')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'sort', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_old.code is null then
    insert into public.plans (code, name, name_en, max_branches, max_terminals, max_users, price_monthly, price_yearly,
                              extra_branch_monthly, extra_user_monthly, currency, is_active, sort)
    values (v_new.code, v_new.name, v_new.name_en, v_new.max_branches, v_new.max_terminals, v_new.max_users, v_new.price_monthly,
            v_new.price_yearly, v_new.extra_branch_monthly, v_new.extra_user_monthly, v_new.currency, coalesce(v_new.is_active, true),
            coalesce(v_new.sort, 0));
  else
    update public.plans p
       set name = v_new.name, name_en = v_new.name_en, max_branches = v_new.max_branches, max_terminals = v_new.max_terminals,
           max_users = v_new.max_users, price_monthly = v_new.price_monthly, price_yearly = v_new.price_yearly,
           extra_branch_monthly = v_new.extra_branch_monthly, extra_user_monthly = v_new.extra_user_monthly, currency = v_new.currency,
           is_active = v_new.is_active, sort = v_new.sort, updated_at = now()
     where p.code = v_code;
  end if;
  select p.* into v_new from public.plans p where p.code = v_code;
  perform private.audit_event(null, 'plan_upsert', 'plans', null, v_code,
    jsonb_build_object('old', case when v_old.code is null then null else to_jsonb(v_old) end, 'new', to_jsonb(v_new)));
  return to_jsonb(v_new);
end $$;

-- ================================================================ admin_platform_settings_set (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_platform_settings_set(p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_settings, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_wa text;
  v_old text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'settings', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key <> 'whatsapp_number' then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_p -> 'whatsapp_number'), 'null') <> 'null' then
    v_wa := regexp_replace(coalesce(v_p ->> 'whatsapp_number', ''), '[[:space:]-]', '', 'g');
    if jsonb_typeof(v_p -> 'whatsapp_number') <> 'string' or v_wa !~ '^\+?[0-9]{8,15}$' then
      v_errors := v_errors || jsonb_build_object('field', 'whatsapp_number', 'code', 'invalid');
    end if;
    v_wa := nullif(v_wa, '');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select s.whatsapp_number into v_old from private.platform_settings s where s.id for update;
  if v_p ? 'whatsapp_number' then
    update private.platform_settings s set whatsapp_number = v_wa, updated_at = now(), updated_by = auth.uid() where s.id;
  end if;
  perform private.audit_event(null, 'platform_settings_set', 'platform_settings', null, null,
    jsonb_build_object('old', jsonb_build_object('whatsapp_number', v_old), 'new', jsonb_build_object('whatsapp_number', v_wa)));
  return (select jsonb_build_object('whatsapp_number', s.whatsapp_number) from private.platform_settings s where s.id);
end $$;

-- ================================================================ admin_subscription_activate (latest earlier body: 20261201000014_platform_plan_limits.sql)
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
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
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

  perform 1 from public.companies c where c.id = p_company_id for no key update;   -- final fix wave A3: CHANGED (lock) FOR NO KEY UPDATE, so sales/POS inserts (FK KEY SHARE) do not wait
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

-- ================================================================ admin_subscription_extend (latest earlier body: 20261126101011_platform_rpc_terminals_admin.sql)
create or replace function public.admin_subscription_extend(
  p_company_id uuid, p_months int, p_payment_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_c public.companies%rowtype;
  v_note text := nullif(btrim(coalesce(p_payment_note, '')), '');
  v_start timestamptz;
  v_ends timestamptz;
  v_status text;
  v_errors jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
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

  select c.* into v_c from public.companies c where c.id = p_company_id for no key update;   -- final fix wave A3: CHANGED (lock) FOR NO KEY UPDATE, so sales/POS inserts (FK KEY SHARE) do not wait
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND',
      detail = jsonb_build_object('field', 'company_id')::text;
  end if;
  if v_c.plan_code is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'plan_code', 'code', 'required')))::text;
  end if;

  v_start := greatest(coalesce(v_c.subscription_ends_at, now()), now());
  v_ends := v_start + make_interval(months => p_months);
  v_status := case when v_c.status = 'suspended' then 'suspended' else 'active' end;

  update public.companies c
     set subscription_ends_at = v_ends, status = v_status, updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id;

  insert into public.subscription_events (company_id, event, plan_code, period_start, period_end, payment_note, created_by)
  values (p_company_id, 'extended', v_c.plan_code, v_start::date, v_ends::date, v_note, auth.uid());

  return jsonb_build_object('company_id', p_company_id, 'status', v_status, 'plan_code', v_c.plan_code,
                            'subscription_ends_at', v_ends, 'max_branches', v_c.max_branches);
end $$;

-- ================================================================ admin_subscription_request_approve (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_subscription_request_approve(p_request_id uuid, p_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_company uuid;
  v_c public.companies%rowtype;
  v_r public.subscription_requests%rowtype;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_cur timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_event text;
  v_seq bigint;
  v_receipt text;
  v_q jsonb;              -- 10c: the quote recomputed now (decision K)
  v_base public.subscription_requests%rowtype;
  v_used numeric;
  v_earned numeric;
  v_balance numeric;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'note', 'code', 'too_long')))::text;
  end if;

  -- company row first, then the request (the order of subscription_request_submit)
  select r.company_id into v_company from public.subscription_requests r where r.id = p_request_id;
  if v_company is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'request_id')::text;
  end if;
  select c.* into v_c from public.companies c where c.id = v_company for no key update;   -- final fix wave A3: CHANGED (lock) FOR NO KEY UPDATE, so sales/POS inserts (FK KEY SHARE) do not wait
  select r.* into v_r from public.subscription_requests r where r.id = p_request_id for update;
  if v_r.status <> 'pending' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'not_pending')))::text;
  end if;

  v_cur := case when v_c.status = 'trial' then v_c.trial_ends_at else coalesce(v_c.subscription_ends_at, v_c.trial_ends_at) end;
  v_start := greatest(now(), v_cur);
  v_end := v_start + make_interval(months => case when v_r.period = 'year' then 12 else 1 end);
  -- fix round 1 (m3): the limits granted must still cover what the company uses now (a branch or a member may have been added since the
  -- request was sent); otherwise the approval would set limits under the usage. The admin refuses it and the owner sends a new request.
  if (select count(*) from public.branches b where b.company_id = v_company and b.is_active) > v_r.max_branches then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'extra_branches', 'code', 'below_usage')))::text;
  end if;
  if v_r.max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = v_company and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) > v_r.max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'extra_users', 'code', 'below_usage')))::text;
  end if;

  v_event := case when v_c.plan_code is null or v_c.status in ('trial', 'read_only') or v_cur <= now() or v_c.plan_code <> v_r.plan_code
                  then 'activated' else 'extended' end;

  -- 10c (decision K): recompute the quote now, under the company lock (the credit balance cannot move under us). A change must still
  -- find its base as the current paid period with nothing queued after it; a renew must still be a renew.
  v_q := private.subscription_quote(v_company, v_r.plan_code, v_r.extra_branches, v_r.extra_users, v_r.period, v_r.currency,
                                    v_r.period_price, now());
  -- (fix round 1, m2) a request sent with nothing to pay (no transfer) cannot be approved if something is due now
  if v_q ->> 'mode' <> v_r.mode
     or (v_r.mode = 'change' and ((v_q -> 'current' ->> 'request_id')::uuid is distinct from v_r.base_request_id
                                  or (v_q ->> 'queued')::boolean))
     or (v_r.amount_paid = 0 and (v_q ->> 'amount_due')::numeric > 0) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'stale')))::text;
  end if;
  if v_r.mode = 'change' then
    -- new terms inside the current period: the end does not move, the limits apply now
    select b.* into v_base from public.subscription_requests b where b.id = v_r.base_request_id;
    v_start := v_base.period_start;
    v_end := v_base.period_end;
    v_event := 'activated';
  end if;
  v_used := (v_q ->> 'credit_used')::numeric;
  v_earned := (v_q ->> 'credit_earned')::numeric;

  update public.companies c
     set status = case when c.status = 'suspended' then 'suspended' else 'active' end,
         plan_code = v_r.plan_code, subscription_ends_at = v_end,
         max_branches = v_r.max_branches, max_users = v_r.max_users, max_terminals = v_r.max_terminals,
         updated_at = now(), updated_by = auth.uid()
   where c.id = v_company;

  update private.platform_settings s set receipt_seq = s.receipt_seq + 1 where s.id returning s.receipt_seq into v_seq;
  v_receipt := 'SUBR-' || lpad(v_seq::text, 6, '0');

  update public.subscription_requests r
     set status = 'approved', receipt_number = v_receipt, period_start = v_start, period_end = v_end, admin_note = v_note,
         approved_quote = v_q,   -- 10c
         decided_at = now(), decided_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where r.id = p_request_id;

  -- 10c (decision L): the credit movements of this approval; the company row is locked, so the balance read above is the balance now
  if v_used > 0 then
    insert into public.company_credit_movements (company_id, request_id, currency, amount, reason, created_by)
    values (v_company, p_request_id, v_r.currency, -v_used, 'applied', auth.uid());
  end if;
  if v_earned > 0 then
    insert into public.company_credit_movements (company_id, request_id, currency, amount, reason, created_by)
    values (v_company, p_request_id, v_r.currency, v_earned, 'downgrade', auth.uid());
  end if;
  v_balance := coalesce((select sum(m.amount) from public.company_credit_movements m
                          where m.company_id = v_company and m.currency = v_r.currency), 0);
  if v_balance < 0 then
    raise exception 'company credit below zero for %', v_company;   -- unreachable under the company lock; never silently negative
  end if;

  insert into public.subscription_events (company_id, event, plan_code, period_start, period_end, amount, payment_note, request_id, created_by)
  values (v_company, v_event, v_r.plan_code, v_start::date, v_end::date, v_r.amount_paid,
          left(concat_ws(' · ', v_r.number, v_r.payment_method_name, v_r.transaction_no,
                         v_r.mode || ' due ' || ((v_q ->> 'amount_due')::numeric(20,2))::text,
                         case when v_used > 0 then 'credit -' || v_used::numeric(20,2)::text end,
                         case when v_earned > 0 then 'credit +' || v_earned::numeric(20,2)::text end, v_note), 500),
          p_request_id, auth.uid());

  perform private.audit_event(v_company, 'subscription_request_approve', 'subscription_requests', p_request_id, v_r.number,
    jsonb_build_object('event', v_event, 'receipt_number', v_receipt, 'plan_code', v_r.plan_code, 'period_start', v_start,
                       'period_end', v_end, 'amount_paid', v_r.amount_paid, 'max_branches', v_r.max_branches, 'max_users', v_r.max_users,
                       'mode', v_r.mode, 'submitted_due', v_r.total, 'quote', v_q, 'credit_balance', v_balance));

  return jsonb_build_object('id', p_request_id, 'number', v_r.number, 'status', 'approved', 'receipt_number', v_receipt,
    'event', v_event, 'company_id', v_company, 'company_name', v_c.name, 'plan_code', v_r.plan_code, 'period', v_r.period,
    'period_start', v_start, 'period_end', v_end, 'amount_paid', v_r.amount_paid, 'currency', v_r.currency,
    'payment_method_name', v_r.payment_method_name, 'transaction_no', v_r.transaction_no,
    -- 10c
    'mode', v_r.mode, 'submitted_due', round(v_r.total, 2), 'amount_due', (v_q ->> 'amount_due')::numeric, 'credit_used', v_used,
    'credit_earned', v_earned, 'credit_balance', round(v_balance, 2), 'quote', v_q);
end $$;

-- ================================================================ admin_subscription_request_reject (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_subscription_request_reject(p_request_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_company uuid;
  v_r public.subscription_requests%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if v_reason is null or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason',
        'code', case when v_reason is null then 'required' else 'too_long' end)))::text;
  end if;

  select r.company_id into v_company from public.subscription_requests r where r.id = p_request_id;
  if v_company is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'request_id')::text;
  end if;
  perform 1 from public.companies c where c.id = v_company for no key update;
  select r.* into v_r from public.subscription_requests r where r.id = p_request_id for update;
  if v_r.status <> 'pending' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'not_pending')))::text;
  end if;

  update public.subscription_requests r
     set status = 'rejected', reject_reason = v_reason, decided_at = now(), decided_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where r.id = p_request_id;
  perform private.audit_event(v_company, 'subscription_request_reject', 'subscription_requests', p_request_id, v_r.number,
    jsonb_build_object('reason', v_reason));
  return jsonb_build_object('id', p_request_id, 'number', v_r.number, 'status', 'rejected', 'reject_reason', v_reason);
end $$;

-- ================================================================ admin_subscription_requests (latest earlier body: 20270120000011_platform_subscriptions.sql)
create or replace function public.admin_subscription_requests(p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_status text;
  v_id uuid;
  v_limit int;
  v_offset int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  begin
    if jsonb_typeof(v_f) <> 'object' then raise exception 'x'; end if;
    v_status := nullif(v_f ->> 'status', '');
    v_id := nullif(v_f ->> 'request_id', '')::uuid;
    v_limit := coalesce((v_f ->> 'limit')::int, 50);
    v_offset := coalesce((v_f ->> 'offset')::int, 0);
    if v_limit < 1 or v_limit > 100 or v_offset < 0 or v_offset > 100000
       or (v_status is not null and v_status not in ('pending', 'approved', 'rejected')) then
      raise exception 'x';
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end;

  return jsonb_build_object(
    'pending_count', (select count(*) from public.subscription_requests r where r.status = 'pending'),
    'items', coalesce((select jsonb_agg(to_jsonb(x) order by x.ord) from (
      select row_number() over (order by (r.status <> 'pending'),
                                         case when r.status = 'pending' then r.created_at end asc,
                                         r.created_at desc, r.id) as ord,
             r.id, r.number, r.status, r.plan_code, p.name as plan_name, r.period, r.extra_branches, r.extra_users, r.currency,
             r.plan_price, r.extra_branch_price, r.extra_user_price, r.total, r.max_branches, r.max_users, r.max_terminals,
             r.payment_method_name, r.transaction_no, r.transfer_date, r.amount_paid, r.receipt_path, r.reject_reason, r.admin_note,
             r.receipt_number, r.period_start, r.period_end, r.created_at, r.decided_at,
             r.company_id, c.name as company_name, c.status as company_status,
             'MZ-' || upper(left(replace(c.id::text, '-', ''), 8)) as reference_code,
             -- 10c: the mode, the submit quote, the approval quote, what approving NOW would compute, the company's credit, the base
             r.mode, r.period_price, r.quote, r.approved_quote, b.number as base_number,
             qn.q as quote_now,
             -- (fix round 1, m3) the approve RPC's status/stale rule, evaluated now: approving would be refused
             (qn.q is not null and (qn.q ->> 'mode' <> r.mode
               or (r.mode = 'change' and ((qn.q -> 'current' ->> 'request_id')::uuid is distinct from r.base_request_id
                                          or (qn.q ->> 'queued')::boolean))
               or (r.amount_paid = 0 and (qn.q ->> 'amount_due')::numeric > 0))) as stale_now,
             coalesce((select sum(m.amount) from public.company_credit_movements m
                        where m.company_id = r.company_id and m.currency = r.currency), 0) as credit_balance
        from public.subscription_requests r
        join public.companies c on c.id = r.company_id
        join public.plans p on p.code = r.plan_code
        left join public.subscription_requests b on b.id = r.base_request_id
        left join lateral (select private.subscription_quote(r.company_id, r.plan_code, r.extra_branches, r.extra_users, r.period, r.currency,
                                                             r.period_price, now()) as q where r.status = 'pending') qn on true
       where (v_status is null or r.status = v_status) and (v_id is null or r.id = v_id)
       order by (r.status <> 'pending'), case when r.status = 'pending' then r.created_at end asc, r.created_at desc, r.id
       limit v_limit offset v_offset) x), '[]'::jsonb));
end $$;
