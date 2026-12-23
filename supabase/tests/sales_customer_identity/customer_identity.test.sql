-- M5 (migration 20270121000005): a customer's type and legal data (بيانات العميل القانونية): customers.customer_type, tax_number,
-- commercial_registration, national_id, contact_name, email; customer_upsert, the customers import, the POS feed, the national ID's privacy.
--   cli_01 the columns and their checks, the cash customer's check, the column privileges (national_id is not readable through the table)
--   cli_02 the backfill block of the migration (a copy; scripts/__tests__/customer-type-backfill-drift.test.mjs keeps it identical)
--   cli_03 the type: onboarding's cash customer, the default of a new customer by the company's activity, explicit, invalid
--   cli_04 customer_upsert: create and update the legal data, trimming, blank / null clears, "not sent stays", validation
--   cli_05 the cash customer keeps its protections (always an individual, no legal identifiers)
--   cli_06 permissions: sales.customers.manage, a branch-limited manager and the customers he sees
--   cli_07 duplicate tax number / commercial registration: saved with a warning naming the other customer, only among visible customers
--   cli_08 the national ID: customer_national_id (manage + visible), the table refuses it, audit_log_list hides it from the others
--   cli_09 the POS feed: type, tax number and registration; never the national ID, the e-mail or the contact; old payload keys unchanged
--   cli_10 the import: the new optional columns, the old file, warnings (visible customers only), the stored job keeps no warning
--   cli_11 fix round 1 (I1): the three numbers are stored with ASCII digits (customer_upsert, the import, the database check), and the
--          duplicate check still matches the Arabic-Indic / Persian and Latin forms; (m4) apply's setting is cleared after its rows
-- Helpers: sales/customers.test.sql (tests.sal_new), sales/invoices.test.sql (tests.sinv_new: owner `user`, branches MAIN and B, cashier
-- `cash_u`, branch manager `bm_u` of B only), pos/sync.test.sql (tests.pos_new: terminal t1 of MAIN), pos/bootstrap_delta.test.sql
-- (tests.pos_boot, tests.pos_dl), inventory (tests.tr_k, tests.inv_err).

-- the migration's backfill statement (a copy; scripts/__tests__/customer-type-backfill-drift.test.mjs keeps the copy identical);
-- returns the rows it updated
create or replace function tests.cli_run_backfill()
returns int language plpgsql as $$
declare v_n int;
begin
-- ==== BEGIN BACKFILL M5-TYPE ====
update public.customers c
   set customer_type = case when c.is_cash_customer then 'individual' else 'company' end
 where c.customer_type is null;
