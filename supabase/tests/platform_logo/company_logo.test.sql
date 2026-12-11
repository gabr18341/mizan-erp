-- T004 follow-ups Task 6 (migration 20270113000020): the company logo. A private bucket company-logos (PNG / JPEG / WebP, 200 KB); an upload
-- under <company>/logo/<uuid>.<ext> needs settings.manage in that company; any active member of the company reads it; nobody updates or deletes
-- (no policy). company_update_settings' logo_path takes only <company>/logo/<uuid>.(png|jpg|webp) or json null (clears) and never lands in settings;
-- pos_bootstrap / pos_delta carry company.logo_path to the till.
-- Run as `authenticated` against the harness's storage.objects shim.
-- UNTESTED here: the real storage API (file_size_limit, allowed_mime_types, signed URLs, download); that is e2e (pos-offline.spec.ts).
-- Helpers: _helpers.sql; sync.test.sql (tests.pos_new), bootstrap_delta.test.sql (tests.pos_boot).

-- Fixture: a company (owner, a cashier of B1) and a second company with its own owner.
create or replace function tests.logo_new(p_email text)
returns jsonb language plpgsql as $$
declare
  o uuid; c uuid; cu uuid; o2 uuid; c2 uuid; x uuid;
begin
  perform tests.as_postgres();
  o := tests.create_user('logo.owner.' || p_email);
  c := tests.create_company_fixture(o, 1);
  cu := tests.create_user('logo.cashier.' || p_email);
  perform tests.add_member(c, cu, 'cashier', array['B1']);
  o2 := tests.create_user('logo.owner2.' || p_email);
  c2 := tests.create_company_fixture(o2, 1);
  x := tests.create_user('logo.stranger.' || p_email);
  return jsonb_build_object('o', o, 'c', c, 'cu', cu, 'o2', o2, 'c2', c2, 'x', x);
end $$;

-- the caller's insert of one object into company-logos: null = accepted, else the SQLSTATE
create or replace function tests.logo_put(p_user uuid, p_name text)
returns text language plpgsql as $$
begin
  perform tests.as_user(p_user);
  insert into storage.objects (bucket_id, name) values ('company-logos', p_name);
  perform tests.as_postgres();
  return null;
exception when others then
  perform tests.as_postgres();
  return sqlstate;
end $$;

