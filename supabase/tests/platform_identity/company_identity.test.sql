-- Mizan missing fields M3 (migration 20270121000003): the company's legal identity on its documents. Nine nullable columns on
-- public.companies (legal_name, name_en, tax_number, commercial_registration, address, city, country, phone, email) with checks; the RPC
-- company_profile_update (settings.manage, the permission of company_update_settings; "a key not sent stays", json null or a blank text
-- clears; SUBSCRIPTION_READ_ONLY on a read-only company; audited by the companies row trigger); public_document_view's `company` and
-- private.pos_common_json's `company` carry the nine fields next to the unchanged `name`.
-- Helpers: _helpers.sql; catalog.test.sql (tests.inv_err), sync.test.sql (tests.pos_new), bootstrap_delta.test.sql (tests.pos_boot, tests.pos_dl),
-- share_links.test.sql (tests.shr_*), receipts.test.sql (tests.srcp_*), transfers.test.sql (tests.tr_k).

-- Fixture: a company with its owner, an accountant, a branch manager and a cashier; a second company with its own owner; a stranger.
create or replace function tests.cid_new(p_email text)
returns jsonb language plpgsql as $$
declare
  o uuid; c uuid; acc uuid; bm uuid; cu uuid; o2 uuid; c2 uuid; x uuid;
begin
  perform tests.as_postgres();
  o := tests.create_user('cid.owner.' || p_email);
  c := tests.create_company_fixture(o, 1);
  acc := tests.create_user('cid.acc.' || p_email);
  perform tests.add_member(c, acc, 'accountant', null);
  bm := tests.create_user('cid.bm.' || p_email);
  perform tests.add_member(c, bm, 'branch_manager', array['B1']);
  cu := tests.create_user('cid.cashier.' || p_email);
  perform tests.add_member(c, cu, 'cashier', array['B1']);
  o2 := tests.create_user('cid.owner2.' || p_email);
  c2 := tests.create_company_fixture(o2, 1);
  x := tests.create_user('cid.stranger.' || p_email);
  return jsonb_build_object('o', o, 'c', c, 'acc', acc, 'bm', bm, 'cu', cu, 'o2', o2, 'c2', c2, 'x', x);
end $$;

-- company_profile_update as p_user: the answer, or {error: <message>, detail: <detail json or null>}
create or replace function tests.cid_set(p_user uuid, p_company uuid, p_profile jsonb)
returns jsonb language plpgsql as $$
declare v jsonb; v_msg text; v_det text;
begin
  perform tests.as_user(p_user);
  v := public.company_profile_update(p_company, p_profile);
  perform tests.as_postgres();
  return v;
exception when others then
  get stacked diagnostics v_msg = message_text, v_det = pg_exception_detail;
  perform tests.as_postgres();
  return jsonb_build_object('error', v_msg, 'detail', case when v_det is null or v_det = '' then null else v_det::jsonb end);
end $$;

-- the stored identity of a company, as the RPC returns it
create or replace function tests.cid_row(p_company uuid)
returns jsonb language sql as $$
  select jsonb_build_object('legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                            'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                            'country', c.country, 'phone', c.phone, 'email', c.email)
    from public.companies c where c.id = p_company $$;

-- a direct write as postgres (the checks are the last word for any writer): null = accepted, else the SQLSTATE (rolled back with it)
create or replace function tests.cid_try(p_sql text)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  execute p_sql;
  return null;
exception when others then
  return sqlstate;
end $$;

