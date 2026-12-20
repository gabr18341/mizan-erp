-- Migration 20270121000008: two-step verification is binding in the database for company members. An account with a VERIFIED authenticator
-- acts only from an aal2 session: every RPC (private.authorize) answers MFA_REQUIRED below it, and every public table and storage object reads
-- nothing (the restrictive mfa_aal2 policies). An account without a verified one is answered exactly as before. Claims are set as the other
-- tests do (request.jwt.claims), with or without an aal claim; a missing claim counts as aal1.
-- UNTESTED here: GoTrue's own challenge / verify (e2e/two-step.spec.ts runs them against the local stack).

-- the claims of p_user with the given aal (null: no aal claim), as the API role authenticated
create or replace function tests.mmfa_as(p_user uuid, p_aal text)
returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    case when p_aal is null then jsonb_build_object('sub', p_user::text, 'role', 'authenticated')
         else jsonb_build_object('sub', p_user::text, 'role', 'authenticated', 'aal', p_aal) end::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

-- 'ok' when p_sql ran as p_user with that aal, else the error message
create or replace function tests.mmfa_err(p_user uuid, p_aal text, p_sql text)
returns text language plpgsql as $$
begin
  perform tests.mmfa_as(p_user, p_aal);
  execute p_sql;
  perform tests.as_postgres();
  return 'ok';
exception when others then
  perform tests.as_postgres();
  return sqlerrm;
end $$;

-- how many rows p_sql (a count(*)) sees as p_user with that aal
create or replace function tests.mmfa_count(p_user uuid, p_aal text, p_sql text)
returns int language plpgsql as $$
declare n int;
begin
  perform tests.mmfa_as(p_user, p_aal);
  execute p_sql into n;
  perform tests.as_postgres();
  return n;
end $$;

-- the world: a company with its owner o (who turned two-step on), a cashier cu of B1 (who did not), and an owner u2 of a second company whose
-- setup was abandoned (an unverified factor)
create or replace function tests.mmfa_world(p_tag text)
returns jsonb language plpgsql as $$
declare o uuid; c uuid; cu uuid; u2 uuid; c2 uuid;
begin
  perform tests.as_postgres();
  o := tests.create_user('mmfa-o-' || p_tag || '@x.test');
  c := tests.create_company_fixture(o, 1);
  cu := tests.create_user('mmfa-cu-' || p_tag || '@x.test');
  perform tests.add_member(c, cu, 'cashier', array['B1']);
  u2 := tests.create_user('mmfa-u2-' || p_tag || '@x.test');
  c2 := tests.create_company_fixture(u2, 1);
  perform tests.add_mfa_factor(o, true);
  perform tests.add_mfa_factor(u2, false);
  return jsonb_build_object('o', o, 'c', c, 'cu', cu, 'u2', u2, 'c2', c2);
end $$;

-- ------------------------------------------------------------------ member_mfa_01 every public table with RLS carries the restrictive policy
create or replace function tests.test_member_mfa_01_every_table_has_the_policy()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p') and c.relrowsecurity
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
        and not exists (select 1 from pg_policies p
                         where p.schemaname = 'public' and p.tablename = c.relname and p.policyname = 'mfa_aal2'
                           and p.permissive = 'RESTRICTIVE' and p.cmd = 'SELECT' and p.roles = array['authenticated']::name[]
                           and p.qual like '%private.mfa_satisfied()%')),
    '', 'every public table with RLS has the restrictive mfa_aal2 select policy (a new table must get it in its migration)');
  return next is(
    (select p.permissive || ':' || p.cmd || ':' || array_to_string(p.roles, ',') from pg_policies p
      where p.schemaname = 'storage' and p.tablename = 'objects' and p.policyname = 'mfa_aal2'
        and p.qual like '%private.mfa_satisfied()%' and p.with_check like '%private.mfa_satisfied()%'),
    'RESTRICTIVE:ALL:authenticated', 'storage.objects has the restrictive mfa_aal2 policy for every command');
end $$;

-- ------------------------------------------------------------------ member_mfa_02 the helper itself
create or replace function tests.test_member_mfa_02_helper()
returns setof text language plpgsql as $$
declare w jsonb := tests.mmfa_world('02'); v boolean;
begin
  perform tests.mmfa_as((w ->> 'o')::uuid, 'aal1'); v := private.mfa_satisfied(); perform tests.as_postgres();
  return next is(v, false, 'verified factor, aal1: not satisfied');
  perform tests.mmfa_as((w ->> 'o')::uuid, null); v := private.mfa_satisfied(); perform tests.as_postgres();
  return next is(v, false, 'verified factor, no aal claim: not satisfied');
  perform tests.mmfa_as((w ->> 'o')::uuid, 'aal2'); v := private.mfa_satisfied(); perform tests.as_postgres();
  return next is(v, true, 'verified factor, aal2: satisfied');
  perform tests.mmfa_as((w ->> 'cu')::uuid, 'aal1'); v := private.mfa_satisfied(); perform tests.as_postgres();
  return next is(v, true, 'no factor, aal1: satisfied (two-step stays optional)');
  perform tests.mmfa_as((w ->> 'u2')::uuid, 'aal1'); v := private.mfa_satisfied(); perform tests.as_postgres();
  return next is(v, true, 'only an unverified factor (abandoned setup), aal1: satisfied');
  return next ok(has_function_privilege('authenticated', 'private.mfa_satisfied()', 'execute'), 'authenticated may execute it (the policies call it)');
  return next ok(not has_function_privilege('anon', 'private.mfa_satisfied()', 'execute'), 'anon may not');