-- a statement on storage.objects as p_user: 'rows:<n>' when it ran, else its SQLSTATE (the statement's effects are rolled back with it)
create or replace function tests.logo_try(p_user uuid, p_sql text)
returns text language plpgsql as $$
declare n int;
begin
  perform tests.as_user(p_user);
  execute p_sql;
  get diagnostics n = row_count;
  perform tests.as_postgres();
  return 'rows:' || n;
exception when others then
  perform tests.as_postgres();
  return sqlstate;
end $$;

create or replace function tests.logo_can(p_user uuid, p_name text)
returns boolean language plpgsql as $$
declare v boolean;
begin
  perform tests.as_user(p_user);
  select exists (select 1 from storage.objects where bucket_id = 'company-logos' and name = p_name) into v;
  perform tests.as_postgres();
  return v;
end $$;

-- company_update_settings as p_user: the answer, or {error: <message>, detail: <detail>}
create or replace function tests.logo_set(p_user uuid, p_company uuid, p_settings jsonb)
returns jsonb language plpgsql as $$
declare v jsonb; v_msg text; v_det text;
begin
  perform tests.as_user(p_user);
  v := public.company_update_settings(p_company, p_settings);
  perform tests.as_postgres();
  return v;
exception when others then
  get stacked diagnostics v_msg = message_text, v_det = pg_exception_detail;
  perform tests.as_postgres();
  return jsonb_build_object('error', v_msg, 'detail', case when v_det is null or v_det = '' then null else v_det::jsonb end);
end $$;

create or replace function tests.test_logo_01_04_storage()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.logo_new('logo01@x.test');
  c text := r ->> 'c'; c2 text := r ->> 'c2';
  o uuid := (r ->> 'o')::uuid; cu uuid := (r ->> 'cu')::uuid; o2 uuid := (r ->> 'o2')::uuid; x uuid := (r ->> 'x')::uuid;
  p1 text := c || '/logo/' || gen_random_uuid()::text || '.png';
  p2 text := c || '/logo/' || gen_random_uuid()::text || '.webp';
begin
  return next is((select b.public from storage.buckets b where b.id = 'company-logos'), false, 'logo_00: the bucket company-logos exists and is private');
  return next is((select b.file_size_limit::bigint from storage.buckets b where b.id = 'company-logos'), 204800::bigint, 'logo_00: ... 200 KB at most');
  return next is((select b.allowed_mime_types from storage.buckets b where b.id = 'company-logos'), array['image/png', 'image/jpeg', 'image/webp'],
                 'logo_00: ... PNG, JPEG and WebP only (no SVG: the print frame never runs a script)');

  -- 01: settings.manage (the owner) uploads <company>/logo/<uuid>.png
  return next is(tests.logo_put(o, p1), null, 'logo_01: a settings.manage member uploads <company>/logo/<uuid>.png');
  return next is(tests.logo_put(o, p2), null, 'logo_01: ... and a .webp under a new name');
  -- ... and only that shape
  return next is(tests.logo_put(o, c || '/' || gen_random_uuid()::text || '.png'), '42501', 'logo_01: a name outside logo/ is refused');
  return next is(tests.logo_put(o, c || '/logo/' || gen_random_uuid()::text || '.svg'), '42501', 'logo_01: an .svg name is refused');
  return next is(tests.logo_put(o, c || '/logo/../' || gen_random_uuid()::text || '.png'), '42501', 'logo_01: a name with .. is refused');
  return next is(tests.logo_put(o, 'not-a-uuid-not-a-uuid-not-a-uuid-xxxx/logo/' || gen_random_uuid()::text || '.png'), '42501',
                 'logo_01: a first folder that is not a uuid is refused (and does not raise a cast error)');

  -- 02: a member without settings.manage (the cashier) is refused
  return next is(tests.logo_put(cu, c || '/logo/' || gen_random_uuid()::text || '.png'), '42501', 'logo_02: a member without settings.manage is refused');
  return next is(tests.logo_put(x, c || '/logo/' || gen_random_uuid()::text || '.png'), '42501', 'logo_02: ... and a non-member');

  -- 03: another company's folder is refused (the owner of this company holds settings.manage there? no: not a member)
  return next is(tests.logo_put(o, c2 || '/logo/' || gen_random_uuid()::text || '.png'), '42501', 'logo_03: another company''s folder is refused');

  -- 04: any active member of the company reads it; a non-member (another company's owner, a stranger) does not
  return next is(tests.logo_can(o, p1), true, 'logo_04: the owner reads the logo');
  return next is(tests.logo_can(cu, p1), true, 'logo_04: a member of the company (the cashier) reads the logo');
  return next is(tests.logo_can(o2, p1), false, 'logo_04: another company''s owner does not');
  return next is(tests.logo_can(x, p1), false, 'logo_04: a user with no company does not');
  perform tests.as_postgres();
  update public.company_members set status = 'suspended' where company_id = c::uuid and user_id = cu;
  return next is(tests.logo_can(cu, p1), false, 'logo_04: a suspended member does not');

  -- append-only: no update or delete policy (each upload has a new name; the old object stays). Asserted on the catalog, and by an owner's
  -- update / delete that must change nothing. On Supabase a direct DELETE on storage.objects is refused for everyone (storage.protect_delete,
  -- 42501) before RLS is reached; the harness shim may not have that trigger, where RLS makes it 0 rows. Either way the object must remain.
  -- Nothing is cleaned up here: runtests() rolls back each test function, and every name is a fresh uuid.
  return next is((select count(*)::int from pg_policies p
                   where p.schemaname = 'storage' and p.tablename = 'objects' and p.cmd in ('UPDATE', 'DELETE', 'ALL')
                     and (coalesce(p.qual, '') || coalesce(p.with_check, '')) like '%company-logos%'), 0,
                 'logo_04: no update, delete or all policy on storage.objects names company-logos');
  return next ok(tests.logo_try(o, format($q$update storage.objects set name = %L where bucket_id = 'company-logos' and name = %L$q$,
                                         c || '/logo/' || gen_random_uuid()::text || '.png', p1)) in ('rows:0', '42501'),
                 'logo_04: the owner''s rename (update) of a logo object changes nothing (0 rows or refused)');
  return next ok(tests.logo_try(o, format($q$delete from storage.objects where bucket_id = 'company-logos' and name = %L$q$, p1)) in ('rows:0', '42501'),
                 'logo_04: the owner''s delete of a logo object changes nothing (0 rows or refused)');
  return next is((select count(*)::int from storage.objects where bucket_id = 'company-logos' and name = p1), 1,
                 'logo_04: ... the object is still there under its name');
end $$;

create or replace function tests.test_logo_05_settings()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.logo_new('logo05@x.test');
  c uuid := (r ->> 'c')::uuid; c2 uuid := (r ->> 'c2')::uuid; o uuid := (r ->> 'o')::uuid; cu uuid := (r ->> 'cu')::uuid;
  p text := c::text || '/logo/' || gen_random_uuid()::text || '.png';
  v jsonb;
begin
  -- a wrong shape: logo_path/invalid, nothing stored
  foreach v in array array[
    to_jsonb(c::text || '/x.png'),
    to_jsonb(c::text || '/logo/../' || gen_random_uuid()::text || '.png'),
    to_jsonb(c2::text || '/logo/' || gen_random_uuid()::text || '.png'),
    to_jsonb(c::text || '/logo/' || gen_random_uuid()::text || '.svg'),
    to_jsonb(c::text || '/logo/' || gen_random_uuid()::text || '.png/x'),
    '42'::jsonb, '""'::jsonb, '{}'::jsonb]
  loop
    return next is(tests.logo_set(o, c, jsonb_build_object('logo_path', v)),
                   jsonb_build_object('error', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'logo_path', 'code', 'invalid')))),
                   format('logo_05: logo_path %s is logo_path/invalid', v));
  end loop;
  return next is((select logo_path from public.companies where id = c), null, 'logo_05: ... and nothing was stored');

  -- the shape the upload makes: stored in the column, never in settings
  v := tests.logo_set(o, c, jsonb_build_object('logo_path', p));
  return next ok(not (v ? 'error') and not (v -> 'settings' ? 'logo_path'), 'logo_05: a valid path is accepted; the answer''s settings has no logo_path');
  return next is((select logo_path from public.companies where id = c), p, 'logo_05: ... the column holds it');
  return next is((select settings ? 'logo_path' from public.companies where id = c), false, 'logo_05: ... settings has no logo_path (no stray copy)');

  -- a member without settings.manage cannot set or clear it
  return next is(tests.logo_set(cu, c, '{"logo_path": null}'::jsonb) ->> 'error', 'INSUFFICIENT_PERMISSION', 'logo_05: the cashier cannot clear the logo');

  -- json null clears the column
  v := tests.logo_set(o, c, '{"logo_path": null}'::jsonb);
  return next ok(not (v ? 'error'), 'logo_05: logo_path null is accepted');
  return next is((select logo_path from public.companies where id = c), null, 'logo_05: ... and clears the column');
  return next is((select settings ? 'logo_path' from public.companies where id = c), false, 'logo_05: ... settings still has no logo_path');

  -- the write is audited by the companies row trigger
  return next ok(exists (select 1 from audit.log a where a.company_id = c and a.table_name = 'companies' and a.record_id = c
                          and a.new_data ->> 'logo_path' = p),
                 'logo_05: setting the logo is in the audit log');
end $$;

create or replace function tests.test_logo_06_pos()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('logo06@x.test'); c uuid := tests.tr_k(r, 'company');
  p text := c::text || '/logo/' || gen_random_uuid()::text || '.jpg';
  o jsonb;
begin
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next ok(o -> 'company' ? 'logo_path' and o -> 'company' -> 'logo_path' = 'null'::jsonb, 'logo_06: pos_bootstrap carries company.logo_path (null: none yet)');
  perform tests.as_postgres();
  update public.companies set logo_path = p where id = c;
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next is(o -> 'company' ->> 'logo_path', p, 'logo_06: pos_bootstrap returns company.logo_path');
  o := tests.pos_dl(r, 'cash_u', 't1', now() - interval '1 hour');
  return next is(o -> 'company' ->> 'logo_path', p, 'logo_06: pos_delta returns it too (the common part)');
  return next ok(not (o -> 'company' -> 'settings' ? 'logo_path'), 'logo_06: ... and not inside company.settings');
  perform tests.as_postgres();
end $$;