-- the VALIDATION_FAILED answer of one or more {field, code}
create or replace function tests.cid_vf(p_errors jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('error', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', p_errors)) $$;

-- ------------------------------------------------------------------ 01 the columns and their checks
create or replace function tests.test_cid_01_columns_checks()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.cid_new('cid01@x.test'); c uuid := (r ->> 'c')::uuid;
  col text;
  upd text := format('update public.companies set %%I = %%L where id = %L', c);
begin
  foreach col in array array['legal_name', 'name_en', 'tax_number', 'commercial_registration', 'address', 'city', 'country', 'phone', 'email'] loop
    return next col_is_null('public', 'companies', col, format('cid_01: companies.%s is nullable', col));
    return next col_type_is('public', 'companies', col, 'text', format('cid_01: companies.%s is text', col));
    return next is((select (to_jsonb(x) ->> col) from public.companies x where x.id = c), null, format('cid_01: a company starts with no %s', col));
  end loop;

  -- valid values pass a direct write
  return next is(tests.cid_try(format(upd, 'legal_name', 'شركة الأمل للتجارة المحدودة')), null, 'cid_01: a plain legal name is accepted');
  return next is(tests.cid_try(format(upd, 'name_en', 'Al Amal Trading Co. Ltd')), null, 'cid_01: an English name is accepted');
  return next is(tests.cid_try(format(upd, 'tax_number', '300123456700003')), null, 'cid_01: a tax number is accepted');
  return next is(tests.cid_try(format(upd, 'commercial_registration', 'خ/12345/2020')), null, 'cid_01: a commercial registration is accepted');
  return next is(tests.cid_try(format(upd, 'address', 'الخرطوم، شارع المك نمر، عمارة 4')), null, 'cid_01: an address is accepted');
  return next is(tests.cid_try(format(upd, 'phone', '+249 912 345 678')), null, 'cid_01: a phone in the house shape is accepted');
  return next is(tests.cid_try(format(upd, 'email', 'info@amal.example')), null, 'cid_01: an email is accepted');

  -- every text: not blank, trimmed, within its length, no control character or bidi override (the print would carry them)
  foreach col in array array['legal_name', 'name_en', 'tax_number', 'commercial_registration', 'address', 'city', 'country'] loop
    return next is(tests.cid_try(format(upd, col, '')), '23514', format('cid_01: an empty %s is refused (null means none)', col));
    return next is(tests.cid_try(format(upd, col, ' x')), '23514', format('cid_01: an untrimmed %s is refused', col));
    return next is(tests.cid_try(format(upd, col, 'x' || chr(160))), '23514', format('cid_01: a %s ending in a no-break space is refused', col));
    return next is(tests.cid_try(format(upd, col, 'a' || chr(10) || 'b')), '23514', format('cid_01: a line break in %s is refused', col));
    return next is(tests.cid_try(format(upd, col, 'a' || chr(7) || 'b')), '23514', format('cid_01: a control character in %s is refused', col));
    return next is(tests.cid_try(format(upd, col, 'a' || chr(8238) || 'b')), '23514', format('cid_01: a bidi override (U+202E) in %s is refused', col));
    return next is(tests.cid_try(format(upd, col, 'a' || chr(8294) || 'b')), '23514', format('cid_01: a bidi isolate (U+2066) in %s is refused', col));
    return next is(tests.cid_try(format(upd, col, 'a' || chr(8232) || 'b')), '23514', format('cid_01: a line separator (U+2028) in %s is refused', col));
    return next is(tests.cid_try(format(upd, col, 'a' || chr(8233) || 'b')), '23514', format('cid_01: a paragraph separator (U+2029) in %s is refused', col));
  end loop;
  return next is(tests.cid_try(format(upd, 'legal_name', repeat('ش', 200))), null, 'cid_01: a legal name of 200 characters is accepted');
  return next is(tests.cid_try(format(upd, 'legal_name', repeat('ش', 201))), '23514', 'cid_01: ... 201 is refused');
  return next is(tests.cid_try(format(upd, 'name_en', repeat('x', 201))), '23514', 'cid_01: an English name of 201 characters is refused');
  return next is(tests.cid_try(format(upd, 'tax_number', repeat('1', 40))), null, 'cid_01: a tax number of 40 characters is accepted');
  return next is(tests.cid_try(format(upd, 'tax_number', repeat('1', 41))), '23514', 'cid_01: ... 41 is refused');
  return next is(tests.cid_try(format(upd, 'commercial_registration', repeat('1', 60))), null, 'cid_01: a commercial registration of 60 characters is accepted');
  return next is(tests.cid_try(format(upd, 'commercial_registration', repeat('1', 61))), '23514', 'cid_01: ... 61 is refused');
  return next is(tests.cid_try(format(upd, 'address', repeat('ع', 500))), null, 'cid_01: an address of 500 characters is accepted');
  return next is(tests.cid_try(format(upd, 'address', repeat('ع', 501))), '23514', 'cid_01: ... 501 is refused');
  return next is(tests.cid_try(format(upd, 'city', repeat('x', 101))), '23514', 'cid_01: a city of 101 characters is refused');
  return next is(tests.cid_try(format(upd, 'country', repeat('x', 101))), '23514', 'cid_01: a country of 101 characters is refused');

  -- phone: the house phone shape (customers, suppliers, employees)
  return next is(tests.cid_try(format(upd, 'phone', 'abc')), '23514', 'cid_01: a phone of letters is refused');
  return next is(tests.cid_try(format(upd, 'phone', '12')), '23514', 'cid_01: a phone of 2 digits is refused');
  return next is(tests.cid_try(format(upd, 'phone', '0912' || chr(10))), '23514', 'cid_01: a phone with a line break is refused');
  return next is(tests.cid_try(format(upd, 'phone', '')), '23514', 'cid_01: an empty phone is refused');
  -- email: one @, a dot in the domain, no space, at most 254
  return next is(tests.cid_try(format(upd, 'email', 'no-at.example')), '23514', 'cid_01: an email without @ is refused');
  return next is(tests.cid_try(format(upd, 'email', 'a@b')), '23514', 'cid_01: an email without a dot in the domain is refused');
  return next is(tests.cid_try(format(upd, 'email', 'a b@c.d')), '23514', 'cid_01: an email with a space is refused');
  return next is(tests.cid_try(format(upd, 'email', 'a@b@c.d')), '23514', 'cid_01: an email with two @ is refused');
  return next is(tests.cid_try(format(upd, 'email', 'a' || chr(8238) || '@c.d')), '23514', 'cid_01: an email with a bidi override is refused');
  return next is(tests.cid_try(format(upd, 'email', 'a' || chr(8232) || '@c.d')), '23514', 'cid_01: an email with a line separator (U+2028) is refused');
  return next is(tests.cid_try(format(upd, 'email', repeat('a', 245) || '@x.example')), '23514', 'cid_01: an email of 255 characters is refused');

  -- the new columns are company identity, not settings: the RPC never writes them into companies.settings
  return next is((select settings ?| array['legal_name', 'tax_number', 'commercial_registration'] from public.companies where id = c), false,
                 'cid_01: none of them is a settings key');
end $$;

-- ------------------------------------------------------------------ 02 company_profile_update: validation, not-sent-stays, clearing
create or replace function tests.test_cid_02_update()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.cid_new('cid02@x.test'); c uuid := (r ->> 'c')::uuid; o uuid := (r ->> 'o')::uuid;
  v jsonb; full_ jsonb; before_settings jsonb; before_name text;
begin
  select settings, name into before_settings, before_name from public.companies where id = c;

  -- the shape of the call
  return next is(tests.cid_set(o, c, null), tests.cid_vf('[{"field":"profile","code":"invalid"}]'), 'cid_02: a null profile is profile/invalid');
  return next is(tests.cid_set(o, c, '[]'::jsonb), tests.cid_vf('[{"field":"profile","code":"invalid"}]'), 'cid_02: an array is profile/invalid');
  return next is(tests.cid_set(o, c, '"x"'::jsonb), tests.cid_vf('[{"field":"profile","code":"invalid"}]'), 'cid_02: a string is profile/invalid');
  return next is(tests.cid_set(o, c, '{}'::jsonb), tests.cid_vf('[{"field":"profile","code":"invalid"}]'), 'cid_02: an empty object is profile/invalid');
  return next is(tests.cid_set(o, c, '{"name":"x"}'::jsonb), tests.cid_vf('[{"field":"name","code":"unknown"}]'),
                 'cid_02: the company name is not a profile key (unknown)');
  return next is(tests.cid_set(o, c, '{"tax_enabled":true}'::jsonb), tests.cid_vf('[{"field":"tax_enabled","code":"unknown"}]'),
                 'cid_02: a settings key is not a profile key (unknown)');

  -- every field is validated and every error is reported at once; nothing is written
  v := tests.cid_set(o, c, jsonb_build_object(
         'legal_name', repeat('ش', 201), 'name_en', 5, 'tax_number', 'a' || chr(10) || 'b', 'commercial_registration', true,
         'address', repeat('ع', 501), 'city', 'x' || chr(8238), 'country', '[1]'::jsonb, 'phone', 'abc', 'email', 'no-at'));
  return next is(v ->> 'error', 'VALIDATION_FAILED', 'cid_02: nine wrong fields: VALIDATION_FAILED');
  return next is((select jsonb_agg(e order by e ->> 'field') from jsonb_array_elements(v -> 'detail' -> 'errors') e),
                 '[{"code":"invalid","field":"address"},{"code":"invalid","field":"city"},{"code":"invalid","field":"commercial_registration"},
                   {"code":"invalid","field":"country"},{"code":"invalid","field":"email"},{"code":"invalid","field":"legal_name"},
                   {"code":"invalid","field":"name_en"},{"code":"invalid","field":"phone"},{"code":"invalid","field":"tax_number"}]'::jsonb,
                 'cid_02: ... each of them {field, code:invalid}');
  return next is(tests.cid_row(c), '{"legal_name":null,"name_en":null,"tax_number":null,"commercial_registration":null,"address":null,"city":null,"country":null,"phone":null,"email":null}'::jsonb,
                 'cid_02: ... and nothing was written');
  return next is(tests.cid_set(o, c, jsonb_build_object('legal_name', 'ok', 'phone', 'abc')), tests.cid_vf('[{"field":"phone","code":"invalid"}]'),
                 'cid_02: one wrong field refuses the whole call');
  return next is((select legal_name from public.companies where id = c), null, 'cid_02: ... the valid field of it is not written either');

  -- a full profile: trimmed (spaces and no-break spaces), stored, returned
  full_ := jsonb_build_object('legal_name', '  شركة الأمل للتجارة المحدودة ', 'name_en', 'Al Amal Trading Co. Ltd' || chr(160),
             'tax_number', ' 300123456700003 ', 'commercial_registration', 'خ/12345/2020', 'address', 'الخرطوم، شارع المك نمر',
             'city', 'الخرطوم', 'country', 'السودان', 'phone', ' +249 912 345 678 ', 'email', ' info@amal.example ');
  v := tests.cid_set(o, c, full_);
  return next is(v, jsonb_build_object('profile', jsonb_build_object('legal_name', 'شركة الأمل للتجارة المحدودة', 'name_en', 'Al Amal Trading Co. Ltd',
                   'tax_number', '300123456700003', 'commercial_registration', 'خ/12345/2020', 'address', 'الخرطوم، شارع المك نمر',
                   'city', 'الخرطوم', 'country', 'السودان', 'phone', '+249 912 345 678', 'email', 'info@amal.example')),
                 'cid_02: a full profile is saved trimmed and returned as {profile}');
  return next is(tests.cid_row(c), v -> 'profile', 'cid_02: ... the columns hold exactly what was returned');
  return next is((select settings from public.companies where id = c), before_settings, 'cid_02: ... companies.settings is untouched');
  return next is((select name from public.companies where id = c), before_name, 'cid_02: ... and so is the company name');
  return next is((select updated_by from public.companies where id = c), o, 'cid_02: ... updated_by is the caller');

  -- a key not sent stays unchanged
  v := tests.cid_set(o, c, '{"phone":"0912345678"}'::jsonb);
  return next is(v -> 'profile' ->> 'phone', '0912345678', 'cid_02: sending only the phone changes the phone');
  return next is(tests.cid_row(c) - 'phone', (full_ - 'phone') || jsonb_build_object('legal_name', 'شركة الأمل للتجارة المحدودة', 'name_en', 'Al Amal Trading Co. Ltd',
                   'tax_number', '300123456700003', 'email', 'info@amal.example'),
                 'cid_02: ... every field not sent keeps its value');

  -- json null and a blank text clear a field (and only that field)
  v := tests.cid_set(o, c, '{"tax_number":null,"commercial_registration":"   "}'::jsonb);
  return next ok(not (v ? 'error'), 'cid_02: null and a blank text are accepted');
  return next is((select array[tax_number, commercial_registration] from public.companies where id = c), array[null, null]::text[],
                 'cid_02: ... both clear their column');
  return next is((select legal_name from public.companies where id = c), 'شركة الأمل للتجارة المحدودة', 'cid_02: ... the others stay');
  return next is(v -> 'profile' -> 'tax_number', 'null'::jsonb, 'cid_02: ... the answer says null');

  -- the limits the checks hold, through the RPC
  return next is(tests.cid_set(o, c, jsonb_build_object('legal_name', repeat('ش', 200))) -> 'profile' ->> 'legal_name', repeat('ش', 200),
                 'cid_02: a legal name of 200 characters is accepted');
  return next is(tests.cid_set(o, c, jsonb_build_object('tax_number', repeat('1', 41))), tests.cid_vf('[{"field":"tax_number","code":"invalid"}]'),
                 'cid_02: a tax number of 41 characters is tax_number/invalid');
  return next is(tests.cid_set(o, c, jsonb_build_object('legal_name', 'a' || chr(8294) || 'b')), tests.cid_vf('[{"field":"legal_name","code":"invalid"}]'),
                 'cid_02: a bidi isolate in the legal name is legal_name/invalid');
  return next is(tests.cid_set(o, c, jsonb_build_object('address', 'a' || chr(8232) || 'b', 'city', 'a' || chr(8233) || 'b', 'email', 'a' || chr(8233) || '@c.d')),
                 tests.cid_vf('[{"field":"address","code":"invalid"},{"field":"city","code":"invalid"},{"field":"email","code":"invalid"}]'),
                 'cid_02: a line separator (U+2028) or a paragraph separator (U+2029) inside a text is {field, invalid}');
  return next is(tests.cid_set(o, c, jsonb_build_object('email', 'a@b')), tests.cid_vf('[{"field":"email","code":"invalid"}]'),
                 'cid_02: an email without a dot in its domain is email/invalid');
  return next is(tests.cid_set(o, c, jsonb_build_object('phone', '12')), tests.cid_vf('[{"field":"phone","code":"invalid"}]'),
                 'cid_02: a phone of 2 digits is phone/invalid');
end $$;

-- ------------------------------------------------------------------ 03 who may call it
create or replace function tests.test_cid_03_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.cid_new('cid03@x.test'); c uuid := (r ->> 'c')::uuid; c2 uuid := (r ->> 'c2')::uuid;
  v jsonb;
begin
  return next function_returns('public', 'company_profile_update', array['uuid', 'jsonb'], 'jsonb', 'cid_03: company_profile_update(uuid, jsonb) returns jsonb');
  return next is_definer('public', 'company_profile_update', array['uuid', 'jsonb'], 'cid_03: ... security definer');
  return next ok(has_function_privilege('authenticated', 'public.company_profile_update(uuid, jsonb)', 'execute'), 'cid_03: authenticated may execute it');
  return next ok(not has_function_privilege('anon', 'public.company_profile_update(uuid, jsonb)', 'execute'), 'cid_03: anon may not');

  -- settings.manage (the owner by default), as company_update_settings
  return next is(tests.cid_set((r ->> 'acc')::uuid, c, '{"tax_number":"1"}'::jsonb) ->> 'error', 'INSUFFICIENT_PERMISSION',
                 'cid_03: the accountant (no settings.manage) is refused');
  return next is(tests.cid_set((r ->> 'acc')::uuid, c, '{"tax_number":"1"}'::jsonb) -> 'detail', '{"permission":"settings.manage"}'::jsonb,
                 'cid_03: ... naming settings.manage');
  return next is(tests.cid_set((r ->> 'bm')::uuid, c, '{"tax_number":"1"}'::jsonb) ->> 'error', 'INSUFFICIENT_PERMISSION', 'cid_03: the branch manager is refused');
  return next is(tests.cid_set((r ->> 'cu')::uuid, c, '{"tax_number":"1"}'::jsonb) ->> 'error', 'INSUFFICIENT_PERMISSION', 'cid_03: the cashier is refused');
  return next is(tests.cid_set((r ->> 'o2')::uuid, c, '{"tax_number":"1"}'::jsonb) ->> 'error', 'NOT_A_MEMBER', 'cid_03: another company''s owner is refused');
  return next is(tests.cid_set((r ->> 'x')::uuid, c, '{"tax_number":"1"}'::jsonb) ->> 'error', 'NOT_A_MEMBER', 'cid_03: a stranger is refused');
  perform tests.as_anon();
  return next is(tests.inv_err(format($q$select public.company_profile_update(%L, '{"tax_number":"1"}'::jsonb)$q$, c)) ->> 'code',
                 'permission denied for function company_profile_update', 'cid_03: anon cannot call it');
  perform tests.as_postgres();
  return next is((select tax_number from public.companies where id = c), null, 'cid_03: ... nothing was written by any of them');
  return next is((select tax_number from public.companies where id = c2), null, 'cid_03: ... nor in the other company');

  -- the authorisation question is settings.manage itself: an override that grants it to the accountant lets the accountant save
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'settings.manage', true);
  v := tests.cid_set((r ->> 'acc')::uuid, c, '{"tax_number":"7"}'::jsonb);
  return next is(v -> 'profile' ->> 'tax_number', '7', 'cid_03: an accountant granted settings.manage by an override may save');
  -- a suspended member (here that accountant, still granted settings.manage) is no member any more
  update public.company_members set status = 'suspended' where company_id = c and user_id = (r ->> 'acc')::uuid;
  return next is(tests.cid_set((r ->> 'acc')::uuid, c, '{"tax_number":"8"}'::jsonb) ->> 'error', 'NOT_A_MEMBER',
                 'cid_03: ... until the accountant is suspended (a suspended member is no member)');
