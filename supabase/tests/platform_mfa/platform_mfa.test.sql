-- T005 Task 13b (migration 20270120000013): two-step verification for platform admins. Every admin_* RPC refuses a platform admin whose
-- session is not aal2 (password only, or no aal claim at all) with MFA_REQUIRED, and works for him at aal2. A non-admin is refused with
-- INSUFFICIENT_PERMISSION exactly as before (the aal is checked after the admin test), and anonymous with NOT_AUTHENTICATED.
-- private.is_platform_admin() (the subscription-receipts storage policy) is false at aal1. Claims are set as the other tests do
-- (request.jwt.claims); the harness's auth.jwt() reads them as GoTrue's does.
-- UNTESTED here: GoTrue's own enroll / challenge / verify (the e2e spec e2e/two-step.spec.ts runs them against the local stack).

-- 'ok' when p_sql ran as p_user with the given aal claim (null: no aal claim), else the error message; the role stays postgres
-- (the RPCs are security definer and read auth.uid() / auth.jwt())
create or replace function tests.mfa_err(p_user uuid, p_aal text, p_sql text)
returns text language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claims',
    case when p_user is null then jsonb_build_object('role', 'anon')
         when p_aal is null then jsonb_build_object('sub', p_user::text, 'role', 'authenticated')
         else jsonb_build_object('sub', p_user::text, 'role', 'authenticated', 'aal', p_aal) end::text, true);
  execute p_sql;
  perform tests.as_postgres();
  return 'ok';
exception when others then
  perform tests.as_postgres();
  return sqlerrm;
end $$;

-- the world: a company (owner o, his member row m), a platform admin a; every admin_* call with arguments that pass at aal2
create or replace function tests.mfa_world(p_tag text)
returns jsonb language plpgsql as $$
declare o uuid; c uuid; m uuid; a uuid;
begin
  perform tests.as_postgres();
  o := tests.create_user('mfa-o-' || p_tag || '@x.test');
  c := tests.create_company_fixture(o, 1);
  m := (select id from public.company_members where company_id = c and user_id = o);
  a := tests.create_user('mfa-a-' || p_tag || '@x.test');
  insert into public.platform_admins (user_id) values (a);
  return jsonb_build_object('o', o, 'c', c, 'm', m, 'a', a);
end $$;

create or replace function tests.mfa_calls(w jsonb)
returns table (name text, sql text, reads boolean) language sql as $$
  select * from (values
    ('admin_billing_overview', 'select public.admin_billing_overview()', true),
    ('admin_company_list', 'select public.admin_company_list(''{}''::jsonb)', true),
    ('admin_company_suspend', format('select public.admin_company_suspend(%L, %L)', w ->> 'c', 'mfa test'), false),
    ('admin_member_clear_pins', format('select public.admin_member_clear_pins(%L, %L, %L)', w ->> 'c', w ->> 'm', 'mfa test'), false),
    ('admin_member_find', format('select public.admin_member_find(%L, %L)', w ->> 'c', 'nobody@x.test'), true),
    ('admin_payment_method_upsert', 'select public.admin_payment_method_upsert(''{"name_ar": "بنكك", "bank_name": "بنك", "account_holder": "ميزان", "account_number": "1"}'')', false),
    ('admin_plan_upsert', 'select public.admin_plan_upsert(''{"code": "dukkan", "price_monthly": 12}'')', false),
    ('admin_platform_settings_set', 'select public.admin_platform_settings_set(''{"whatsapp_number": "249912345678"}'')', false),
    ('admin_subscription_activate', format('select public.admin_subscription_activate(%L, %L, 1, %L)', w ->> 'c', 'dukkan', 'mfa'), false),
    ('admin_subscription_extend', format('select public.admin_subscription_extend(%L, 1, %L)', w ->> 'c', 'mfa'), false),
    ('admin_subscription_extend_v2', format('select public.admin_subscription_extend_v2(%L, %L::jsonb)', w ->> 'c', jsonb_build_object('months', 1, 'request_id', gen_random_uuid())), false),
    ('admin_subscription_request_approve', format('select public.admin_subscription_request_approve(%L, null)', gen_random_uuid()), false),
    ('admin_subscription_request_reject', format('select public.admin_subscription_request_reject(%L, %L)', gen_random_uuid(), 'x'), false),
    ('admin_subscription_requests', 'select public.admin_subscription_requests(''{}''::jsonb)', true)
  ) v(name, sql, reads)
$$;

-- ------------------------------------------------------------------ mfa_01 the list above is every admin_* RPC (a new one must join it)
create or replace function tests.test_mfa_01_every_admin_rpc_is_covered()
returns setof text language plpgsql as $$
declare w jsonb := tests.mfa_world('01');
begin
  return next is(
    (select string_agg(p.proname, ',' order by p.proname collate "C") from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname like 'admin\_%'),
    (select string_agg(x.name, ',' order by x.name collate "C") from tests.mfa_calls(w) x),
    'every public admin_* function is checked below');
end $$;