end $$;

-- ------------------------------------------------------------------ member_mfa_03 RPCs: private.authorize refuses below aal2, in the right order
create or replace function tests.test_member_mfa_03_rpc()
returns setof text language plpgsql as $$
declare w jsonb := tests.mmfa_world('03'); q text; q2 text;
begin
  q := format('select public.my_effective_permissions(%L)', w ->> 'c');
  q2 := format('select public.my_effective_permissions(%L)', w ->> 'c2');
  return next is(tests.mmfa_err((w ->> 'o')::uuid, 'aal1', q), 'MFA_REQUIRED', 'a member with two-step on, aal1 (password or recovery link alone): MFA_REQUIRED');
  return next is(tests.mmfa_err((w ->> 'o')::uuid, null, q), 'MFA_REQUIRED', '... and with no aal claim');
  return next is(tests.mmfa_err((w ->> 'o')::uuid, 'aal2', q), 'ok', '... and at aal2 the call works');
  return next is(tests.mmfa_err((w ->> 'o')::uuid, 'aal1', q2), 'NOT_A_MEMBER', 'another company: NOT_A_MEMBER before MFA_REQUIRED (nothing learned about the second step)');
  return next is(tests.mmfa_err((w ->> 'cu')::uuid, 'aal1', q), 'ok', 'a member without two-step: unchanged at aal1');
  return next is(tests.mmfa_err((w ->> 'u2')::uuid, 'aal1', q2), 'ok', 'an unverified factor does not count');
end $$;

-- ------------------------------------------------------------------ member_mfa_04 tables: nothing is read below aal2
create or replace function tests.test_member_mfa_04_tables()
returns setof text language plpgsql as $$
declare w jsonb := tests.mmfa_world('04'); qc text; qb text; qm text;
begin
  qc := format('select count(*)::int from public.companies where id = %L', w ->> 'c');
  qb := format('select count(*)::int from public.branches where company_id = %L', w ->> 'c');
  qm := format('select count(*)::int from public.company_members where company_id = %L', w ->> 'c');
  return next is(tests.mmfa_count((w ->> 'o')::uuid, 'aal1', qc), 0, 'two-step on, aal1: the company row is not read');
  return next is(tests.mmfa_count((w ->> 'o')::uuid, 'aal1', qb), 0, '... nor its branches');
  return next is(tests.mmfa_count((w ->> 'o')::uuid, null, qm), 0, '... nor its members (no aal claim)');
  return next is(tests.mmfa_count((w ->> 'o')::uuid, 'aal2', qc), 1, 'at aal2 the company row is read');
  return next is(tests.mmfa_count((w ->> 'o')::uuid, 'aal2', qb), 1, '... and its branch');
  return next is(tests.mmfa_count((w ->> 'cu')::uuid, 'aal1', qc), 1, 'a member without two-step reads it at aal1 as before');
  return next is(tests.mmfa_count((w ->> 'u2')::uuid, 'aal1',
                   format('select count(*)::int from public.companies where id = %L', w ->> 'c2')), 1, 'an unverified factor does not count');
end $$;

-- ------------------------------------------------------------------ member_mfa_05 storage: objects are neither read nor written below aal2
create or replace function tests.test_member_mfa_05_storage()
returns setof text language plpgsql as $$
declare w jsonb := tests.mmfa_world('05'); p text; p2 text; qs text;
begin
  p := (w ->> 'c') || '/logo/' || gen_random_uuid()::text || '.png';
  insert into storage.objects (bucket_id, name) values ('company-logos', p);
  qs := format('select count(*)::int from storage.objects where bucket_id = %L and name = %L', 'company-logos', p);
  return next is(tests.mmfa_count((w ->> 'o')::uuid, 'aal1', qs), 0, 'two-step on, aal1: the logo object is not read');
  return next is(tests.mmfa_count((w ->> 'o')::uuid, 'aal2', qs), 1, 'at aal2 it is');
  return next is(tests.mmfa_count((w ->> 'cu')::uuid, 'aal1', qs), 1, 'a member without two-step reads it at aal1 as before');
  p2 := (w ->> 'c') || '/logo/' || gen_random_uuid()::text || '.png';
  return next isnt(tests.mmfa_err((w ->> 'o')::uuid, 'aal1',
                     format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'company-logos', p2)), 'ok',
                   'two-step on, aal1: an upload is refused');
  return next is(tests.mmfa_err((w ->> 'o')::uuid, 'aal2',
                   format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'company-logos', p2)), 'ok',
                 'at aal2 the owner uploads');
end $$;
