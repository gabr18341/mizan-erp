-- Mizan missing-fields plan, task M4 (migration 20270121000004): an employee's identity (employee_identity, employee_identity_set).
--   hid_01 the table's checks (as the owner of the table, bypassing the RPC): types, shapes, a number with its type, an expiry after the
--          birth, a birth in the past, one row per employee, one person per document / insurance number (letters and digits compared)
--   hid_02 employee_identity_set: stored in its normal form; a key not sent stays; a null or blank clears; nothing changed = nothing written;
--          every validation code; DUPLICATE; NOT_FOUND; the expired-document warning; an ended employee; SUBSCRIPTION_READ_ONLY
--   hid_03 who reads and writes (RLS and the RPC): the hr role of all branches; the hr role of MAIN only (the employee of B: not read,
--          BRANCH_OUT_OF_SCOPE); the branch manager with attendance AND advances rights, the accountant (payroll) and a member with hr.view
--          only read the employees but no identity and may not write one; another company's member; anon; no direct write
--   hid_04 audit: every write is in audit.log; audit_log_list shows the rows to hr.employees.manage of the employee's branch only
--   hid_05 the employees import with identity columns: validation (words, digits, dates, rules, duplicates), apply (stored by the RPC),
--          a file without them unchanged, the rights (hr.employees.manage; a row's branch outside the caller's = nothing written)
--   hid_06 report_payroll_summary by employee: social_insurance_no for hr.employees.manage of the employee's branch, absent for the
--          accountant and in the other groupings
--   hid_07 a passport number is unique per nationality (index, employee_identity_set, the import); a passport without a nationality is
--          never a duplicate; national_id / residence unchanged (any nationality)
--   hid_08 the import's id_expired warnings (validate and apply, with the row; the document is imported all the same; a replay: none)
--   hid_09 no identity value is stored outside employee_identity by the import: import_jobs (read with hr.employees.manage of any branch)
--          and its audit rows (audit_log_list with audit.view) carry no number, expiry, birth date or nationality
--   hid_10 the import and the branches the caller cannot read: a member who does not cover every branch gets id_number /
--          social_insurance_no out_of_scope whatever the value (a number held at B = a fresh one); hr of every branch: duplicate; a
--          company of one branch unaffected
--   hid_11 employee_identity_set's collisions for a member who does not cover every branch: unraised {ok:false, DUPLICATE}, counted (the
--          count survives), RATE_LIMITED after ten for any number change (held or fresh), other changes free; hr of every branch unaffected
-- Helpers are local (hid_ prefix, not test_).

create or replace function tests.hid_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', case when v_detail ~ '^\s*[\[{]' then v_detail::jsonb else to_jsonb(nullif(v_detail, '')) end);
end $$;

create or replace function tests.hid_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- a jsonb expression as a user
create or replace function tests.hid_as(r jsonb, p_user text, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hid_k(r, p_user));
  execute 'select (' || p_expr || ')::jsonb' into v;
  perform tests.as_postgres();
  return v;
end $$;

-- the error of a statement as a user (null when none)
create or replace function tests.hid_ase(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.hid_k(r, p_user));
  v := tests.hid_err(p_sql);
  perform tests.as_postgres();
  return v;
end $$;

-- a count read as a user (under RLS)
create or replace function tests.hid_count(r jsonb, p_user text, p_sql text)
returns int language plpgsql as $$
declare v int;
begin
  perform tests.as_user(tests.hid_k(r, p_user));
  execute p_sql into v;
  perform tests.as_postgres();
  return v;
end $$;

-- "field/code" of each error, in order
create or replace function tests.hid_codes(e jsonb)
returns text language sql immutable as $$
  select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ',' order by n) from jsonb_array_elements(e -> 'detail' -> 'errors') with ordinality t(x, n)
$$;

-- a company through onboarding (owner `user`), branch B; members: hr (hr, all branches), hrm (hr, MAIN only), mgr (branch manager of MAIN,
-- who records attendance and - by the company's override - pays advances), viewer (a storekeeper given hr.view by override: reads HR only),
-- acc (accountant: payroll and audit); employees e1 (MAIN) and e2 (B), hired 2020-01-01; fiscal years back to last month (a payroll run)
create or replace function tests.hid_new(p_email text)
returns jsonb language plpgsql as $$
declare
  v_u uuid := tests.create_user(p_email);
  c uuid; m uuid; b uuid; v_tz text; v_today date; v_cm date; v_min date; v_y int; v_fy uuid;
  r jsonb; v jsonb := '{}'::jsonb; x text; e1 uuid; e2 uuid;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B', 'فرع ب') returning id into b;
  foreach x in array array['hr:hr:', 'hrm:hr:MAIN', 'mgr:branch_manager:MAIN', 'viewer:storekeeper:', 'acc:accountant:'] loop
    v := v || jsonb_build_object(split_part(x, ':', 1), tests.create_user(split_part(x, ':', 1) || '.' || p_email));
    perform tests.add_member(c, (v ->> split_part(x, ':', 1))::uuid, split_part(x, ':', 2),
                             case when split_part(x, ':', 3) = '' then null else array[split_part(x, ':', 3)] end);
  end loop;
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (c, 'branch_manager', 'hr.advances.manage', true), (c, 'storekeeper', 'hr.view', true);
  select timezone into v_tz from public.companies where id = c;
  v_today := (now() at time zone v_tz)::date;
  v_cm := date_trunc('month', v_today)::date;
  select min(f.start_date) into v_min from public.fiscal_years f where f.company_id = c;
  while v_min > (v_cm - interval '1 month')::date loop
    v_y := extract(year from v_min)::int - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (c, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select c, v_fy, (make_date(v_y, 1, 1) + make_interval(months => g.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => g.n + 1))::date - 1)
      from generate_series(0, 11) as g(n);
    v_min := make_date(v_y, 1, 1);
  end loop;
  perform tests.as_user((v ->> 'hr')::uuid);
  e1 := (public.employee_upsert(c, jsonb_build_object('full_name', 'أحمد الهوية', 'branch_id', m, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  e2 := (public.employee_upsert(c, jsonb_build_object('full_name', 'سارة الهوية', 'branch_id', b, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v || jsonb_build_object('user', v_u, 'company', c, 'main', m, 'b', b, 'today', v_today, 'pm', (v_cm - interval '1 month')::date,
                                 'e1', e1, 'e2', e2);
end $$;

-- employee_identity_set as a user (the result)
create or replace function tests.hid_set(r jsonb, p_user text, p_identity jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.hid_as(r, p_user, format('public.employee_identity_set(%L, %L::jsonb)', r ->> 'company', p_identity));
end $$;

-- employee_identity_set as a user (the error)
create or replace function tests.hid_sete(r jsonb, p_user text, p_identity jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.hid_ase(r, p_user, format('select public.employee_identity_set(%L, %L::jsonb)', r ->> 'company', p_identity));
end $$;

-- the stored identity of an employee as one line
create or replace function tests.hid_row(p_employee uuid)
returns text language sql stable as $$
  select concat_ws('|', coalesce(i.id_type, '-'), coalesce(i.id_number, '-'), coalesce(i.id_expiry::text, '-'), coalesce(i.nationality, '-'),
                   coalesce(i.date_of_birth::text, '-'), coalesce(i.gender, '-'), coalesce(i.social_insurance_no, '-'))
    from public.employee_identity i where i.employee_id = p_employee
$$;

-- ------------------------------------------------------------------ hid_01 the table's checks
create or replace function tests.test_hid_01_table_checks()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid01@x.test');
  c uuid := tests.hid_k(r, 'company');
  e1 uuid := tests.hid_k(r, 'e1');
  e2 uuid := tests.hid_k(r, 'e2');
  o jsonb := tests.hid_new('hid01o@x.test');
  ins text := 'insert into public.employee_identity (company_id, employee_id, %s) values (%L, %L, %s)';
begin
  return next is(tests.hid_err(format(ins, 'id_type, id_number', c, e1, $v$'driver_licence', '12345'$v$)) ->> 'code',
                 'new row for relation "employee_identity" violates check constraint "employee_identity_id_type_check"', 'hid_01: an unknown document type');
  return next ok(tests.hid_err(format(ins, 'id_number', c, e1, $v$'12345'$v$)) is not null, 'hid_01: a number without its type');
  return next ok(tests.hid_err(format(ins, 'id_type', c, e1, $v$'passport'$v$)) is not null, 'hid_01: a type without its number');
  return next ok(tests.hid_err(format(ins, 'id_expiry', c, e1, $v$'2030-01-01'$v$)) is not null, 'hid_01: an expiry without a document');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, e1, $v$'passport', 'p0123'$v$)) is not null, 'hid_01: a number not in its stored form (lower case)');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, e1, $v$'passport', ' P0123'$v$)) is not null, 'hid_01: a number with a blank end');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, e1, $v$'passport', 'P0  123'$v$)) is not null, 'hid_01: two blanks in a number');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, e1, $v$'passport', '12'$v$)) is not null, 'hid_01: a number of two characters');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, e1, format('%L, %L', 'passport', repeat('1', 41)))) is not null, 'hid_01: a number of 41');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number, id_expiry, date_of_birth', c, e1, $v$'passport', 'P1', '1990-01-01', '1990-01-01'$v$)) is not null,
                 'hid_01: an expiry on the birthday');
  return next ok(tests.hid_err(format(ins, 'date_of_birth', c, e1, $v$'1899-12-31'$v$)) is not null, 'hid_01: born before 1900');
  return next ok(tests.hid_err(format(ins, 'date_of_birth', c, e1, $v$(now() at time zone 'UTC')::date + 1$v$)) is not null, 'hid_01: born tomorrow');
  return next ok(tests.hid_err(format(ins, 'gender', c, e1, $v$'x'$v$)) is not null, 'hid_01: a gender outside male / female');
  return next ok(tests.hid_err(format(ins, 'nationality', c, e1, $v$' سوداني'$v$)) is not null, 'hid_01: an untrimmed nationality');
  return next ok(tests.hid_err(format(ins, 'nationality', c, e1, format('%L', repeat('س', 61)))) is not null, 'hid_01: a nationality of 61');
  return next ok(tests.hid_err(format(ins, 'social_insurance_no', c, e1, $v$'si-1'$v$)) is not null, 'hid_01: an insurance number not in its stored form');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, tests.hid_k(o, 'e1'), $v$'passport', 'P1234'$v$)) is not null,
                 'hid_01: another company''s employee (composite foreign key)');
  -- what is valid
  return next is(tests.hid_err(format(ins, 'id_type, id_number, id_expiry, nationality, date_of_birth, gender, social_insurance_no', c, e1,
                 $v$'national_id', '123-456 789', '2031-05-01', 'سوداني', '1990-02-03', 'male', 'SI/77'$v$)), null, 'hid_01: a full identity');
  return next ok(tests.hid_err(format(ins, 'gender', c, e1, $v$'female'$v$)) is not null, 'hid_01: one row per employee');
  return next ok(tests.hid_err(format(ins, 'id_type, id_number', c, e2, $v$'national_id', '123456789'$v$)) is not null,
                 'hid_01: the same national number for another employee (separators ignored)');
  return next ok(tests.hid_err(format(ins, 'social_insurance_no', c, e2, $v$'SI 77'$v$)) is not null, 'hid_01: the same insurance number (separators ignored)');
  return next is(tests.hid_err(format(ins, 'id_type, id_number', c, e2, $v$'passport', '123456789'$v$)), null,
                 'hid_01: the same digits as a passport is another document');
  return next is(tests.hid_err(format(ins, 'id_type, id_number', tests.hid_k(o, 'company'), tests.hid_k(o, 'e1'), $v$'national_id', '123456789'$v$)),
                 null, 'hid_01: another company may hold the same number (its own staff)');