end $$;

-- ------------------------------------------------------------------ 04 a company that may not write
create or replace function tests.test_cid_04_read_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.cid_new('cid04@x.test'); c uuid := (r ->> 'c')::uuid; o uuid := (r ->> 'o')::uuid;
  s text;
begin
  perform tests.cid_set(o, c, '{"tax_number":"111"}'::jsonb);
  foreach s in array array['read_only', 'suspended'] loop
    perform tests.as_postgres();
    update public.companies set status = s where id = c;
    return next is(tests.cid_set(o, c, '{"tax_number":"222"}'::jsonb) ->> 'error', 'SUBSCRIPTION_READ_ONLY', format('cid_04: a %s company is refused', s));
    return next is((select tax_number from public.companies where id = c), '111', format('cid_04: ... (%s) and the stored value stays', s));
  end loop;
  -- a trial past its 3 days of grace is read-only too (private.company_write_allowed)
  update public.companies set status = 'trial', trial_ends_at = now() - interval '4 days' where id = c;
  return next is(tests.cid_set(o, c, '{"tax_number":"333"}'::jsonb) ->> 'error', 'SUBSCRIPTION_READ_ONLY', 'cid_04: a trial ended 4 days ago is refused');
  update public.companies set trial_ends_at = now() - interval '2 days' where id = c;
  return next is(tests.cid_set(o, c, '{"tax_number":"333"}'::jsonb) -> 'profile' ->> 'tax_number', '333', 'cid_04: ... within the grace it saves');