-- ==== END BACKFILL M5-TYPE ====
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- customer_upsert as a user of the fixture (`user`, `bm_u`, ...): the result
create or replace function tests.cli_up(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.customer_upsert(tests.tr_k(r, 'company'), p_payload);
end $$;

-- the same, caught: {code, detail} or null
create or replace function tests.cli_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.customer_upsert(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

-- the validation errors of a payload as "field/code ..." (in the RPC's order)
create or replace function tests.cli_verrs(r jsonb, p_user text, p_payload jsonb)
returns text language sql as $$
  select string_agg((e ->> 'field') || '/' || (e ->> 'code'), ' ' order by n)
    from jsonb_array_elements(tests.cli_err(r, p_user, p_payload) -> 'detail' -> 'errors') with ordinality x(e, n) $$;

-- a stored customer row (read as postgres)
create or replace function tests.cli_row(p_id uuid)
returns public.customers language plpgsql as $$
declare v public.customers%rowtype;
begin
  perform tests.as_postgres();
  select * into v from public.customers where id = p_id;
  return v;
end $$;

-- the warnings of a result as "code:field:party_code ..." (or "code:field:row<first_row>" for an earlier row of the file)
create or replace function tests.cli_warns(p_res jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg((w ->> 'code') || ':' || (w ->> 'field') || ':' || coalesce(w ->> 'party_code', 'row' || (w ->> 'first_row')), ' ' order by n), '')
    from jsonb_array_elements(coalesce(p_res -> 'warnings', '[]'::jsonb)) with ordinality x(w, n) $$;

-- ------------------------------------------------------------------ cli_01 the columns, the checks, the privileges
create or replace function tests.test_cli_01_columns()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli01@x.test'); c uuid := tests.tr_k(r, 'company'); v_id uuid; v_col text;
begin
  perform tests.as_postgres();
  return next col_not_null('public', 'customers', 'customer_type', 'customer_type is not null');
  return next col_default_is('public', 'customers', 'customer_type', 'individual', '... and defaults to individual');
  foreach v_col in array array['tax_number', 'commercial_registration', 'national_id', 'contact_name', 'email'] loop
    return next col_is_null('public', 'customers', v_col, v_col || ' is nullable');
    return next col_type_is('public', 'customers', v_col, 'text', '... text');
  end loop;
  v_id := tests.party(c, 'customer');
  return next is((tests.cli_row(v_id)).customer_type, 'individual', 'a row written without a type is an individual');
  perform tests.as_postgres();
  return next throws_ok(format($q$update public.customers set customer_type = 'shop' where id = %L$q$, v_id), '23514', null, 'a type other than individual / company is refused');
  return next throws_ok(format($q$update public.customers set tax_number = ' 123' where id = %L$q$, v_id), '23514', null, 'an untrimmed tax number is refused');
  return next throws_ok(format($q$update public.customers set tax_number = '' where id = %L$q$, v_id), '23514', null, '... a blank one');
  return next throws_ok(format($q$update public.customers set tax_number = %L where id = %L$q$, repeat('1', 41), v_id), '23514', null, '... one over 40');
  return next throws_ok(format($q$update public.customers set commercial_registration = %L where id = %L$q$, repeat('1', 61), v_id), '23514', null,
    'a registration over 60 is refused');
  return next throws_ok(format($q$update public.customers set national_id = %L where id = %L$q$, '12' || chr(8238) || '34', v_id), '23514', null,
    'a national ID with a bidi override is refused');
  return next throws_ok(format($q$update public.customers set contact_name = %L where id = %L$q$, 'a' || chr(10) || 'b', v_id), '23514', null,
    'a contact name with a line break is refused');
  return next throws_ok(format($q$update public.customers set email = 'not-an-email' where id = %L$q$, v_id), '23514', null, 'an e-mail without @ is refused');
  -- fix round 1 (I1): the three numbers hold ASCII digits only (Arabic-Indic U+0660.., Persian U+06F0..); the contact name keeps its digits
  return next throws_ok(format($q$update public.customers set tax_number = %L where id = %L$q$, '٣٠٠', v_id), '23514', null,
    'a tax number with Arabic-Indic digits is refused by the database');
  return next throws_ok(format($q$update public.customers set commercial_registration = %L where id = %L$q$, 'CR ۱۲', v_id), '23514', null,
    '... a registration with Persian digits');
  return next throws_ok(format($q$update public.customers set national_id = %L where id = %L$q$, '١٢٣', v_id), '23514', null, '... a national ID too');
  return next lives_ok(format($q$update public.customers set contact_name = %L where id = %L$q$, 'مكتب ٣', v_id), '... a contact name keeps them');
  return next lives_ok(format($q$update public.customers set customer_type = 'company', tax_number = '300-123', commercial_registration = 'CR 55',
                                 national_id = '1234567', contact_name = 'أحمد', email = 'a@example.com' where id = %L$q$, v_id), 'valid values are stored');
  return next throws_ok(format($q$update public.customers set customer_type = 'company' where company_id = %L and is_cash_customer$q$, c), '23514', null,
    'the cash customer is never a company (database check)');
  return next throws_ok(format($q$update public.customers set tax_number = '1' where company_id = %L and is_cash_customer$q$, c), '23514', null,
    '... and holds no tax number');
  return next throws_ok(format($q$update public.customers set national_id = '1' where company_id = %L and is_cash_customer$q$, c), '23514', null,
    '... nor a national ID');
  -- the privileges: no table-level SELECT, every column but national_id
  return next ok(not has_table_privilege('authenticated', 'public.customers', 'SELECT'), 'authenticated has no table-level SELECT on customers');
  return next ok(not has_column_privilege('authenticated', 'public.customers', 'national_id', 'SELECT'), '... nor SELECT on national_id');
  return next is((select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
                   where a.attrelid = 'public.customers'::regclass and a.attnum > 0 and not a.attisdropped
                     and not has_column_privilege('authenticated', 'public.customers', a.attname, 'SELECT')), 'national_id,passport_no',
                 '... and SELECT on every other column (T009: the passport number is hidden with it)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format($q$select national_id from public.customers where company_id = %L$q$, c), '42501', null,
    'even the owner cannot read national_id through the table');
  return next throws_ok(format($q$select * from public.customers where company_id = %L$q$, c), '42501', null, '... nor with select *');
  return next is((select count(*)::int from public.customers where company_id = c and tax_number = '300-123'), 1,
    'the other new columns are readable (RLS as before)');
end $$;

-- ------------------------------------------------------------------ cli_02 the backfill
create or replace function tests.test_cli_02_backfill()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli02@x.test'); c uuid := tests.tr_k(r, 'company');
begin
  -- the rows as they were before M5 (no type): the column made nullable inside this test only (rolled back)
  perform tests.as_postgres();
  alter table public.customers alter column customer_type drop not null;
  update public.customers set customer_type = null where company_id = c;
  return next is(tests.cli_run_backfill(), (select count(*)::int from public.customers where company_id = c),
                 'the backfill sets every customer without a type');
  return next is((select customer_type from public.customers where company_id = c and is_cash_customer), 'individual', 'the cash customer is an individual');
  return next is((select string_agg(distinct customer_type, ',') from public.customers where company_id = c and not is_cash_customer), 'company',
                 'every other existing customer is a company');
  return next is(tests.cli_run_backfill(), 0, 'a second run changes nothing');
end $$;

-- ------------------------------------------------------------------ cli_03 the type
create or replace function tests.test_cli_03_type()
returns setof text language plpgsql as $$
declare
  v_act text; r jsonb; v_res jsonb; v_id uuid;
begin
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    r := tests.sal_new('cli03' || v_act || '@x.test', v_act);
    perform tests.as_postgres();
    return next is((select customer_type from public.customers where company_id = tests.tr_k(r, 'company') and is_cash_customer), 'individual',
                   v_act || ': onboarding''s cash customer is an individual');
    v_res := tests.cli_up(r, 'user', '{"name":"بلا نوع"}');
    return next is((tests.cli_row((v_res ->> 'id')::uuid)).customer_type, case when v_act = 'wholesale' then 'company' else 'individual' end,
                   v_act || ': a new customer without a type takes the company''s default (wholesale = company, else individual)');
    return next is(v_res ->> 'customer_type', case when v_act = 'wholesale' then 'company' else 'individual' end, '... and the result says which');
    v_res := tests.cli_up(r, 'user', '{"name":"نوع فارغ","customer_type":null}');
    return next is((tests.cli_row((v_res ->> 'id')::uuid)).customer_type, case when v_act = 'wholesale' then 'company' else 'individual' end,
                   v_act || ': a json null type on a create is the default too');
  end loop;
  v_id := (tests.cli_up(r, 'user', '{"name":"شركة","customer_type":"company"}') ->> 'id')::uuid;
  return next is((tests.cli_row(v_id)).customer_type, 'company', 'an explicit type is stored');
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'name', 'شركة 2'));
  return next is((tests.cli_row(v_id)).customer_type, 'company', 'a type not sent stays');
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'customer_type', ' individual '));
  return next is((tests.cli_row(v_id)).customer_type, 'individual', 'the type is changed (trimmed)');
  return next is(tests.cli_verrs(r, 'user', jsonb_build_object('id', v_id, 'customer_type', null)), 'customer_type/invalid', 'null on an update: invalid');
  return next is(tests.cli_verrs(r, 'user', '{"name":"x","customer_type":"shop"}'), 'customer_type/invalid', 'an unknown type: invalid');
  return next is(tests.cli_verrs(r, 'user', '{"name":"x","customer_type":1}'), 'customer_type/invalid', 'a number: invalid');