end $$;

-- ------------------------------------------------------------------ hid_02 employee_identity_set
create or replace function tests.test_hid_02_set()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid02@x.test');
  o jsonb := tests.hid_new('hid02o@x.test');
  c uuid := tests.hid_k(r, 'company');
  e1 text := r ->> 'e1';
  e2 text := r ->> 'e2';
  v jsonb; n int;
begin
  -- a first set: the normal form (Arabic digits, upper case, single blanks, trimmed ends)
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', 'national_id', 'id_number', ' ١٢٣-٤٥٦  ٧٨٩ ', 'id_expiry', '2031-05-01',
         'nationality', '  سوداني ', 'date_of_birth', '1990-02-03', 'gender', 'male', 'social_insurance_no', 'si/٧٧'));
  return next is(tests.hid_row(e1::uuid), 'national_id|123-456 789|2031-05-01|سوداني|1990-02-03|male|SI/77', 'hid_02: stored in its normal form');
  return next is(v - 'warnings', jsonb_build_object('employee_id', e1, 'id_type', 'national_id', 'id_number', '123-456 789', 'id_expiry', '2031-05-01',
         'nationality', 'سوداني', 'date_of_birth', '1990-02-03', 'gender', 'male', 'social_insurance_no', 'SI/77', 'created', true, 'changed', true),
                 'hid_02: the result carries the stored values, created and changed');
  return next is(v -> 'warnings', '[]'::jsonb, 'hid_02: a valid document: no warning');
  return next is((select created_by::text || updated_by::text from public.employee_identity where employee_id = e1::uuid),
                 (r ->> 'hr') || (r ->> 'hr'), 'hid_02: created_by / updated_by = the caller');
  -- a key not sent stays; a null or a blank string clears
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'nationality', 'مصري'));
  return next is(tests.hid_row(e1::uuid), 'national_id|123-456 789|2031-05-01|مصري|1990-02-03|male|SI/77', 'hid_02: only the key sent changes');
  return next is((v ->> 'created') || ':' || (v ->> 'changed'), 'false:true', 'hid_02: an update');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'gender', null, 'social_insurance_no', '  ', 'id_expiry', ''));
  return next is(tests.hid_row(e1::uuid), 'national_id|123-456 789|-|مصري|1990-02-03|-|-', 'hid_02: a null, a blank string and an empty date clear');
  -- nothing changed: nothing written
  select count(*) into n from audit.log where company_id = c and table_name = 'employee_identity';
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'nationality', ' مصري', 'id_number', '123-456 ٧٨٩'));
  return next is(v ->> 'changed', 'false', 'hid_02: the same values = changed false');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'employee_identity'), n, 'hid_02: ... and no audit row');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2));
  return next is((v ->> 'created') || ':' || (v ->> 'changed'), 'false:false', 'hid_02: an empty identity is not stored');
  return next is((select count(*)::int from public.employee_identity where employee_id = e2::uuid), 0, 'hid_02: ... no row');
  -- validation: each key named, nothing written
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'colour', 'x', 'gender', 1, 'id_type', 'licence', 'id_number', 'ab',
         'id_expiry', '01/02/2030', 'date_of_birth', '2020-02-30', 'nationality', 'x' || chr(9) || 'y', 'social_insurance_no', 'SI#1'));
  return next is(v ->> 'code', 'VALIDATION_FAILED', 'hid_02: bad values = VALIDATION_FAILED');
  return next is(tests.hid_codes(v), 'colour/unknown,gender/invalid,id_expiry/invalid,date_of_birth/invalid,id_type/invalid,id_number/invalid,'
                 || 'nationality/invalid,social_insurance_no/invalid', 'hid_02: each bad key is named once');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'id_number', 'A123', 'date_of_birth', ((r ->> 'today')::date)::text));
  return next is(tests.hid_codes(v), 'id_type/required,date_of_birth/future', 'hid_02: a number needs its type; born today is in the future');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_expiry', '2030-01-01', 'date_of_birth', '2020-06-01'));
  return next is(tests.hid_codes(v), 'id_number/required,date_of_birth/after_hire', 'hid_02: a type needs its number; born after the hire date');
  return next is(v -> 'detail' -> 'errors' -> 1 ->> 'hired_on', '2020-01-01', 'hid_02: after_hire names the hire date');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_number', 'P1', 'id_expiry', '1985-01-01',
         'date_of_birth', '1985-01-01'));
  return next is(tests.hid_codes(v) || ':' || (v -> 'detail' -> 'errors' -> 1 ->> 'date_of_birth'), 'id_number/invalid,id_expiry/before_birth:1985-01-01',
                 'hid_02: a number of two characters; an expiry on the birthday');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'date_of_birth', '1899-12-31', 'id_type', 'passport', 'id_number', 'P123',
         'id_expiry', '2200-01-01'));
  return next is(tests.hid_codes(v), 'id_expiry/invalid,date_of_birth/invalid', 'hid_02: dates out of their range');
  -- the rules run on the identity as it would be stored: clearing the type of a stored number
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', null));
  return next is(tests.hid_codes(v), 'id_type/required', 'hid_02: clearing the type of a stored number is refused');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e1, 'id_expiry', '1990-02-03'));
  return next is(tests.hid_codes(v), 'id_expiry/before_birth', 'hid_02: an expiry before the stored birthday is refused');
  return next is(tests.hid_row(e1::uuid), 'national_id|123-456 789|-|مصري|1990-02-03|-|-', 'hid_02: refused calls changed nothing');
  return next is((select count(*)::int from public.employee_identity where employee_id = e2::uuid), 0, 'hid_02: ... nor wrote anything');
  -- the call's own shape
  return next is(tests.hid_ase(r, 'hr', format('select public.employee_identity_set(%L, null)', c)) -> 'detail' -> 'errors' -> 0,
                 jsonb_build_object('field', 'identity', 'code', 'invalid'), 'hid_02: no object');
  return next is(tests.hid_codes(tests.hid_sete(r, 'hr', jsonb_build_object('gender', 'male'))), 'employee_id/required', 'hid_02: no employee');
  return next is(tests.hid_codes(tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', 'x'))), 'employee_id/invalid', 'hid_02: not an id');
  return next is(tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'hid_02: an unknown employee');
  return next is(tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', o ->> 'e1')) ->> 'code', 'NOT_FOUND', 'hid_02: another company''s employee');
  -- one person per document and per insurance number (separators ignored); the same digits as another type are another document
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SI-77'));
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'national_id', 'id_number', '123456789'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:id_number', 'hid_02: the same national number = DUPLICATE');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'social_insurance_no', 'si 77'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:social_insurance_no', 'hid_02: the same insurance number = DUPLICATE');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_number', '123456789'));
  return next is(v ->> 'created', 'true', 'hid_02: the same digits as a passport is accepted');
  v := tests.hid_set(o, 'hr', jsonb_build_object('employee_id', o ->> 'e1', 'id_type', 'national_id', 'id_number', '123456789', 'social_insurance_no', 'SI77'));
  return next is(v ->> 'created', 'true', 'hid_02: another company may hold the same numbers');
  -- an expired document is stored with a warning
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'id_expiry', '2021-01-01'));
  return next is(v -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'id_expired', 'id_expiry', '2021-01-01')), 'hid_02: id_expired warning');
  return next is((select id_expiry::text from public.employee_identity where employee_id = e2::uuid), '2021-01-01', 'hid_02: ... and stored');
  -- an ended employee's identity may be corrected
  perform tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', e2, 'ended_on', '2024-12-31')));
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'gender', 'female'));
  return next is(v ->> 'gender', 'female', 'hid_02: an ended employee''s identity is corrected');
  -- a company that may no longer write (its trial ended more than 3 days ago)
  update public.companies set trial_ends_at = now() - interval '10 days' where id = c;
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'gender', 'male'));
  return next is(v ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'hid_02: a read-only company may not write an identity');
  update public.companies set trial_ends_at = now() + interval '14 days' where id = c;
  return next is((select gender from public.employee_identity where employee_id = e2::uuid), 'female', 'hid_02: ... nothing changed');