-- ------------------------------------------------------------------ mfa_02 an admin with a password-only session (aal1 or no claim) is refused
create or replace function tests.test_mfa_02_admin_aal1_refused()
returns setof text language plpgsql as $$
declare w jsonb := tests.mfa_world('02'); x record;
begin
  update public.company_members set pin_hash = 'mfa-pin-hash' where id = (w ->> 'm')::uuid;
  for x in select * from tests.mfa_calls(w) loop
    return next is(tests.mfa_err((w ->> 'a')::uuid, 'aal1', x.sql), 'MFA_REQUIRED', x.name || ': a platform admin at aal1 is told MFA_REQUIRED');
    return next is(tests.mfa_err((w ->> 'a')::uuid, null, x.sql), 'MFA_REQUIRED', x.name || ': ... and with no aal claim at all');
  end loop;
  return next is((select status from public.companies where id = (w ->> 'c')::uuid), 'trial', 'nothing was written at aal1 (the company is not suspended)');
  return next is((select pin_hash from public.company_members where id = (w ->> 'm')::uuid), 'mfa-pin-hash', '... nor the member''s PIN cleared');
end $$;

-- ------------------------------------------------------------------ mfa_03 at aal2 every admin RPC goes past the check
create or replace function tests.test_mfa_03_admin_aal2_works()
returns setof text language plpgsql as $$
declare w jsonb := tests.mfa_world('03'); x record; r text;
begin
  for x in select * from tests.mfa_calls(w) loop
    r := tests.mfa_err((w ->> 'a')::uuid, 'aal2', x.sql);
    return next isnt(r, 'MFA_REQUIRED', x.name || ': a platform admin at aal2 is not asked for the second step');
    if x.reads then return next is(r, 'ok', x.name || ': ... and the read answers'); end if;
  end loop;
  return next is(tests.mfa_err((w ->> 'a')::uuid, 'aal2', format('select public.admin_company_suspend(%L, %L)', w ->> 'c', 'aal2')), 'ok',
                 'a write at aal2 runs');
  return next is((select status from public.companies where id = (w ->> 'c')::uuid), 'suspended', '... and is applied');
end $$;

-- ------------------------------------------------------------------ mfa_04 a non-admin and anonymous: unchanged answers
create or replace function tests.test_mfa_04_non_admin_unchanged()
returns setof text language plpgsql as $$
declare w jsonb := tests.mfa_world('04'); x record;
begin
  for x in select * from tests.mfa_calls(w) loop
    return next is(tests.mfa_err((w ->> 'o')::uuid, 'aal1', x.sql), 'INSUFFICIENT_PERMISSION', x.name || ': a company owner (aal1) is not a platform admin');
    return next is(tests.mfa_err((w ->> 'o')::uuid, 'aal2', x.sql), 'INSUFFICIENT_PERMISSION', x.name || ': ... nor at aal2');
    return next is(tests.mfa_err(null, null, x.sql), 'NOT_AUTHENTICATED', x.name || ': anonymous');
  end loop;
end $$;

-- ------------------------------------------------------------------ mfa_05 private.is_platform_admin and the receipt images
create or replace function tests.test_mfa_05_is_platform_admin_needs_aal2()
returns setof text language plpgsql as $$
declare w jsonb := tests.mfa_world('05'); v_path text := (w ->> 'c') || '/' || gen_random_uuid() || '.jpg'; v_n int;
begin
  insert into storage.objects (bucket_id, name) values ('subscription-receipts', v_path);
  return next is(tests.mfa_err((w ->> 'a')::uuid, 'aal1', 'do $x$ begin if private.is_platform_admin() then raise exception ''yes''; end if; end $x$'),
                 'ok', 'is_platform_admin: false for an admin at aal1');
  return next is(tests.mfa_err((w ->> 'a')::uuid, null, 'do $x$ begin if private.is_platform_admin() then raise exception ''yes''; end if; end $x$'),
                 'ok', '... false with no aal claim');
  return next is(tests.mfa_err((w ->> 'a')::uuid, 'aal2', 'do $x$ begin if private.is_platform_admin() then raise exception ''yes''; end if; end $x$'),
                 'yes', '... true for an admin at aal2');
  return next is(tests.mfa_err((w ->> 'o')::uuid, 'aal2', 'do $x$ begin if private.is_platform_admin() then raise exception ''yes''; end if; end $x$'),
                 'ok', '... false for a non-admin at aal2');
  -- the storage select policy, as the API role
  perform set_config('request.jwt.claims', jsonb_build_object('sub', w ->> 'a', 'role', 'authenticated', 'aal', 'aal1')::text, true);
  perform set_config('role', 'authenticated', true);
  select count(*) into v_n from storage.objects where bucket_id = 'subscription-receipts' and name = v_path;
  perform tests.as_postgres();
  return next is(v_n, 0, 'an admin at aal1 cannot read a receipt image');
  perform tests.as_admin((w ->> 'a')::uuid);
  select count(*) into v_n from storage.objects where bucket_id = 'subscription-receipts' and name = v_path;
  perform tests.as_postgres();
  return next is(v_n, 1, '... at aal2 he can');
end $$;