end $$;

-- ------------------------------------------------------------------ cli_04 customer_upsert: the legal data
create or replace function tests.test_cli_04_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli04@x.test'); v_res jsonb; v_id uuid; v public.customers%rowtype; v_n int;
begin
  v_res := tests.cli_up(r, 'user', jsonb_build_object('name', 'مؤسسة النيل', 'customer_type', 'company', 'tax_number', ' 300-123 ',
             'commercial_registration', chr(160) || 'س ت 4455', 'contact_name', ' أحمد علي ', 'email', ' info@example.com '));
  v_id := (v_res ->> 'id')::uuid;
  v := tests.cli_row(v_id);
  return next ok(v.customer_type = 'company' and v.tax_number = '300-123' and v.commercial_registration = 'س ت 4455' and v.contact_name = 'أحمد علي'
                 and v.email = 'info@example.com' and v.national_id is null, 'every field is stored, trimmed (spaces and no-break spaces)');
  return next is(v_res -> 'warnings', '[]'::jsonb, 'no warning when nothing is shared with another customer');
  -- "not sent stays"
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'phone', '0912345678'));
  v := tests.cli_row(v_id);
  return next ok(v.tax_number = '300-123' and v.commercial_registration = 'س ت 4455' and v.contact_name = 'أحمد علي' and v.email = 'info@example.com',
                 'keys not sent keep their value');
  -- a company field for an individual and a national ID for a company are accepted (the form shows only the relevant fields)
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'national_id', '1234567'));
  return next is((tests.cli_row(v_id)).national_id, '1234567', 'a national ID on a company is accepted');
  v_id := (tests.cli_up(r, 'user', '{"name":"فرد","customer_type":"individual","tax_number":"999","commercial_registration":"77"}') ->> 'id')::uuid;
  v := tests.cli_row(v_id);
  return next ok(v.customer_type = 'individual' and v.tax_number = '999' and v.commercial_registration = '77',
                 'a tax number and a registration on an individual are accepted (a trader may have them)');
  -- a blank text or a json null clears
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'tax_number', '   ', 'commercial_registration', null));
  v := tests.cli_row(v_id);
  return next ok(v.tax_number is null and v.commercial_registration is null, 'a blank text and a json null clear a field');
  -- validation: every error at once, nothing written
  select count(*)::int into v_n from public.customers where company_id = tests.tr_k(r, 'company');
  return next is(tests.cli_verrs(r, 'user', jsonb_build_object('name', 'خطأ', 'tax_number', repeat('1', 41), 'commercial_registration', repeat('2', 61),
                   'national_id', '12' || chr(8238) || '34', 'contact_name', repeat('ا', 201), 'email', 'a@b')),
                 'tax_number/invalid commercial_registration/invalid national_id/invalid contact_name/invalid email/invalid',
                 'too long, a bidi override, an e-mail without a dot in its domain: each field is named');
  return next is(tests.cli_verrs(r, 'user', jsonb_build_object('name', 'خطأ', 'tax_number', 123, 'email', true)), 'tax_number/invalid email/invalid',
                 'a value that is not a string: invalid');
  return next is(tests.cli_verrs(r, 'user', jsonb_build_object('name', 'خطأ', 'contact_name', 'أ' || chr(9) || 'ب', 'email', 'a b@example.com')),
                 'contact_name/invalid email/invalid', 'a tab, a space in an e-mail: invalid');
  return next is(tests.cli_verrs(r, 'user', jsonb_build_object('name', '', 'tax_number', repeat('1', 41))), 'name/invalid tax_number/invalid',
                 'the M5 errors come with the others');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.customers where company_id = tests.tr_k(r, 'company')), v_n, 'nothing was written by a refused call');
  -- the longest accepted values
  v_id := (tests.cli_up(r, 'user', jsonb_build_object('name', 'حدود', 'tax_number', repeat('1', 40), 'commercial_registration', repeat('2', 60),
             'national_id', repeat('3', 40), 'contact_name', repeat('ا', 200), 'email', repeat('a', 240) || '@x.sd')) ->> 'id')::uuid;
  return next is(char_length((tests.cli_row(v_id)).commercial_registration), 60, 'the longest values are accepted');
end $$;