end $$;

-- ------------------------------------------------------------------ hid_03 who reads and writes
create or replace function tests.test_hid_03_rights()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid03@x.test');
  o jsonb := tests.hid_new('hid03o@x.test');
  c uuid := tests.hid_k(r, 'company');
  e1 text := r ->> 'e1';
  e2 text := r ->> 'e2';
  q text := format('select count(*)::int from public.employee_identity where company_id = %L', c);
  qe text := format('select count(*)::int from public.employees where company_id = %L', c);
  v jsonb; u text;
begin
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', 'national_id', 'id_number', '1111111', 'social_insurance_no', 'S1'));
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_number', 'P2222', 'gender', 'female'));
  -- the right that keeps the records
  return next is(tests.hid_count(r, 'hr', q), 2, 'hid_03: hr (all branches) reads both identities');
  return next is(tests.hid_count(r, 'user', q), 2, 'hid_03: the owner reads both');
  return next is(tests.hid_count(r, 'hrm', q), 1, 'hid_03: hr of MAIN reads one identity');
  return next is(tests.hid_count(r, 'hrm', q || format(' and employee_id = %L', e2)), 0, 'hid_03: ... not the one of the employee of B');
  return next is(tests.hid_sete(r, 'hrm', jsonb_build_object('employee_id', e2, 'gender', 'male')) ->> 'code', 'BRANCH_OUT_OF_SCOPE',
                 'hid_03: hr of MAIN may not write the identity of the employee of B');
  return next is(tests.hid_sete(r, 'hrm', jsonb_build_object('employee_id', e1, 'gender', 'male')), null, 'hid_03: ... and writes the one of MAIN');
  -- the employee moves to B: the identity follows the employee's branch
  perform tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', e1, 'branch_id', r ->> 'b')));
  return next is(tests.hid_count(r, 'hrm', q), 0, 'hid_03: the employee moved to B: hr of MAIN no longer reads that identity');
  perform tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', e1, 'branch_id', r ->> 'main')));
  -- rights that read the employee but not the identity
  foreach u in array array['mgr', 'acc', 'viewer'] loop
    return next is(tests.hid_count(r, u, q), 0, 'hid_03: ' || u || ' reads no identity');
    v := tests.hid_sete(r, u, jsonb_build_object('employee_id', e1, 'gender', 'female'));
    return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.employees.manage', 'hid_03: ' || u || ' may not write one');
  end loop;
  return next ok(tests.hid_count(r, 'mgr', qe) >= 1, 'hid_03: the branch manager (attendance and advances) reads the employee of MAIN');
  perform tests.set_claims(tests.hid_k(r, 'mgr'));
  return next ok(private.has_permission(c, 'hr.advances.manage') and private.has_permission(c, 'hr.attendance.manage')
                 and not private.has_permission(c, 'hr.employees.manage'), 'hid_03: ... holding both rights, not hr.employees.manage');
  perform tests.as_postgres();
  return next is(tests.hid_count(r, 'viewer', qe), 2, 'hid_03: the hr.view member reads both employees');
  return next is(tests.hid_count(r, 'acc', qe), 2, 'hid_03: the accountant (payroll) reads both employees');
  -- another company, anon, no direct write
  return next is(tests.hid_count(o, 'hr', q), 0, 'hid_03: another company''s hr reads nothing of this company');
  v := tests.hid_ase(o, 'hr', format('select public.employee_identity_set(%L, %L::jsonb)', c, jsonb_build_object('employee_id', e1, 'gender', 'female')));
  return next is(v ->> 'code', 'NOT_A_MEMBER', 'hid_03: ... and may not write');
  perform tests.as_anon();
  return next is(tests.hid_err(q) ->> 'code', 'permission denied for table employee_identity', 'hid_03: anon may not read the table');
  return next ok(tests.hid_err(format('select public.employee_identity_set(%L, %L::jsonb)', c, jsonb_build_object('employee_id', e1))) is not null,
                 'hid_03: anon may not call the RPC');
  perform tests.as_postgres();
  v := tests.hid_ase(r, 'hr', format('update public.employee_identity set gender = %L where company_id = %L', 'male', c));
  return next is(v ->> 'code', 'permission denied for table employee_identity', 'hid_03: no direct update, even for hr');
  v := tests.hid_ase(r, 'hr', format('delete from public.employee_identity where company_id = %L', c));
  return next is(v ->> 'code', 'permission denied for table employee_identity', 'hid_03: no direct delete');
  return next is(tests.hid_row(e1::uuid), 'national_id|1111111|-|-|-|male|S1', 'hid_03: the stored identity is what the permitted calls wrote');