end $$;

-- ------------------------------------------------------------------ 05 the audit trail
create or replace function tests.test_cid_05_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.cid_new('cid05@x.test'); c uuid := (r ->> 'c')::uuid; o uuid := (r ->> 'o')::uuid;
  v_before bigint; v_row audit.log%rowtype;
begin
  select coalesce(max(id), 0) into v_before from audit.log;
  perform tests.cid_set(o, c, '{"legal_name":"شركة الأمل","tax_number":"300123"}'::jsonb);
  select * into v_row from audit.log a where a.id > v_before and a.company_id = c and a.table_name = 'companies' order by a.id desc limit 1;
  return next ok(v_row.id is not null, 'cid_05: the save writes an audit.log row on companies');
  return next is(v_row.action, 'update', 'cid_05: ... an update');
  return next is(v_row.record_id, c, 'cid_05: ... of this company');
  return next is(v_row.user_id, o, 'cid_05: ... by the caller');
  return next is(v_row.member_id, (select id from public.company_members where company_id = c and user_id = o), 'cid_05: ... with his member id');
  return next is(array[v_row.old_data ->> 'tax_number', v_row.new_data ->> 'tax_number'], array[null, '300123'],
                 'cid_05: ... the old and new tax number');
  return next is(v_row.new_data ->> 'legal_name', 'شركة الأمل', 'cid_05: ... and the new legal name');
  -- a refused call writes nothing
  select coalesce(max(id), 0) into v_before from audit.log;
  perform tests.cid_set(o, c, '{"phone":"abc"}'::jsonb);
  perform tests.cid_set((r ->> 'cu')::uuid, c, '{"phone":"0912345678"}'::jsonb);
  return next is((select count(*)::int from audit.log where id > v_before and company_id = c), 0, 'cid_05: a refused call writes no audit row');