-- ------------------------------------------------------------------ cli_05 the cash customer
create or replace function tests.test_cli_05_cash_customer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli05@x.test'); v_cash uuid := tests.tr_k(r, 'cash_cust'); x jsonb;
begin
  x := tests.cli_err(r, 'user', jsonb_build_object('id', v_cash, 'customer_type', 'company'));
  return next is(x ->> 'code', 'IN_USE', 'the cash customer cannot become a company');
  return next is(x -> 'detail', '{"field":"customer_type","reason":"cash_customer"}'::jsonb, '... IN_USE {field, reason:cash_customer}');
  return next is(tests.cli_err(r, 'user', jsonb_build_object('id', v_cash, 'tax_number', '1')) -> 'detail',
                 '{"field":"tax_number","reason":"cash_customer"}'::jsonb, '... nor hold a tax number');
  return next is(tests.cli_err(r, 'user', jsonb_build_object('id', v_cash, 'commercial_registration', '1')) -> 'detail',
                 '{"field":"commercial_registration","reason":"cash_customer"}'::jsonb, '... nor a registration');
  return next is(tests.cli_err(r, 'user', jsonb_build_object('id', v_cash, 'national_id', '1')) -> 'detail',
                 '{"field":"national_id","reason":"cash_customer"}'::jsonb, '... nor a national ID');
  return next is(tests.cli_err(r, 'user', jsonb_build_object('id', v_cash, 'customer_type', 'individual', 'tax_number', null, 'name', 'نقدي')), null,
                 'sending individual and clearing what it does not hold is accepted');
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_cash, 'contact_name', 'المحاسب', 'email', 'cash@example.com'));
  return next ok((tests.cli_row(v_cash)).contact_name = 'المحاسب' and (tests.cli_row(v_cash)).customer_type = 'individual',
                 'its contact and e-mail may be edited, as its name; it stays an individual');
  return next is(tests.cli_err(r, 'user', jsonb_build_object('id', v_cash, 'currency', 'USD')) -> 'detail',
                 '{"field":"currency","reason":"cash_customer"}'::jsonb, 'its earlier protections are unchanged');
end $$;

-- ------------------------------------------------------------------ cli_06 permissions
create or replace function tests.test_cli_06_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli06@x.test'); v_main uuid := tests.tr_k(r, 'main'); v_b uuid := tests.tr_k(r, 'b');
  v_m uuid; v_bc uuid; v_all uuid;
begin
  v_m := (tests.cli_up(r, 'user', jsonb_build_object('name', 'عميل الرئيسي', 'branch_ids', jsonb_build_array(v_main))) ->> 'id')::uuid;
  v_bc := (tests.cli_up(r, 'user', jsonb_build_object('name', 'عميل ب', 'branch_ids', jsonb_build_array(v_b))) ->> 'id')::uuid;
  v_all := (tests.cli_up(r, 'user', '{"name":"عميل الجميع"}') ->> 'id')::uuid;
  return next is(tests.cli_err(r, 'cash_u', jsonb_build_object('id', v_all, 'tax_number', '1')) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'a cashier (no sales.customers.manage) writes nothing');
  return next is(tests.cli_err(r, 'bm_u', jsonb_build_object('id', v_bc, 'tax_number', '55', 'national_id', '66', 'customer_type', 'company')), null,
                 'the branch manager of B sets the legal data of a customer of B');
  return next ok((tests.cli_row(v_bc)).tax_number = '55' and (tests.cli_row(v_bc)).national_id = '66', '... stored');
  return next is(tests.cli_err(r, 'bm_u', jsonb_build_object('id', v_all, 'commercial_registration', '77')), null,
                 '... and of a customer open to every branch (like its name and phone; the credit terms stay locked)');
  return next is(tests.cli_err(r, 'bm_u', jsonb_build_object('id', v_m, 'tax_number', '1')) ->> 'code', 'NOT_FOUND',
                 '... but not of a customer of MAIN only (NOT_FOUND, as before)');
  return next is((tests.cli_row(v_m)).tax_number, null, '... which keeps nothing');
end $$;

-- ------------------------------------------------------------------ cli_07 duplicates: a warning, never a refusal, never a leak
create or replace function tests.test_cli_07_duplicates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli07@x.test'); v_main uuid := tests.tr_k(r, 'main'); v_b uuid := tests.tr_k(r, 'b');
  v_a uuid; v_res jsonb; v_id uuid; v_hidden uuid; w jsonb;