end $$;

-- ------------------------------------------------------------------ hid_04 audit
create or replace function tests.test_hid_04_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid04@x.test');
  c uuid := tests.hid_k(r, 'company');
  e1 text := r ->> 'e1';
  e2 text := r ->> 'e2';
  v jsonb;
begin
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', 'national_id', 'id_number', '9999999'));
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'S9'));
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'gender', 'female'));
  return next is((select string_agg(l.action, ',' order by l.id) from audit.log l where l.company_id = c and l.table_name = 'employee_identity'),
                 'insert,update,insert', 'hid_04: every write is in the audit log');
  return next is((select l.new_data ->> 'social_insurance_no' from audit.log l where l.company_id = c and l.table_name = 'employee_identity' and l.action = 'update'),
                 'S9', 'hid_04: ... with its values');
  -- the owner (audit.view and hr.employees.manage) lists them
  v := tests.hid_as(r, 'user', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('table_name', 'employee_identity')));
  return next is(jsonb_array_length(v -> 'items'), 3, 'hid_04: the owner lists the three identity rows');
  -- the accountant (audit.view, no hr.employees.manage) lists none of them, and still the employees' rows
  v := tests.hid_as(r, 'acc', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('table_name', 'employee_identity')));
  return next is(jsonb_array_length(v -> 'items'), 0, 'hid_04: the accountant lists no identity row, even by table');
  v := tests.hid_as(r, 'acc', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('limit', 200)));
  return next is((select count(*)::int from jsonb_array_elements(v -> 'items') x where x ->> 'table_name' = 'employee_identity'), 0,
                 'hid_04: ... nor in the whole log');
  return next ok((select count(*) from jsonb_array_elements(v -> 'items') x where x ->> 'table_name' = 'employees') >= 2,
                 'hid_04: ... the employee rows stay listed');
  v := tests.hid_as(r, 'acc', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('record_id',
         (select id from public.employee_identity where employee_id = e1::uuid))));
  return next is(jsonb_array_length(v -> 'items'), 0, 'hid_04: ... nor by the row''s id');
  -- hr of MAIN, given audit.view: the rows of the employee of MAIN only
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'hr', 'audit.view', true);
  v := tests.hid_as(r, 'hrm', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('table_name', 'employee_identity')));
  return next is((select string_agg(x -> 'new_data' ->> 'employee_id', ',') from jsonb_array_elements(v -> 'items') x where (x -> 'new_data' ->> 'employee_id') <> e1), null,
                 'hid_04: hr of MAIN lists no row of the employee of B');
  return next is(jsonb_array_length(v -> 'items'), 2, 'hid_04: ... and the two rows of the employee of MAIN');
  -- the accountant given hr.employees.manage: all of them
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'hr.employees.manage', true);
  v := tests.hid_as(r, 'acc', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('table_name', 'employee_identity')));
  return next is(jsonb_array_length(v -> 'items'), 3, 'hid_04: with hr.employees.manage the accountant lists them');
end $$;

-- ------------------------------------------------------------------ hid_05 the employees import
create or replace function tests.test_hid_05_import()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid05@x.test');
  c uuid := tests.hid_k(r, 'company');
  rows jsonb; v jsonb; req uuid := gen_random_uuid();