end $$;

-- ------------------------------------------------------------------ 06 the public share page and the till carry the fields
create or replace function tests.test_cid_06_share_and_pos()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('cid06@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user');
  inv uuid; t text; v jsonb; b jsonb; d jsonb; k text;
  keys constant text[] := array['legal_name', 'name_en', 'tax_number', 'commercial_registration', 'address', 'city', 'country', 'phone', 'email'];
  cname text;
begin
  select name into cname from public.companies where id = c;
  inv := tests.shr_invoice(r);
  t := tests.shr_create(r, 'user', 'sales_invoice', inv);

  -- nothing set: name as before, each new key present and null
  v := tests.shr_view(t);
  perform tests.as_postgres();
  return next is(v -> 'company' ->> 'name', cname, 'cid_06: the share answer''s company.name is unchanged');
  foreach k in array keys loop
    return next ok(v -> 'company' ? k and v -> 'company' -> k = 'null'::jsonb, format('cid_06: ... company.%s is there and null while not set', k));
  end loop;
  b := tests.pos_boot(r, 'cash_u', 't1');
  return next is(b -> 'company' ->> 'name', cname, 'cid_06: pos_bootstrap''s company.name is unchanged');
  foreach k in array keys loop
    return next ok(b -> 'company' ? k and b -> 'company' -> k = 'null'::jsonb, format('cid_06: ... pos_bootstrap company.%s is there and null while not set', k));
  end loop;

  -- set: every page and the till see it
  perform tests.cid_set(o, c, jsonb_build_object('legal_name', 'شركة الأمل للتجارة', 'name_en', 'Al Amal Trading', 'tax_number', '300123456700003',
            'commercial_registration', 'CR-998', 'address', 'شارع المك نمر', 'city', 'الخرطوم', 'country', 'السودان',
            'phone', '+249 155 000 111', 'email', 'info@amal.example'));
  -- T7-A1 (20270122000001): a document keeps the seller as it was issued - the invoice shared above was posted with nothing set and still
  -- shows that; an invoice posted now carries the profile
  v := tests.shr_view(t);
  perform tests.as_postgres();
  -- T7-A3 carry: the whole company object (the name, every other key null)
  return next is(v -> 'company', jsonb_build_object('name', cname, 'legal_name', null, 'name_en', null, 'tax_number', null,
                   'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null),
                 'cid_06: the invoice posted before the profile was set still shows the seller as it was then (T7-A1)');
  v := tests.shr_view(tests.shr_create(r, 'user', 'sales_invoice', tests.shr_invoice(r)));
  perform tests.as_postgres();
  return next is(v -> 'company', jsonb_build_object('name', cname, 'legal_name', 'شركة الأمل للتجارة', 'name_en', 'Al Amal Trading',
                   'tax_number', '300123456700003', 'commercial_registration', 'CR-998', 'address', 'شارع المك نمر', 'city', 'الخرطوم',
                   'country', 'السودان', 'phone', '+249 155 000 111', 'email', 'info@amal.example'),
                 'cid_06: the share answer''s company carries the name and the nine fields');
  return next ok(v::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', 'cid_06: ... still no internal id in the answer');
  return next ok(v -> 'branch' ->> 'name_ar' is not null, 'cid_06: ... the branch is still there');
  -- the other document types of the page read the same company object
  d := tests.shr_view(tests.shr_create(r, 'user', 'customer_receipt',
         (tests.srcp_post(r, 'user', tests.srcp_pl(r, tests.tr_k(r, 'cc'), 1000)) ->> 'id')::uuid));
  perform tests.as_postgres();
  return next is(d -> 'company' ->> 'tax_number', '300123456700003', 'cid_06: a shared receipt carries the tax number too');

  b := tests.pos_boot(r, 'cash_u', 't1');
  return next is((b -> 'company') - array['id', 'base_currency', 'timezone', 'logo_path', 'settings'],
                 v -> 'company', 'cid_06: pos_bootstrap''s company carries the same name and nine fields');
  b := tests.pos_dl(r, 'cash_u', 't1', now() - interval '1 hour');
  return next is(b -> 'company' ->> 'commercial_registration', 'CR-998', 'cid_06: pos_delta carries them too (the common part)');
  return next ok(not (b -> 'company' -> 'settings' ?| keys), 'cid_06: ... never inside company.settings');
  return next is(b -> 'company' ->> 'logo_path', null, 'cid_06: ... next to the unchanged logo_path');
  perform tests.as_postgres();
end $$;