begin
  v_res := tests.cli_up(r, 'user', '{"name":"الأول","code":"A1","customer_type":"company","tax_number":"300-123","commercial_registration":"CR-9"}');
  v_a := (v_res ->> 'id')::uuid;
  -- the same numbers, written another way (case, dashes, spaces, Arabic-Indic digits): saved, with one warning per field
  v_res := tests.cli_up(r, 'user', '{"name":"الثاني","code":"A2","tax_number":"٣٠٠ ١٢٣","commercial_registration":"cr 9"}');
  v_id := (v_res ->> 'id')::uuid;
  return next ok(v_id is not null and (tests.cli_row(v_id)).tax_number = '300 123',
                 'a tax number another customer has is saved (as typed, its digits ASCII: fix round 1 I1)');
  return next is(tests.cli_warns(v_res), 'TAX_NUMBER_IN_USE:tax_number:A1 COMMERCIAL_REGISTRATION_IN_USE:commercial_registration:A1',
                 '... with a warning for each shared number, naming that customer');
  w := v_res -> 'warnings' -> 0;
  return next is(w, jsonb_build_object('code', 'TAX_NUMBER_IN_USE', 'field', 'tax_number', 'party_id', v_a, 'party_code', 'A1',
                                        'party_name', 'الأول', 'count', 1), '... {code, field, party_id, party_code, party_name, count} (the suppliers'' shape)');
  -- an update that does not send the number: no warning; its own number: no warning against itself
  return next is(tests.cli_warns(tests.cli_up(r, 'user', jsonb_build_object('id', v_a, 'name', 'الأول 2'))), '', 'a number not sent is not compared');
  return next is(tests.cli_warns(tests.cli_up(r, 'user', jsonb_build_object('id', v_a, 'tax_number', '300123', 'commercial_registration', null))),
                 'TAX_NUMBER_IN_USE:tax_number:A2', 'a customer is not compared with itself; the other holder is named');
  -- two other holders: the first by code, and the count
  v_res := tests.cli_up(r, 'user', '{"name":"الثالث","code":"A3","tax_number":"300 123"}');
  return next is(v_res -> 'warnings' -> 0 ->> 'party_code', 'A1', 'two other holders: the first by code is named');
  return next is(v_res -> 'warnings' -> 0 ->> 'count', '2', '... and both are counted');
  -- a customer the caller cannot see: no warning at all (the branch manager of B and a customer of MAIN only)
  v_hidden := (tests.cli_up(r, 'user', jsonb_build_object('name', 'مخفي', 'code', 'H1', 'tax_number', 'SECRET-1', 'branch_ids', jsonb_build_array(v_main))) ->> 'id')::uuid;
  v_res := tests.cli_up(r, 'bm_u', '{"name":"من ب","code":"B1","tax_number":"secret 1"}');
  return next ok((v_res ->> 'id') is not null, 'the branch manager of B saves a number a customer of MAIN holds');
  return next is(v_res -> 'warnings', '[]'::jsonb, '... and learns nothing of it (no warning)');
  return next ok(v_res::text !~ 'H1' and v_res::text !~ v_hidden::text and v_res::text !~ 'مخفي', '... nothing of that customer is in the answer');
  return next is(tests.cli_warns(tests.cli_up(r, 'user', '{"name":"المالك","code":"O1","tax_number":"SECRET1"}')),
                 'TAX_NUMBER_IN_USE:tax_number:B1', 'the owner (every branch) is warned, naming the first holder by code');
  -- a customer open to every branch is visible to the branch manager: warned
  return next is(tests.cli_warns(tests.cli_up(r, 'bm_u', jsonb_build_object('name', 'من ب 2', 'code', 'B2', 'commercial_registration', 'cr9',
                                                                             'branch_ids', jsonb_build_array(v_b)))),
                 'COMMERCIAL_REGISTRATION_IN_USE:commercial_registration:A2', 'the branch manager is warned about a customer he can see');
end $$;

-- ------------------------------------------------------------------ cli_08 the national ID: who reads it
create or replace function tests.test_cli_08_national_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli08@x.test'); c uuid := tests.tr_k(r, 'company'); v_main uuid := tests.tr_k(r, 'main'); v_b uuid := tests.tr_k(r, 'b');
  v_m uuid; v_bc uuid; v_acc uuid; v_aud uuid; x jsonb; v_items jsonb;