begin
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', r ->> 'e1', 'id_type', 'passport', 'id_number', 'P777', 'nationality', 'Sudanese',
                                                   'social_insurance_no', 'S-1'));
  -- validation: the words a sheet uses, digits in any script, the rules on the row's hire date, duplicates
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c, jsonb_build_array(
         jsonb_build_object('full_name', 'ص١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'رخصة', 'id_number', '1', 'gender', 'ولد'),
         jsonb_build_object('full_name', 'ص٢', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'date_of_birth', '31/02/1990', 'id_expiry', 'غداً'),
         jsonb_build_object('full_name', 'ص٣', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'date_of_birth', '2024-06-01', 'id_number', '55555'),
         jsonb_build_object('full_name', 'ص٤', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'جواز سفر', 'id_number', 'p 777', 'nationality', 'SUDANESE'),
         jsonb_build_object('full_name', 'ص٥', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'إقامة', 'id_number', 'R-1', 'social_insurance_no', 'S1'),
         jsonb_build_object('full_name', 'ص٦', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'اقامة', 'id_number', 'R 1', 'social_insurance_no', 'X9'),
         jsonb_build_object('full_name', 'ص٧', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'social_insurance_no', 'x-9'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(v -> 'errors') x),
                 '1:id_type/invalid 1:gender/invalid 1:id_number/invalid 2:id_expiry/invalid 2:date_of_birth/invalid 3:id_type/required '
                 || '3:date_of_birth/after_hire 4:id_number/duplicate 5:social_insurance_no/duplicate 6:id_number/duplicate_row '
                 || '7:social_insurance_no/duplicate_row',
                 'hid_05: validate names each identity problem on its row');
  return next is((v ->> 'valid') || ':' || (v ->> 'identities'), 'false:0', 'hid_05: ... and nothing is valid');
  -- a valid file
  rows := jsonb_build_array(
    jsonb_build_object('full_name', 'خالد الهوية', 'branch', 'MAIN', 'hired_on', '15/03/2024', 'id_type', 'الرقم الوطني', 'id_number', '١٢٣٤٥٦٧',
                       'id_expiry', '٠١/٠٦/٢٠٣٠', 'nationality', 'سوداني', 'date_of_birth', '1995-07-09', 'gender', 'ذكر', 'social_insurance_no', 'si 100'),
    jsonb_build_object('full_name', 'منى الهوية', 'branch', 'B', 'hired_on', '2023-07-01', 'gender', 'أنثى'),
    jsonb_build_object('full_name', 'يوسف الهوية', 'branch', 'B', 'hired_on', '2024-01-01'));
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c, rows));
  return next is((v ->> 'valid') || ':' || (v ->> 'employees') || ':' || (v ->> 'identities'), 'true:3:2', 'hid_05: three valid rows, two with an identity');
  return next is(v -> 'preview' -> 0 ->> 'id_number', '1234567', 'hid_05: the preview carries the identity in its stored form');
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', req, 'rows', rows)));
  return next is((v ->> 'employees') || ':' || (v ->> 'identities'), '3:2', 'hid_05: apply: three employees, two identities');
  return next is((select tests.hid_row(e.id) from public.employees e where e.company_id = c and e.full_name = 'خالد الهوية'),
                 'national_id|1234567|2030-06-01|سوداني|1995-07-09|male|SI 100', 'hid_05: the first row''s identity, normalised');
  return next is((select tests.hid_row(e.id) from public.employees e where e.company_id = c and e.full_name = 'منى الهوية'),
                 '-|-|-|-|-|female|-', 'hid_05: the second row''s gender');
  return next is((select count(*)::int from public.employee_identity i join public.employees e on e.id = i.employee_id
                   where e.company_id = c and e.full_name = 'يوسف الهوية'), 0, 'hid_05: a row without identity has no identity row');
  return next is((select (l.new_data ->> 'identities')::int from audit.log l where l.company_id = c and l.action = 'import_employees_apply'), 2,
                 'hid_05: the import''s audit event counts the identities');
  -- a file without the identity columns imports as before
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
         jsonb_build_array(jsonb_build_object('full_name', 'بلا هوية', 'branch', 'MAIN', 'hired_on', '2024-01-01')))));
  return next is((v ->> 'employees') || ':' || (v ->> 'identities'), '1:0', 'hid_05: a file without identity columns: no identity');
  -- rights: the branch manager (attendance and advances) may not import; hr of MAIN may not import an employee of B (nothing written)
  v := tests.hid_ase(r, 'mgr', format('select public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
         jsonb_build_array(jsonb_build_object('full_name', 'م', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'M100')))));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:hr.employees.manage',
                 'hid_05: without hr.employees.manage nothing is imported, identity or not');
  v := tests.hid_ase(r, 'hrm', format('select public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
         jsonb_build_array(jsonb_build_object('full_name', 'ب', 'branch', 'B', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'B100')))));
  return next is(v ->> 'code' || ':' || (v -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (v -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED:branch/out_of_scope', 'hid_05: hr of MAIN may not import an identity of B');
  return next is((select count(*)::int from public.employee_identity where company_id = c and id_number in ('M100', 'B100')), 0,
                 'hid_05: ... nothing written');
  -- a row the RPC refuses at apply (a document another row of the company took meanwhile) rolls the import back with its row
  v := tests.hid_ase(r, 'hr', format('select public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
         jsonb_build_array(jsonb_build_object('full_name', 'ج', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'P777',
                                              'nationality', 'Sudanese')))));
  return next is(v ->> 'code' || ':' || (v -> 'detail' -> 'errors' -> 0 ->> 'row') || ':' || (v -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED:1:duplicate', 'hid_05: a document already held is refused on its row');
  return next is((select count(*)::int from public.employees where company_id = c and full_name = 'ج'), 0, 'hid_05: ... and the employee is not created');
end $$;

-- ------------------------------------------------------------------ hid_06 report_payroll_summary
create or replace function tests.test_hid_06_payroll_report()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid06@x.test');
  c uuid := tests.hid_k(r, 'company');
  pm date := (r ->> 'pm')::date;
  f text := format('{"group_by": "employee", "from": "%s", "to": "%s"}', pm, (pm + interval '1 month' - interval '1 day')::date);
  v jsonb; v_run uuid;
begin
  perform tests.hid_as(r, 'hr', format('public.employee_salary_set(%L, %L, %L::jsonb)', c, r ->> 'e1', '{"effective_from": "2020-01-01", "basic": 240000}'));
  perform tests.hid_as(r, 'hr', format('public.employee_salary_set(%L, %L, %L::jsonb)', c, r ->> 'e2', '{"effective_from": "2020-01-01", "basic": 240000}'));
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', r ->> 'e1', 'social_insurance_no', 'SI-500'));
  v_run := (tests.hid_as(r, 'hr', format('public.payroll_run_create(%L, %L)', c, pm)) ->> 'id')::uuid;
  perform tests.hid_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  -- hr (payroll and employees rights, all branches): the number, null when none recorded
  v := tests.hid_as(r, 'hr', format('public.report_payroll_summary(%L, %L::jsonb)', c, f));
  return next is((select string_agg((x ->> 'employee_id') || '=' || coalesce(x ->> 'social_insurance_no', 'null') || ':' || (x ? 'social_insurance_no')::text, ','
                                    order by x ->> 'code')
                    from jsonb_array_elements(v -> 'rows') x),
                 (r ->> 'e1') || '=SI-500:true,' || (r ->> 'e2') || '=null:true', 'hid_06: hr reads the insurance number by employee (null when none)');
  -- the accountant (payroll only): the key is absent
  v := tests.hid_as(r, 'acc', format('public.report_payroll_summary(%L, %L::jsonb)', c, f));
  return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x), 2, 'hid_06: the accountant reads the two rows');
  return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x where x ? 'social_insurance_no'), 0, 'hid_06: ... without the insurance number');
  -- hr of MAIN: the employee of MAIN only (the report's branches), with the number
  v := tests.hid_as(r, 'hrm', format('public.report_payroll_summary(%L, %L::jsonb)', c, f));
  return next is((select string_agg(x ->> 'social_insurance_no', ',') from jsonb_array_elements(v -> 'rows') x), 'SI-500', 'hid_06: hr of MAIN, its employee');
  -- the employee moved to B after the run: the line stays in MAIN's report, the number follows the identity's rule (the employee's branch)
  perform tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', r ->> 'e1', 'branch_id', r ->> 'b')));
  v := tests.hid_as(r, 'hrm', format('public.report_payroll_summary(%L, %L::jsonb)', c, f));
  return next is((select count(*)::int || ':' || count(*) filter (where x ? 'social_insurance_no') from jsonb_array_elements(v -> 'rows') x), '1:0',
                 'hid_06: hr of MAIN still reads the line of MAIN, no longer the number of an employee of B');
  -- other groupings carry no number
  v := tests.hid_as(r, 'hr', format('public.report_payroll_summary(%L, %L::jsonb)', c, (f::jsonb || '{"group_by": "branch"}')::text));
  return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x where x ? 'social_insurance_no'), 0, 'hid_06: by branch: no number');
  return next ok(jsonb_array_length(v -> 'rows') >= 1, 'hid_06: ... the branch rows are there');
end $$;

-- ------------------------------------------------------------------ hid_07 a passport per nationality
create or replace function tests.test_hid_07_passport_country()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid07@x.test');
  c uuid := tests.hid_k(r, 'company');
  e1 text := r ->> 'e1';
  e2 text := r ->> 'e2';
  e3 text; e4 text;
  ins text := 'insert into public.employee_identity (company_id, employee_id, %s) values (%L, %L, %s)';
  v jsonb;