begin
  v_m := (tests.cli_up(r, 'user', jsonb_build_object('name', 'فرد الرئيسي', 'national_id', 'NID-MAIN-77', 'branch_ids', jsonb_build_array(v_main))) ->> 'id')::uuid;
  v_bc := (tests.cli_up(r, 'user', jsonb_build_object('name', 'فرد ب', 'national_id', 'NID-B-88', 'branch_ids', jsonb_build_array(v_b))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.customer_national_id(c, v_m), jsonb_build_object('customer_id', v_m, 'national_id', 'NID-MAIN-77', 'passport_no', null),
                 'customer_national_id: the owner reads it');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is(public.customer_national_id(c, v_bc) ->> 'national_id', 'NID-B-88', 'the branch manager of B reads it for a customer of B');
  return next is(tests.inv_err(format($q$select public.customer_national_id(%L, %L)$q$, c, v_m)) ->> 'code', 'NOT_FOUND',
                 '... not for a customer of MAIN only (NOT_FOUND)');
  return next is(tests.inv_err(format($q$select public.customer_national_id(%L, %L)$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND',
                 'an unknown customer: NOT_FOUND');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.customer_national_id(%L, %L)$q$, c, v_m)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'a cashier: INSUFFICIENT_PERMISSION');
  return next throws_ok(format($q$select national_id from public.customers where company_id = %L$q$, c), '42501', null,
                        'a cashier cannot read it through the table');
  return next is((select count(*)::int from public.customers where company_id = c and id in (v_m, v_bc)), 2,
                 '... though he still reads the customers themselves (the POS and the sale form)');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(tests.inv_err(format($q$select public.customer_national_id(%L, %L)$q$, c, v_m)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'a storekeeper: INSUFFICIENT_PERMISSION');

  -- the audit trail: the row images of customers carry national_id only for a caller who may read it
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.cli08@x.test'); perform tests.add_member(c, v_acc, 'accountant', null);
  v_aud := tests.create_user('aud.cli08@x.test'); perform tests.add_member(c, v_aud, 'accountant', array['B']);
  perform tests.as_user(v_acc);
  v_items := public.audit_log_list(c, jsonb_build_object('table_name', 'customers', 'record_id', v_m)) -> 'items';
  return next ok(jsonb_array_length(v_items) >= 1 and (v_items -> 0 -> 'new_data' ->> 'national_id') = 'NID-MAIN-77',
                 'audit_log_list: an accountant (audit.view and sales.customers.manage, every branch) sees the national ID in the row image');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'sales.customers.manage', false);
  perform tests.as_user(v_acc);
  v_items := public.audit_log_list(c, jsonb_build_object('table_name', 'customers', 'record_id', v_m)) -> 'items';
  return next ok(jsonb_array_length(v_items) >= 1 and not (v_items -> 0 -> 'new_data' ? 'national_id')
                 and (v_items -> 0 -> 'new_data' ->> 'name') = 'فرد الرئيسي', 'without sales.customers.manage: the row is listed without the national ID');
  return next ok(v_items::text !~ 'NID-MAIN-77', '... nowhere in the answer');
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and role_code = 'accountant' and permission = 'sales.customers.manage';
  perform tests.as_user(v_aud);
  v_items := public.audit_log_list(c, jsonb_build_object('table_name', 'customers')) -> 'items';
  return next ok(v_items::text !~ 'NID-MAIN-77', 'an accountant of B only: not the national ID of a customer of MAIN');
  return next ok(v_items::text ~ 'NID-B-88', '... but that of a customer of B');
  return next ok(exists (select 1 from jsonb_array_elements(v_items) e where e ->> 'record_id' = v_m::text),
                 '... the rows of the MAIN customer are still listed (without the number)');
  -- nothing that prints or shares reads it
  return next ok((select bool_and(p.prosrc !~ 'national_id') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where (n.nspname, p.proname) in (('public', 'public_document_view'), ('private', 'pos_customers_json'), ('private', 'pos_common_json'),
                                                    ('public', 'pos_bootstrap'), ('public', 'pos_delta'))),
                 'the share page and the POS feed never name national_id');
end $$;

-- ------------------------------------------------------------------ cli_09 the POS feed
create or replace function tests.test_cli_09_pos()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('cli09@x.test'); o jsonb; x jsonb; v_since timestamptz;
begin
  perform tests.cli_up(r, 'user', jsonb_build_object('id', tests.tr_k(r, 'cc'), 'customer_type', 'company', 'tax_number', '300-777',
             'commercial_registration', 'CR-77', 'national_id', 'NID-POS-99', 'contact_name', 'جهة الاتصال', 'email', 'pos@example.com'));
  o := tests.pos_boot(r, 'cash_u', 't1');
  x := (select e from jsonb_array_elements(o -> 'customers') e where e ->> 'id' = r ->> 'cc');
  return next ok(x ->> 'customer_type' = 'company' and x ->> 'tax_number' = '300-777' and x ->> 'commercial_registration' = 'CR-77',
                 'pos_bootstrap: a customer carries its type, tax number and registration');
  return next ok(not (x ? 'national_id') and not (x ? 'email') and not (x ? 'contact_name'), '... never the national ID, the e-mail or the contact');
  return next ok(o::text !~ 'NID-POS-99' and o::text !~ 'pos@example.com', '... nowhere in the bootstrap');
  return next ok(x ?& array['id', 'code', 'name', 'phone', 'currency', 'price_list_id', 'credit_limit', 'payment_terms_days', 'is_cash_customer',
                            'is_active', 'balance'], 'the keys an older device reads are all still there');
  x := (select e from jsonb_array_elements(o -> 'customers') e where (e ->> 'is_cash_customer')::boolean);
  return next ok(x ->> 'customer_type' = 'individual' and x -> 'tax_number' = 'null'::jsonb, 'the cash customer: an individual without a tax number');
  v_since := now() - interval '1 minute';
  perform tests.cli_up(r, 'user', jsonb_build_object('id', tests.tr_k(r, 'cc'), 'tax_number', '300-778'));
  o := tests.pos_dl(r, 'cash_u', 't1', v_since);
  x := (select e from jsonb_array_elements(o -> 'customers') e where e ->> 'id' = r ->> 'cc');
  return next is(x ->> 'tax_number', '300-778', 'pos_delta carries the changed tax number');
  return next ok(o::text !~ 'NID-POS-99', '... and never the national ID');
end $$;

-- ------------------------------------------------------------------ cli_10 the import
create or replace function tests.test_cli_10_import()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli10@x.test'); c uuid := tests.tr_k(r, 'company'); v_main uuid := tests.tr_k(r, 'main'); v jsonb; v_job jsonb; v_id uuid;
begin
  perform tests.cli_up(r, 'user', jsonb_build_object('name', 'قديم', 'code', 'OLD1', 'tax_number', '300-555', 'branch_ids', jsonb_build_array(v_main)));
  -- the new columns, the Arabic type names
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.import_customers_validate(c, jsonb_build_array(
         jsonb_build_object('name', 'شركة أ', 'customer_type', 'شركة', 'tax_number', ' 777 ', 'commercial_registration', 'CR 1', 'contact_name', 'م. أحمد',
                            'email', 'a@example.org'),
         jsonb_build_object('name', 'فرد ب', 'customer_type', 'فرد', 'national_id', 1234567),
         jsonb_build_object('name', 'شركة ج', 'customer_type', 'Company', 'tax_number', '300555')));
  return next is(v ->> 'valid', 'true', 'a file with the new columns is valid');
  return next ok(v -> 'preview' -> 0 ->> 'customer_type' = 'company' and v -> 'preview' -> 0 ->> 'tax_number' = '777'
                 and v -> 'preview' -> 0 ->> 'commercial_registration' = 'CR 1' and v -> 'preview' -> 0 ->> 'contact_name' = 'م. أحمد'
                 and v -> 'preview' -> 0 ->> 'email' = 'a@example.org', 'the preview carries them (trimmed; «شركة» = company)');
  return next ok(v -> 'preview' -> 1 ->> 'customer_type' = 'individual' and v -> 'preview' -> 1 ->> 'national_id' = '1234567',
                 '«فرد» = individual; a number cell is read as its text');
  return next is(tests.cli_warns(v), 'TAX_NUMBER_IN_USE:tax_number:OLD1', 'a tax number an existing customer holds: a warning, the file stays valid');
  return next is(v -> 'warnings' -> 0 ->> 'row', '3', '... naming the row');
  return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(v -> 'warnings' -> 0) k), 'code,count,field,party_code,party_id,party_name,row',
                 '... {code, row, field, party_id, party_code, party_name, count}: the suppliers'' import shape');
  -- the rules
  v := public.import_customers_validate(c, jsonb_build_array(
         jsonb_build_object('name', 'خطأ', 'customer_type', 'متجر', 'tax_number', repeat('1', 41), 'email', 'x@y', 'national_id', 'a' || chr(8238) || 'b',
                            'commercial_registration', repeat('2', 61), 'contact_name', true)));
  return next is((select string_agg((e ->> 'field') || '/' || (e ->> 'code'), ' ' order by e ->> 'field') from jsonb_array_elements(v -> 'errors') e),
                 'commercial_registration/invalid contact_name/invalid customer_type/invalid email/invalid national_id/invalid tax_number/invalid',
                 'each wrong new cell is named, by row and field');
  return next ok(v::text !~ chr(8238), '... and its value is not echoed');
  -- in the file twice: the later row is warned
  v := public.import_customers_validate(c, jsonb_build_array(jsonb_build_object('name', 'س', 'commercial_registration', 'R-1'),
                                                             jsonb_build_object('name', 'ص', 'commercial_registration', 'r1')));
  return next ok(v ->> 'valid' = 'true' and tests.cli_warns(v) = 'COMMERCIAL_REGISTRATION_IN_USE:commercial_registration:row1' and v -> 'warnings' -> 0 ->> 'row' = '2',
                 'the same registration twice in the file: a warning on the later row (first_row), still valid');
  return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(v -> 'warnings' -> 0) k), 'code,field,first_row,row',
                 '... {code, row, field, first_row}: the suppliers'' import shape');
  -- an old file: the type is the company's default, nothing else is set
  v := public.import_customers_validate(c, jsonb_build_array(jsonb_build_object('name', 'ملف قديم', 'phone', '0911111111')));
  return next ok(v ->> 'valid' = 'true' and v -> 'preview' -> 0 ->> 'customer_type' = 'individual' and v -> 'preview' -> 0 -> 'tax_number' = 'null'::jsonb,
                 'a file without the new columns: the default type (supermarket = individual), no legal data');
  -- the branch manager of B does not see OLD1 (MAIN only): no warning
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  v := public.import_customers_validate(c, jsonb_build_array(jsonb_build_object('name', 'من ب', 'tax_number', '300555')));
  return next ok(v ->> 'valid' = 'true' and v -> 'warnings' = '[]'::jsonb and v::text !~ 'OLD1', 'a branch-limited importer is not warned about a customer he cannot see');
  -- apply: stored; the live answer carries the warnings, the stored job none (and no national ID anywhere in it)
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.import_customers_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(
         jsonb_build_object('name', 'مستورد', 'customer_type', 'company', 'tax_number', '300-555', 'national_id', 'NID-IMP-1', 'email', 'imp@example.com'),
         jsonb_build_object('name', 'مستورد قديم'))));
  return next is(v ->> 'customers', '2', 'apply creates the customers');
  return next is(tests.cli_warns(v), 'TAX_NUMBER_IN_USE:tax_number:OLD1', '... its answer carries the warnings');
  perform tests.as_postgres();
  select id into v_id from public.customers where company_id = c and name = 'مستورد';
  return next ok((tests.cli_row(v_id)).customer_type = 'company' and (tests.cli_row(v_id)).tax_number = '300-555'
                 and (tests.cli_row(v_id)).national_id = 'NID-IMP-1' and (tests.cli_row(v_id)).email = 'imp@example.com', '... with their legal data');
  return next is((select customer_type from public.customers where company_id = c and name = 'مستورد قديم'), 'individual', '... the default type');
  perform tests.as_postgres();
  select to_jsonb(j) into v_job from public.import_jobs j where j.id = (v ->> 'id')::uuid;
  return next is(v_job -> 'result' -> 'warnings', '[]'::jsonb, 'the stored job keeps no warning');
  return next ok(v_job::text !~ 'NID-IMP-1', '... and no national ID');