begin
  e3 := tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c,
          jsonb_build_object('full_name', 'ثالث الهوية', 'branch_id', r ->> 'main', 'hired_on', '2020-01-01'))) ->> 'id';
  e4 := tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c,
          jsonb_build_object('full_name', 'رابع الهوية', 'branch_id', r ->> 'main', 'hired_on', '2020-01-01'))) ->> 'id';
  -- employee_identity_set
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', 'passport', 'id_number', 'A1234567', 'nationality', 'Egyptian'));
  return next is(v ->> 'created', 'true', 'hid_07: an Egyptian passport');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_number', 'A-123 4567', 'nationality', 'سوداني'));
  return next is(v ->> 'created', 'true', 'hid_07: the same passport number of another nationality is accepted');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e2, 'nationality', ' EGYPTIAN '));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:id_number',
                 'hid_07: the same passport and nationality (case and blanks ignored) = DUPLICATE');
  return next is(tests.hid_row(e2::uuid), 'passport|A-123 4567|-|سوداني|-|-|-', 'hid_07: ... nothing changed');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e3, 'id_type', 'passport', 'id_number', 'a1234567', 'nationality', 'egyptian'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:id_number', 'hid_07: a new identity with that passport = DUPLICATE');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e3, 'id_type', 'passport', 'id_number', 'A1234567'));
  return next is(v ->> 'created', 'true', 'hid_07: the same passport number without a nationality is not compared');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'nationality', null));
  return next is(v ->> 'changed', 'true', 'hid_07: two passports of that number without a nationality are both kept');
  -- the index itself (as the table's owner, bypassing the RPC's pre-check)
  return next is(tests.hid_err(format(ins, 'id_type, id_number, nationality', c, e4::uuid, $v$'passport', 'A1234567', 'Egyptian'$v$)) ->> 'code',
                 'duplicate key value violates unique constraint "employee_identity_id_number_uq"', 'hid_07: the index refuses the same passport and nationality');
  return next is(tests.hid_err(format(ins, 'id_type, id_number, nationality', c, e4::uuid, $v$'passport', 'A1234567', 'Saudi'$v$)), null,
                 'hid_07: the index accepts another nationality');
  delete from public.employee_identity where employee_id = e4::uuid;
  -- national_id and residence: one person per number, whatever the nationality
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', 'national_id', 'id_number', 'N-500', 'nationality', 'Egyptian'));
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e4, 'id_type', 'national_id', 'id_number', 'N500', 'nationality', 'سوداني'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:id_number', 'hid_07: a national number of another nationality = DUPLICATE');
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e4, 'id_type', 'national_id', 'id_number', 'N500'));
  return next is(v ->> 'code', 'DUPLICATE', 'hid_07: ... and without a nationality');
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e3, 'id_type', 'residence', 'id_number', 'R-77', 'nationality', 'Indian'));
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e4, 'id_type', 'residence', 'id_number', 'R77', 'nationality', 'Kenyan'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:id_number', 'hid_07: a residence permit of another nationality = DUPLICATE');
  -- the import: held in the company / twice in the file, per nationality; a passport without one never compared
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_number', 'P900', 'nationality', 'Egyptian'));
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c, jsonb_build_array(
         jsonb_build_object('full_name', 'س١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'p-900', 'nationality', 'egyptian'),
         jsonb_build_object('full_name', 'س٢', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'P900', 'nationality', 'Saudi'),
         jsonb_build_object('full_name', 'س٣', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'P900'),
         jsonb_build_object('full_name', 'س٤', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'Q100', 'nationality', 'Saudi'),
         jsonb_build_object('full_name', 'س٥', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'Q100', 'nationality', 'SAUDI'),
         jsonb_build_object('full_name', 'س٦', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'Q100', 'nationality', 'Omani'),
         jsonb_build_object('full_name', 'س٧', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'Q100'),
         jsonb_build_object('full_name', 'س٨', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'Q100'),
         jsonb_build_object('full_name', 'س٩', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'national_id', 'id_number', 'N500', 'nationality', 'Omani'),
         jsonb_build_object('full_name', 'س١٠', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'residence', 'id_number', 'R 77'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code') || coalesce('=' || (x ->> 'value'), ''), ' ')
                    from jsonb_array_elements(v -> 'errors') x),
                 '1:id_number/duplicate 5:id_number/duplicate_row=4 9:id_number/duplicate 10:id_number/duplicate',
                 'hid_07: import: a passport per nationality; none without one; national / residence numbers whatever the nationality');
  -- the rows that pass are imported (the same number as held, of another nationality / without one)
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(
         jsonb_build_object('full_name', 'س٢', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'P900', 'nationality', 'Saudi'),
         jsonb_build_object('full_name', 'س٣', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'P900')))));
  return next is((v ->> 'employees') || ':' || (v ->> 'identities'), '2:2', 'hid_07: import: the same passport of another nationality / without one is imported');
  v := tests.hid_ase(r, 'hr', format('select public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
         jsonb_build_array(jsonb_build_object('full_name', 'س١١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'P 900',
                                              'nationality', 'saudi')))));
  return next is(v ->> 'code' || ':' || (v -> 'detail' -> 'errors' -> 0 ->> 'field') || '/' || (v -> 'detail' -> 'errors' -> 0 ->> 'code'),
                 'VALIDATION_FAILED:id_number/duplicate', 'hid_07: import apply: the same passport and nationality is refused');
end $$;

-- ------------------------------------------------------------------ hid_08 the import's id_expired warnings
create or replace function tests.test_hid_08_import_warnings()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid08@x.test');
  c uuid := tests.hid_k(r, 'company');
  rows jsonb := jsonb_build_array(
    jsonb_build_object('full_name', 'و١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'W101', 'id_expiry', '01/02/2021'),
    jsonb_build_object('full_name', 'و٢', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'W102', 'id_expiry', '2099-01-01'),
    jsonb_build_object('full_name', 'و٣', 'branch', 'MAIN', 'hired_on', '2024-01-01'),
    jsonb_build_object('full_name', 'و٤', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'residence', 'id_number', 'W104', 'id_expiry', '2020-12-31'));
  expected jsonb := jsonb_build_array(jsonb_build_object('code', 'id_expired', 'row', 1, 'id_expiry', '2021-02-01'),
                                      jsonb_build_object('code', 'id_expired', 'row', 4, 'id_expiry', '2020-12-31'));
  req uuid := gen_random_uuid();
  v jsonb;
begin
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c, rows));
  return next is((v ->> 'valid') || ':' || (v -> 'warnings')::text, 'true:' || expected::text, 'hid_08: validate warns of each expired document with its row');
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', req, 'rows', rows)));
  return next is(v -> 'warnings', expected, 'hid_08: apply returns the same warnings');
  return next is((select count(*)::int from public.employee_identity i join public.employees e on e.id = i.employee_id
                   where e.company_id = c and i.id_expiry < (r ->> 'today')::date), 2, 'hid_08: ... and the expired documents are imported');
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', req, 'rows', rows)));
  -- the warnings are not stored (identity data, hid_09): a replay answers the job's result, whose warnings are []
  return next is((v ->> 'replayed') || ':' || (v -> 'warnings')::text || ':' || (v ->> 'employees'), 'true:[]:4',
                 'hid_08: a replay answers the stored result: no warning');
  -- a file with an error: no warnings (as no counts and no preview)
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c, rows || jsonb_build_array(
         jsonb_build_object('full_name', 'و٥', 'branch', 'MAIN', 'hired_on', 'x'))));
  return next is((v ->> 'valid') || ':' || (v -> 'warnings')::text, 'false:[]', 'hid_08: an invalid file carries no warnings');
  -- a file without identity: no warnings
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c,
         jsonb_build_array(jsonb_build_object('full_name', 'و٦', 'branch', 'MAIN', 'hired_on', '2024-01-01'))));
  return next is(v -> 'warnings', '[]'::jsonb, 'hid_08: no identity, no warning');
end $$;

-- ------------------------------------------------------------------ hid_09 the import stores no identity value outside employee_identity
create or replace function tests.test_hid_09_import_privacy()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid09@x.test');
  c uuid := tests.hid_k(r, 'company');
  -- distinctive values: none may appear in import_jobs nor in what audit_log_list shows without hr.employees.manage
  secrets text[] := array['ZQ90817', 'ZQ90818', '2019-07-23', '1988-11-27', 'SIQ5551', 'SIQ5552', 'زامبية', 'ZAMBIAN', 'Zambian',
                          '23/07/2019', '27/11/1988'];
  rows jsonb := jsonb_build_array(
    jsonb_build_object('full_name', 'خ١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'passport', 'id_number', 'ZQ90817',
                       'id_expiry', '23/07/2019', 'nationality', 'زامبية', 'date_of_birth', '27/11/1988', 'gender', 'أنثى', 'social_insurance_no', 'SIQ5551'),
    jsonb_build_object('full_name', 'خ٢', 'branch', 'B', 'hired_on', '2024-01-01', 'id_type', 'residence', 'id_number', 'ZQ90818',
                       'id_expiry', '2019-07-23', 'nationality', 'Zambian', 'date_of_birth', '1988-11-27', 'social_insurance_no', 'SIQ5552'));
  req uuid := gen_random_uuid();
  v jsonb;
  t text;
  n int;