end $$;

-- ------------------------------------------------------------------ cli_11 fix round 1: ASCII digits (I1); apply's setting (m4)
create or replace function tests.test_cli_11_ascii_digits()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('cli11@x.test'); c uuid := tests.tr_k(r, 'company'); v_res jsonb; v_id uuid; v_lat uuid; v public.customers%rowtype; x jsonb;
begin
  -- customer_upsert: Arabic-Indic and Persian digits stored as ASCII in the three numbers; the rest of the text as typed; the contact as typed
  v_res := tests.cli_up(r, 'user', jsonb_build_object('name', 'أرقام', 'code', 'D1', 'customer_type', 'company', 'tax_number', ' ٣٠٠١٢٣ ',
             'commercial_registration', 'س ت ۴۵۶-٧', 'national_id', '١٢٣۴', 'contact_name', 'مكتب ٣'));
  v_id := (v_res ->> 'id')::uuid;
  v := tests.cli_row(v_id);
  return next is(v.tax_number, '300123', 'customer_upsert stores a tax number typed with Arabic-Indic digits as ASCII (trimmed)');
  return next is(v.commercial_registration, 'س ت 456-7', '... a registration with Persian and Arabic-Indic digits (its letters kept)');
  return next is(v.national_id, '1234', '... and the national ID');
  return next is(v.contact_name, 'مكتب ٣', 'the contact name is stored as typed (not a number)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select count(*)::int from public.customers where company_id = c and tax_number ilike '%300%'), 1,
                 'the customers list''s search for 300 finds it');
  -- an update with Arabic digits: ASCII too; the limits count characters (40 Arabic-Indic digits are accepted, 41 are not)
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'tax_number', repeat('٩', 40)));
  return next is((tests.cli_row(v_id)).tax_number, repeat('9', 40), 'an update with 40 Arabic-Indic digits stores 40 ASCII digits');
  return next is(tests.cli_verrs(r, 'user', jsonb_build_object('id', v_id, 'tax_number', repeat('٩', 41))), 'tax_number/invalid', '... 41 are refused');
  perform tests.cli_up(r, 'user', jsonb_build_object('id', v_id, 'tax_number', '٣٠٠١٢٣'));
  -- the duplicate check: Latin against a stored number sent in Arabic digits, and Arabic against Latin
  v_res := tests.cli_up(r, 'user', '{"name":"لاتيني","code":"D2","tax_number":"300-123","commercial_registration":"456 7"}');
  v_lat := (v_res ->> 'id')::uuid;
  return next is(tests.cli_warns(v_res), 'TAX_NUMBER_IN_USE:tax_number:D1 COMMERCIAL_REGISTRATION_IN_USE:commercial_registration:D1',
                 'a Latin number matches the one sent in Arabic-Indic / Persian digits: warned');
  return next is(tests.cli_warns(tests.cli_up(r, 'user', '{"name":"عربي","code":"D3","tax_number":"۳۰۰ ۱۲۳"}')),
                 'TAX_NUMBER_IN_USE:tax_number:D1', 'a Persian-digit number matches the Latin ones: warned (first holder by code)');
  return next is(tests.cli_up(r, 'user', '{"name":"عربي 2","code":"D4","tax_number":"٣٠٠١٢٣"}') -> 'warnings' -> 0 ->> 'count', '3',
                 '... and every holder is counted');

  -- the import: validate's preview and the stored customer hold ASCII digits; the duplicate warnings match across the forms
  perform tests.as_user(tests.tr_k(r, 'user'));
  x := public.import_customers_validate(c, jsonb_build_array(
         jsonb_build_object('name', 'مستورد ١', 'tax_number', '٧٧٧-١', 'commercial_registration', '۸۸', 'national_id', ' ٥٥ ', 'contact_name', 'م ١'),
         jsonb_build_object('name', 'مستورد ٢', 'tax_number', '777 1'),
         jsonb_build_object('name', 'مستورد ٣', 'commercial_registration', '٤٥٦٧')));
  return next is(x ->> 'valid', 'true', 'import: a file with Arabic-Indic / Persian digits is valid');
  return next ok(x -> 'preview' -> 0 ->> 'tax_number' = '777-1' and x -> 'preview' -> 0 ->> 'commercial_registration' = '88'
                 and x -> 'preview' -> 0 ->> 'national_id' = '55' and x -> 'preview' -> 0 ->> 'contact_name' = 'م ١',
                 '... the preview carries the three numbers with ASCII digits (the contact as typed)');
  return next is(tests.cli_warns(x), 'TAX_NUMBER_IN_USE:tax_number:row1 COMMERCIAL_REGISTRATION_IN_USE:commercial_registration:D1',
                 '... an Arabic and a Latin form of one number in the file, and one a customer holds: warned');
  v_res := public.import_customers_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(
             jsonb_build_object('name', 'مستورد ١', 'tax_number', '٧٧٧-١', 'national_id', '۹۹'))));
  return next is(v_res ->> 'customers', '1', 'import apply creates the customer');
  perform tests.as_postgres();
  select * into v from public.customers where company_id = c and name = 'مستورد ١';
  return next ok(v.tax_number = '777-1' and v.national_id = '99', '... with ASCII digits');
  -- m4: apply's setting is cleared after its rows: a customer_upsert later in the same transaction is warned as before
  return next is(coalesce(current_setting('mizan.customer_import_apply', true), ''), '', 'apply leaves mizan.customer_import_apply cleared');
  return next is(tests.cli_up(r, 'user', '{"name":"بعد الاستيراد","code":"D5","tax_number":"7771"}') -> 'warnings' -> 0 ->> 'party_id',
                 v.id::text, '... so a later save in the same transaction is still warned (naming the imported customer)');
  -- m4: apply's own answer and stored rows are unchanged by the skipped probes (validate's warnings, every row written)
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_res := public.import_customers_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(
             jsonb_build_object('name', 'مكرر', 'tax_number', '٧٧٧١'))));
  return next ok(v_res ->> 'customers' = '1' and tests.cli_warns(v_res) like 'TAX_NUMBER_IN_USE:tax_number:%',
                 'apply still answers validate''s duplicate warnings');
end $$;