begin
  -- hr of all branches imports two employees (MAIN and B), both documents expired
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', req, 'rows', rows)));
  return next is((v ->> 'employees') || ':' || (v ->> 'identities') || ':' || (v -> 'warnings')::text,
                 '2:2:' || jsonb_build_array(jsonb_build_object('code', 'id_expired', 'row', 1, 'id_expiry', '2019-07-23'),
                                             jsonb_build_object('code', 'id_expired', 'row', 2, 'id_expiry', '2019-07-23'))::text,
                 'hid_09: the live apply answer carries the id_expired warnings');
  -- (a) the stored job and every audit row of the import: no identity value
  select string_agg(j::text, ' ') into t from public.import_jobs j where j.company_id = c and j.kind = 'employees';
  return next is((select j.result -> 'warnings' from public.import_jobs j where j.company_id = c and j.client_request_id = req), '[]'::jsonb,
                 'hid_09: the job''s stored result keeps warnings []');
  return next is((select string_agg(x, ',') from unnest(secrets) x where t ilike '%' || x || '%'), null, 'hid_09: import_jobs holds no identity value');
  select string_agg(concat_ws(' ', l.old_data::text, l.new_data::text), ' ') into t
    from audit.log l where l.company_id = c and l.table_name <> 'employee_identity';
  return next is((select string_agg(x, ',') from unnest(secrets) x where t ilike '%' || x || '%'), null,
                 'hid_09: no audit row but employee_identity''s holds an identity value');
  -- (b) the accountant (audit.view, no hr.employees.manage): audit_log_list shows the import's rows, and no identity value anywhere
  v := tests.hid_as(r, 'acc', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('limit', 200)));
  return next ok((select count(*) from jsonb_array_elements(v -> 'items') x where x ->> 'table_name' = 'import_jobs') >= 1,
                 'hid_09: the accountant lists the import job''s audit rows');
  return next is((select string_agg(x, ',') from unnest(secrets) x where v::text ilike '%' || x || '%'), null,
                 'hid_09: ... and audit_log_list shows the accountant no identity value');
  v := tests.hid_as(r, 'acc', format('public.audit_log_list(%L, %L::jsonb)', c, jsonb_build_object('table_name', 'import_jobs')));
  return next is((select string_agg(x, ',') from unnest(secrets) x where v::text ilike '%' || x || '%'), null,
                 'hid_09: ... nor by the import_jobs table');
  -- (c) hr of MAIN only (hr.employees.manage, not of B) reads import_jobs: the job, and no identity value (the employee of B's included)
  perform tests.as_user(tests.hid_k(r, 'hrm'));
  select count(*)::int, string_agg(j::text, ' ') into n, t from public.import_jobs j where j.company_id = c;
  perform tests.as_postgres();
  return next is(n, 1, 'hid_09: hr of MAIN reads the import job');
  return next is((select string_agg(x, ',') from unnest(secrets) x where t ilike '%' || x || '%'), null,
                 'hid_09: ... and no identity value in it');
  -- (d) a replay answers the stored result: no warning
  v := tests.hid_as(r, 'hr', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', req, 'rows', rows)));
  return next is((v ->> 'replayed') || ':' || (v -> 'warnings')::text, 'true:[]', 'hid_09: a replay carries no warning');
  -- the identities are stored where they belong
  return next is((select count(*)::int from public.employee_identity i where i.company_id = c and i.id_number in ('ZQ90817', 'ZQ90818')), 2,
                 'hid_09: the two identities are in employee_identity');
end $$;

-- ------------------------------------------------------------------ hid_10 the import and the branches the caller cannot read (H)
-- hr of MAIN only (hrm) must not learn from the import whether a number is held at branch B: the id_number and social_insurance_no columns
-- are refused per row (out_of_scope) whatever the value, so a held number and a fresh one get exactly the same answer; hr of every branch
-- keeps duplicate; a company of one branch is unaffected (its member covers every branch)
create or replace function tests.test_hid_10_import_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid10@x.test');
  c uuid := tests.hid_k(r, 'company');
  held jsonb; fresh jsonb; v jsonb; rows jsonb;
  u uuid; c1 uuid; m1 uuid; hr1 uuid; e1 uuid; e2 uuid;
begin
  -- the employee of B holds a national number and an insurance number
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', r ->> 'e2', 'id_type', 'national_id', 'id_number', 'NB-1000', 'social_insurance_no', 'SB-1000'));
  -- validate: a number held at B and a fresh one, the same answer (row by row, code by code)
  held := tests.hid_as(r, 'hrm', format('public.import_employees_validate(%L, %L::jsonb)', c, jsonb_build_array(
            jsonb_build_object('full_name', 'م١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'national_id', 'id_number', 'NB1000',
                               'social_insurance_no', 'sb 1000'))));
  fresh := tests.hid_as(r, 'hrm', format('public.import_employees_validate(%L, %L::jsonb)', c, jsonb_build_array(
            jsonb_build_object('full_name', 'م١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'national_id', 'id_number', 'NF5555',
                               'social_insurance_no', 'SF 5555'))));
  return next is(held, fresh, 'hid_10: hr of MAIN: validate answers a number held at B exactly as a fresh one');
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(held -> 'errors') x),
                 '1:id_number/out_of_scope 1:social_insurance_no/out_of_scope', 'hid_10: ... both columns out_of_scope');
  -- the bulk case of the review: many candidates, one of them held at B: every row the same refusal, no duplicate anywhere
  select jsonb_agg(jsonb_build_object('full_name', 'ك' || g, 'branch', 'MAIN', 'hired_on', '2024-01-01',
                                      'social_insurance_no', case when g = 37 then 'SB1000' else 'SC' || g end) order by g)
    into rows from generate_series(1, 60) g;
  v := tests.hid_as(r, 'hrm', format('public.import_employees_validate(%L, %L::jsonb)', c, rows));
  return next is((select count(*)::int from jsonb_array_elements(v -> 'errors') x where x ->> 'code' = 'out_of_scope'
                    and x ->> 'field' = 'social_insurance_no'), 60, 'hid_10: 60 candidates: 60 out_of_scope');
  return next is((select count(*)::int from jsonb_array_elements(v -> 'errors') x where x ->> 'code' <> 'out_of_scope'), 0,
                 'hid_10: ... and no other answer (no duplicate, no duplicate_row)');
  -- the same number twice in the file: no duplicate_row either (nothing they send is compared)
  v := tests.hid_as(r, 'hrm', format('public.import_employees_validate(%L, %L::jsonb)', c, jsonb_build_array(
         jsonb_build_object('full_name', 'د١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'social_insurance_no', 'SD1'),
         jsonb_build_object('full_name', 'د٢', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'social_insurance_no', 'SD1'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'code'), ' ') from jsonb_array_elements(v -> 'errors') x),
                 '1:out_of_scope 2:out_of_scope', 'hid_10: twice in the file: out_of_scope on each row only');
  -- apply: the same refusal, held or fresh; nothing written
  held := tests.hid_ase(r, 'hrm', format('select public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
            jsonb_build_array(jsonb_build_object('full_name', 'ن١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'national_id', 'id_number', 'NB 1000')))));
  fresh := tests.hid_ase(r, 'hrm', format('select public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
            jsonb_build_array(jsonb_build_object('full_name', 'ن١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'national_id', 'id_number', 'NF 7777')))));
  return next is(held, fresh, 'hid_10: hr of MAIN: apply answers a number held at B exactly as a fresh one');
  return next is(held ->> 'code' || ':' || tests.hid_codes(held), 'VALIDATION_FAILED:id_number/out_of_scope', 'hid_10: ... id_number/out_of_scope');
  return next is((select count(*)::int from public.employees where company_id = c and full_name = 'ن١'), 0, 'hid_10: ... nothing written');
  -- the other identity columns still import for hr of MAIN
  v := tests.hid_as(r, 'hrm', format('public.import_employees_apply(%L, %L::jsonb)', c, jsonb_build_object('request_id', gen_random_uuid(), 'rows',
         jsonb_build_array(jsonb_build_object('full_name', 'و١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'nationality', 'سوداني', 'gender', 'ذكر',
                                              'date_of_birth', '1990-01-01')))));
  return next is((v ->> 'employees') || ':' || (v ->> 'identities'), '1:1', 'hid_10: hr of MAIN imports the nationality, gender and birth date');
  return next is((select tests.hid_row(e.id) from public.employees e where e.company_id = c and e.full_name = 'و١'), '-|-|-|سوداني|1990-01-01|male|-',
                 'hid_10: ... stored');
  -- hr of every branch: duplicate, as before
  v := tests.hid_as(r, 'hr', format('public.import_employees_validate(%L, %L::jsonb)', c, jsonb_build_array(
         jsonb_build_object('full_name', 'م١', 'branch', 'MAIN', 'hired_on', '2024-01-01', 'id_type', 'national_id', 'id_number', 'NB1000',
                            'social_insurance_no', 'sb 1000'))));
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(v -> 'errors') x),
                 '1:id_number/duplicate 1:social_insurance_no/duplicate', 'hid_10: hr of every branch still gets duplicate');
  -- a company of one branch: its hr member listed on that branch covers every branch: duplicate, and the numbers import
  u := tests.create_user('hid10b@x.test');
  perform tests.set_claims(u);
  v := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة فرع واحد', 'branch_name', 'الرئيسي'));
  c1 := (v ->> 'company_id')::uuid; m1 := (v ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  hr1 := tests.create_user('hr1.hid10b@x.test');
  perform tests.add_member(c1, hr1, 'hr', array['MAIN']);
  perform tests.as_user(hr1);
  e1 := (public.employee_upsert(c1, jsonb_build_object('full_name', 'واحد', 'branch_id', m1, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  e2 := (public.employee_upsert(c1, jsonb_build_object('full_name', 'اثنان', 'branch_id', m1, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  perform public.employee_identity_set(c1, jsonb_build_object('employee_id', e1, 'social_insurance_no', 'ONE-1'));
  v := public.import_employees_validate(c1, jsonb_build_array(
         jsonb_build_object('full_name', 'ثالث', 'hired_on', '2024-01-01', 'social_insurance_no', 'one 1'),
         jsonb_build_object('full_name', 'رابع', 'hired_on', '2024-01-01', 'social_insurance_no', 'TWO-2')));
  perform tests.as_postgres();
  return next is((select string_agg((x ->> 'row') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ') from jsonb_array_elements(v -> 'errors') x),
                 '1:social_insurance_no/duplicate', 'hid_10: one branch: its hr member (listed on it) gets duplicate, the fresh number passes');
  perform tests.as_user(hr1);
  v := tests.hid_err(format('select public.employee_identity_set(%L, %L::jsonb)', c1, jsonb_build_object('employee_id', e2, 'social_insurance_no', 'ONE1')));
  perform tests.as_postgres();
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:social_insurance_no', 'hid_10: ... and employee_identity_set raises DUPLICATE');
end $$;

-- ------------------------------------------------------------------ hid_11 employee_identity_set's collisions and the branches the caller cannot read (H)
create or replace function tests.test_hid_11_set_collisions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hid_new('hid11@x.test');
  c uuid := tests.hid_k(r, 'company');
  e1 text := r ->> 'e1'; e2 text := r ->> 'e2'; e3 text;
  k text; kh text;
  v jsonb; i int;
begin
  k := 'm:' || (select m.id from public.company_members m where m.company_id = c and m.user_id = tests.hid_k(r, 'hrm')) || ':employee_identity_dup';
  kh := 'm:' || (select m.id from public.company_members m where m.company_id = c and m.user_id = tests.hid_k(r, 'hr')) || ':employee_identity_dup';
  e3 := tests.hid_as(r, 'hr', format('public.employee_upsert(%L, %L::jsonb)', c,
          jsonb_build_object('full_name', 'ثالث الهوية', 'branch_id', r ->> 'main', 'hired_on', '2020-01-01'))) ->> 'id';
  -- held at B (e2) and at MAIN (e3)
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e2, 'id_type', 'passport', 'id_number', 'PB-1', 'nationality', 'Egyptian',
                                                   'social_insurance_no', 'SB-1'));
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e3, 'id_type', 'national_id', 'id_number', 'NM-1'));
  perform tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'id_type', 'passport', 'id_number', 'PB1', 'nationality', 'Sudanese'));
  -- hr of MAIN: a collision with B is answered without raising, nothing written, and counted (the count survives: nothing raised)
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'sb 1'));
  return next is(v, jsonb_build_object('ok', false, 'code', 'DUPLICATE', 'field', 'social_insurance_no', 'employee_id', e1),
                 'hid_11: hr of MAIN: an insurance number held at B = {ok:false, DUPLICATE} (not raised)');
  return next is(tests.hid_row(e1::uuid), 'passport|PB1|-|Sudanese|-|-|-', 'hid_11: ... nothing written');
  return next is((select count(*)::int from private.rate_hits where key = k), 1, 'hid_11: ... and counted');
  -- the passport and nationality path: changing the nationality makes the key collide with B's passport
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'nationality', ' egyptian'));
  return next is(v ->> 'ok' || ':' || (v ->> 'code') || ':' || (v ->> 'field'), 'false:DUPLICATE:id_number', 'hid_11: a nationality that makes the passport collide: the same answer');
  -- a collision inside the caller's own branches gets the same unraised answer (it never says where the holder is)
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'id_type', 'national_id', 'id_number', 'NM1', 'nationality', null));
  return next is(v ->> 'ok' || ':' || (v ->> 'code') || ':' || (v ->> 'field'), 'false:DUPLICATE:id_number', 'hid_11: a collision at MAIN: the same answer');
  return next is((select count(*)::int from private.rate_hits where key = k), 3, 'hid_11: three collisions counted');
  -- a fresh number is written
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SM-9'));
  return next is((v ->> 'changed') || ':' || (v ? 'ok')::text, 'true:false', 'hid_11: a fresh number is written (the usual result, no ok key)');
  -- up to ten collisions an hour
  for i in 1 .. 7 loop
    perform tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SB1'));
  end loop;
  return next is((select count(*)::int from private.rate_hits where key = k), 10, 'hid_11: ten collisions counted');
  -- then any change of a number by that member is refused BEFORE it is compared: a held number and a fresh one, the same answer
  v := tests.hid_sete(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SB1'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'reason'), 'RATE_LIMITED:identity_duplicates', 'hid_11: the 11th: RATE_LIMITED');
  return next ok((v -> 'detail' ->> 'retry_after')::int between 1 and 3600, 'hid_11: ... with retry_after');
  return next is((select x ->> 'code' || ':' || (x -> 'detail' ->> 'reason')
                    from tests.hid_sete(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SZ-12345')) x),
                 'RATE_LIMITED:identity_duplicates', 'hid_11: ... a fresh number gets the same refusal');
  return next is(tests.hid_sete(r, 'hrm', jsonb_build_object('employee_id', e1, 'nationality', 'Egyptian', 'id_type', 'passport', 'id_number', 'PB1')) ->> 'code',
                 'RATE_LIMITED', 'hid_11: ... and so does a passport''s nationality');
  return next is(tests.hid_row(e1::uuid), 'passport|PB1|-|Sudanese|-|-|SM-9', 'hid_11: ... nothing changed');
  -- a change that touches no number is not limited
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'gender', 'male', 'date_of_birth', '1990-01-01', 'id_expiry', '2031-01-01'));
  return next is(v ->> 'changed', 'true', 'hid_11: a gender, a birth date and an expiry are still saved');
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', null));
  return next is(v ->> 'changed' || ':' || coalesce(v ->> 'social_insurance_no', 'null'), 'true:null', 'hid_11: ... and a number may be cleared');
  return next is((select count(*)::int from private.rate_hits where key = k), 10, 'hid_11: the refusals added nothing to the count');
  -- hr of every branch: DUPLICATE raised, never counted, never limited
  v := tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SB1'));
  return next is(v ->> 'code' || ':' || (v -> 'detail' ->> 'field'), 'DUPLICATE:social_insurance_no', 'hid_11: hr of every branch: DUPLICATE raised');
  for i in 1 .. 11 loop
    perform tests.hid_sete(r, 'hr', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SB1'));
  end loop;
  return next is((select count(*)::int from private.rate_hits where key = kh), 0, 'hid_11: ... not counted');
  v := tests.hid_set(r, 'hr', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SM-10'));
  return next is(v ->> 'changed', 'true', 'hid_11: ... and not limited');
  -- an hour later the member may try again
  update private.rate_hits set hit_at = hit_at - interval '61 minutes' where key = k;
  v := tests.hid_set(r, 'hrm', jsonb_build_object('employee_id', e1, 'social_insurance_no', 'SM-11'));
  return next is(v ->> 'changed', 'true', 'hid_11: after the hour hr of MAIN writes a number again');
end $$;
