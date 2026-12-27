-- Mizan missing fields M6 (migration 20270121000006): a supplier's legal, contact and bank data.
--   sid_01 the columns' checks (the last word for any writer) and supplier_bank's checks
--   sid_02 supplier_upsert: the new keys on create and update, "not sent stays", null / blank clears, validation, an old payload unchanged
--   sid_03 bank_changed_at / bank_changed_by: stamped only when a bank value really changes (and by whom); bank_first_entry: the first entry
--          (the row's insert) told from a real change, for good
--   sid_04 audit: the old and new bank values in audit.log; audit_log_list lists supplier_bank rows only to who may read them
--   sid_05 duplicate tax number / commercial registration: saved, with a warning naming the other supplier (company-wide)
--   sid_06 who reads the bank details (supplier_bank RLS) and who writes them
--   sid_07 the suppliers import: the new optional columns, their rules, the duplicate warnings, the bank stamp; an old file as before
-- Helpers: purchases_suppliers/suppliers.test.sql (tests.sup_new: owner `user`, accountant `acc_u`, branch manager of B `bm_u`, all-branch
-- branch manager `mgr_u`, cashier `cash_u`, storekeeper `km_u`; tests.sup_up, tests.sup_err, tests.sup_count), inventory/transfers.test.sql
-- (tests.tr_k), accounting/accounts.test.sql (tests.acc_new_company).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the bank row of a supplier as postgres: bank_name|bank_account_no|iban|changed_at = given|changed_by (null fields as '-')
create or replace function tests.sid_bank(p_supplier uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select coalesce(b.bank_name, '-') || '|' || coalesce(b.bank_account_no, '-') || '|' || coalesce(b.iban, '-')
    into v from public.supplier_bank b where b.supplier_id = p_supplier;
  return coalesce(v, 'none');
end $$;

-- sets a supplier's bank stamp to a past time (as postgres; the stamp and audit triggers off for this one write, which is no bank change)
create or replace function tests.sid_backdate(p_supplier uuid, p_at timestamptz)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  alter table public.supplier_bank disable trigger user;
  update public.supplier_bank set bank_changed_at = p_at, bank_changed_by = null where supplier_id = p_supplier;
  alter table public.supplier_bank enable trigger user;
end $$;

-- the "field/code" pairs of a refusal's errors, sorted
create or replace function tests.sid_codes(e jsonb)
returns text language sql immutable as $$
  select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ' ' order by (x ->> 'field') collate "C", (x ->> 'code') collate "C")
    from jsonb_array_elements(e -> 'detail' -> 'errors') x $$;

-- audit_log_list as a user: the number of items of one table
create or replace function tests.sid_audit(r jsonb, p_user text, p_table text)
returns int language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.audit_log_list(tests.tr_k(r, 'company'), jsonb_build_object('table_name', p_table, 'limit', 200));
  perform tests.as_postgres();
  return jsonb_array_length(v -> 'items');
end $$;

-- ------------------------------------------------------------------ sid_01 checks
create or replace function tests.test_sid_01_checks()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid01@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد الفحص"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next lives_ok(format($q$update public.suppliers set tax_number = '300-123', commercial_registration = 'CR 77', contact_name = 'أحمد',
                                 email = 'a@example.com' where id = %L$q$, s), 'sid_01: plain values pass');
  return next throws_ok(format($q$update public.suppliers set tax_number = ' 300' where id = %L$q$, s), '23514', null,
                        'sid_01: a tax number with a leading blank is refused');
  return next throws_ok(format($q$update public.suppliers set tax_number = '' where id = %L$q$, s), '23514', null,
                        'sid_01: ... an empty one (null is "none")');
  return next throws_ok(format($q$update public.suppliers set tax_number = repeat('1', 41) where id = %L$q$, s), '23514', null,
                        'sid_01: ... one over 40 characters');
  return next throws_ok(format($q$update public.suppliers set commercial_registration = E'12\n34' where id = %L$q$, s), '23514', null,
                        'sid_01: a line break in the commercial registration is refused');
  return next throws_ok(format($q$update public.suppliers set contact_name = E'\u202eعلي' where id = %L$q$, s), '23514', null,
                        'sid_01: a bidi override in the contact name is refused');
  return next throws_ok(format($q$update public.suppliers set email = 'no-at.sd' where id = %L$q$, s), '23514', null,
                        'sid_01: an e-mail without @ is refused');
  return next throws_ok(format($q$update public.suppliers set contact_name = repeat('م', 201) where id = %L$q$, s), '23514', null,
                        'sid_01: a contact name over 200 characters is refused');
  -- wave-2 fix: the two numbers are stored with ASCII digits, as a customer's (supplier_upsert and the import convert them first)
  return next throws_ok(format($q$update public.suppliers set tax_number = '٣٠٠-١٢٣' where id = %L$q$, s), '23514', null,
                        'sid_01: a tax number with Arabic-Indic digits is refused (stored as ASCII)');
  return next throws_ok(format($q$update public.suppliers set commercial_registration = 'CR ۷۷' where id = %L$q$, s), '23514', null,
                        'sid_01: ... a registration with Persian digits too');
  -- supplier_bank
  return next lives_ok(format($q$insert into public.supplier_bank (company_id, supplier_id, bank_name, bank_account_no, iban)
                                 values (%L, %L, 'بنك الخرطوم', '0123456789', 'SD2129010501234001')$q$, c, s),
                       'sid_01: a Sudanese IBAN and a local account number pass');
  return next throws_ok(format($q$update public.supplier_bank set iban = 'SD2129010501234002' where supplier_id = %L$q$, s), '23514', null,
                        'sid_01: an IBAN whose check digits do not match is refused');
  return next throws_ok(format($q$update public.supplier_bank set iban = 'sd2129010501234001' where supplier_id = %L$q$, s), '23514', null,
                        'sid_01: ... a lower-case one (stored compact, upper case)');
  return next throws_ok(format($q$update public.supplier_bank set bank_account_no = '12  34' where supplier_id = %L$q$, s), '23514', null,
                        'sid_01: an account number with a double blank is refused');
  return next throws_ok(format($q$update public.supplier_bank set bank_account_no = '١٢٣' where supplier_id = %L$q$, s), '23514', null,
                        'sid_01: ... one with Arabic digits (stored as ASCII)');
  return next throws_ok(format($q$update public.supplier_bank set bank_name = E'بنك\tالخرطوم' where supplier_id = %L$q$, s), '23514', null,
                        'sid_01: a tab in the bank name is refused');
  return next throws_ok(format($q$insert into public.supplier_bank (company_id, supplier_id) values (%L, %L)$q$, c, s), '23505', null,
                        'sid_01: one bank row per supplier');
  return next ok((select bank_changed_at is not null from public.supplier_bank where supplier_id = s), 'sid_01: an inserted row is stamped');
end $$;

-- ------------------------------------------------------------------ sid_02 supplier_upsert
create or replace function tests.test_sid_02_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid02@x.test'); c uuid := tests.tr_k(r, 'company'); a jsonb; s uuid; e jsonb; old jsonb;
begin
  -- an old payload: exactly as before, with the two new result keys
  a := tests.sup_up(r, 'acc_u', '{"name":"مورد قديم","phone":"0912000300"}'::jsonb);
  return next is(a - 'id', '{"code":"S00001","created":true,"warnings":[],"bank_changed":false}'::jsonb,
                 'sid_02: an old payload is saved as before (warnings [] and bank_changed false added)');
  return next is(tests.sid_bank((a ->> 'id')::uuid), 'none', 'sid_02: ... and no bank row is made');
  -- create with every new key (trimmed; the IBAN compact and upper case; Arabic digits of the account made ASCII)
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('name', 'شركة النيل', 'tax_number', '  300-123-456 ', 'commercial_registration', E'\u00a0CR/2024/77',
         'contact_name', ' عثمان علي ', 'email', 'sales@example.com ', 'bank_name', ' بنك الخرطوم ', 'bank_account_no', '٠١٢٣ ٤٥٦٧',
         'iban', 'sd21 2901 0501 2340 01'));
  s := (a ->> 'id')::uuid;
  return next is((a ->> 'created') || ':' || (a ->> 'bank_changed') || ':' || (a -> 'warnings'), 'true:true:[]', 'sid_02: created, bank set');
  perform tests.as_postgres();
  return next is((select tax_number || '|' || commercial_registration || '|' || contact_name || '|' || email from public.suppliers where id = s),
                 '300-123-456|CR/2024/77|عثمان علي|sales@example.com', 'sid_02: legal and contact data stored trimmed');
  return next is(tests.sid_bank(s), 'بنك الخرطوم|0123 4567|SD2129010501234001', 'sid_02: bank data stored (IBAN compact, upper case; ASCII digits)');
  -- not sent stays unchanged (an update of the name only; a reactivation)
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'name', 'شركة النيل للتوريدات'));
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'is_active', true));
  perform tests.as_postgres();
  return next is((select name || '|' || tax_number || '|' || commercial_registration || '|' || contact_name || '|' || email from public.suppliers where id = s),
                 'شركة النيل للتوريدات|300-123-456|CR/2024/77|عثمان علي|sales@example.com', 'sid_02: a key not sent stays unchanged');
  return next is(tests.sid_bank(s), 'بنك الخرطوم|0123 4567|SD2129010501234001', 'sid_02: ... the bank data too');
  -- one bank key alone: the others stay
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'bank_account_no', '777-888'));
  return next is(tests.sid_bank(s), 'بنك الخرطوم|777-888|SD2129010501234001', 'sid_02: one bank key changes alone');
  -- null and blank clear
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'tax_number', null, 'email', '   ', 'iban', null, 'bank_name', ''));
  perform tests.as_postgres();
  return next is((select coalesce(tax_number, '-') || '|' || coalesce(email, '-') || '|' || commercial_registration from public.suppliers where id = s),
                 '-|-|CR/2024/77', 'sid_02: a json null or a blank clears a field');
  return next is(tests.sid_bank(s), '-|777-888|-', 'sid_02: ... a bank field too');
  -- validation: every wrong field named, nothing written
  perform tests.as_postgres();
  old := (select to_jsonb(x) - 'updated_at' from public.suppliers x where id = s);
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, %L)$q$, c, jsonb_build_object('id', s,
         'tax_number', repeat('9', 41), 'commercial_registration', E'1\u20292', 'contact_name', 5, 'email', 'a@b', 'bank_name', E'x\u0007y',
         'bank_account_no', 'حساب ١٢', 'iban', 'SD2129010501234002')));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'sid_02: wrong values are refused');
  return next is(tests.sid_codes(e),
                 'bank_account_no/invalid bank_name/invalid commercial_registration/invalid contact_name/invalid email/invalid iban/checksum tax_number/invalid',
                 'sid_02: every wrong field is named (a mistyped IBAN: iban/checksum)');
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, %L)$q$, c, jsonb_build_object('id', s, 'iban', 'SD21 2901', 'email', 'a b@example.com')));
  return next is(tests.sid_codes(e), 'email/invalid iban/invalid', 'sid_02: an IBAN of the wrong shape: iban/invalid; a blank in an e-mail: invalid');
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, %L)$q$, c, jsonb_build_object('id', s, 'bank_account_no', true, 'iban', 12)));
  return next is(tests.sid_codes(e), 'bank_account_no/invalid iban/invalid', 'sid_02: a value that is not a string is invalid');
  perform tests.as_postgres();
  return next is((select to_jsonb(x) - 'updated_at' from public.suppliers x where id = s), old, 'sid_02: nothing was written');
  -- the IBAN of a Gulf supplier, the e-mail kept as typed
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('name', 'Gulf Trading', 'currency', 'USD', 'iban', 'AE07 0331 2345 6789 0123 456', 'email', 'Ops@Example.COM'));
  perform tests.as_postgres();
  return next is(tests.sid_bank((a ->> 'id')::uuid) || '|' || (select email from public.suppliers where id = (a ->> 'id')::uuid),
                 '-|-|AE070331234567890123456|Ops@Example.COM', 'sid_02: a UAE IBAN passes; the e-mail is kept as typed');
  -- the writer's right: purchases.suppliers.manage (a payer may read the bank data, not change it)
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.payment.post', true);
  e := tests.sup_err(r, 'bm_u', format($q$select public.supplier_upsert(%L, %L)$q$, c, jsonb_build_object('id', s, 'iban', 'GB82WEST12345698765432')));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.suppliers.manage',
                 'sid_02: a payer without purchases.suppliers.manage cannot change the bank data');
end $$;

-- ------------------------------------------------------------------ sid_03 the bank stamp
create or replace function tests.test_sid_03_bank_stamp()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid03@x.test'); c uuid := tests.tr_k(r, 'company'); a jsonb; s uuid; s2 uuid;
  t0 timestamptz := timestamptz '2026-01-02 03:04:05+00';
begin
  a := tests.sup_up(r, 'acc_u', '{"name":"مورد البنك","bank_name":"بنك فيصل","bank_account_no":"1234567"}'::jsonb);
  s := (a ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select (bank_changed_at = now())::text || ':' || (bank_changed_by = tests.tr_k(r, 'acc_u'))::text from public.supplier_bank where supplier_id = s),
                 'true:true', 'sid_03: bank data entered on creation: stamped now, by the accountant');
  perform tests.sid_backdate(s, t0);
  -- no real change: the same values sent again (blanks around them, the IBAN key null as stored), other keys changed
  a := tests.sup_up(r, 'user', '{}'::jsonb || jsonb_build_object('id', s, 'name', 'مورد البنك 2', 'tax_number', '555', 'bank_name', ' بنك فيصل ',
         'bank_account_no', '1234567', 'iban', null));
  return next is(a ->> 'bank_changed', 'false', 'sid_03: the same bank values again: bank_changed false');
  perform tests.as_postgres();
  return next is((select bank_changed_at = t0 and bank_changed_by is null from public.supplier_bank where supplier_id = s), true,
                 'sid_03: ... and the stamp is unchanged');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'supplier_bank' and action = 'update'), 0,
                 'sid_03: ... and no bank audit row is written');
  -- a real change, by the owner
  a := tests.sup_up(r, 'user', jsonb_build_object('id', s, 'bank_account_no', '7654321'));
  return next is(a ->> 'bank_changed', 'true', 'sid_03: a new account number: bank_changed true');
  perform tests.as_postgres();
  return next is((select (bank_changed_at = now())::text || ':' || (bank_changed_by = tests.tr_k(r, 'user'))::text from public.supplier_bank where supplier_id = s),
                 'true:true', 'sid_03: ... stamped now, by the owner');
  -- clearing is a change too
  perform tests.sid_backdate(s, t0);
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'bank_name', null, 'bank_account_no', null));
  perform tests.as_postgres();
  return next is((a ->> 'bank_changed') || ':' || (select (bank_changed_at = now())::text from public.supplier_bank where supplier_id = s), 'true:true',
                 'sid_03: clearing the bank data is a change (stamped)');
  -- a writer cannot forge the stamp: an update that changes no bank value keeps the stored stamp
  perform tests.sid_backdate(s, t0);
  update public.supplier_bank set bank_changed_at = now(), bank_changed_by = tests.tr_k(r, 'acc_u') where supplier_id = s;
  return next is((select bank_changed_at = t0 and bank_changed_by is null from public.supplier_bank where supplier_id = s), true,
                 'sid_03: the stamp itself cannot be rewritten without a bank change');
  -- a supplier without bank data: sending only nulls writes no bank row
  s2 := (tests.sup_up(r, 'acc_u', '{"name":"مورد بلا بنك"}'::jsonb) ->> 'id')::uuid;
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s2, 'bank_name', null, 'iban', ''));
  return next is((a ->> 'bank_changed') || ':' || tests.sid_bank(s2), 'false:none', 'sid_03: clearing what was never set writes nothing');
  -- set later on an existing supplier: stamped then
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s2, 'iban', 'GB82 WEST 1234 5698 7654 32'));
  perform tests.as_postgres();
  return next is((a ->> 'bank_changed') || ':' || (select (bank_changed_at = now())::text from public.supplier_bank where supplier_id = s2), 'true:true',
                 'sid_03: a first IBAN on an existing supplier is stamped');
end $$;

-- ------------------------------------------------------------------ sid_03b first entry or change (bank_first_entry)
create or replace function tests.test_sid_03b_first_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid03b@x.test'); c uuid := tests.tr_k(r, 'company'); a jsonb; s uuid; s2 uuid; s3 uuid;
  t0 timestamptz := timestamptz '2026-01-02 03:04:05+00';
begin
  -- entered with the new supplier: a first entry
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد أول إدخال","bank_account_no":"1234567"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select bank_first_entry from public.supplier_bank where supplier_id = s), true, 'sid_03b: bank data entered on creation is a first entry');
  -- the same values again (no real change): still the first entry, the stamp kept
  perform tests.sid_backdate(s, t0);
  a := tests.sup_up(r, 'user', jsonb_build_object('id', s, 'name', 'مورد أول إدخال ٢', 'bank_account_no', ' 1234567 '));
  perform tests.as_postgres();
  return next is((a ->> 'bank_changed') || ':' || (select bank_first_entry::text from public.supplier_bank where supplier_id = s), 'false:true',
                 'sid_03b: a save with the same bank values keeps the first entry');
  -- a real change: no longer a first entry
  a := tests.sup_up(r, 'user', jsonb_build_object('id', s, 'bank_account_no', '7654321'));
  perform tests.as_postgres();
  return next is((a ->> 'bank_changed') || ':' || (select bank_first_entry::text from public.supplier_bank where supplier_id = s), 'true:false',
                 'sid_03b: a real change is a change, not a first entry');
  -- cleared, then entered again: a change, never a first entry again (the row stays)
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'bank_account_no', null));
  perform tests.as_postgres();
  return next is((select bank_first_entry::text || ':' || tests.sid_bank(s) from public.supplier_bank where supplier_id = s), 'false:-|-|-',
                 'sid_03b: clearing is a change (the row stays, empty)');
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'bank_account_no', '9990001'));
  perform tests.as_postgres();
  return next is((a ->> 'bank_changed') || ':' || (select bank_first_entry::text from public.supplier_bank where supplier_id = s), 'true:false',
                 'sid_03b: entered again after clearing: a change, not a first entry');
  -- an existing supplier given bank data later: a first entry, then a change of it a change
  s2 := (tests.sup_up(r, 'acc_u', '{"name":"مورد بلا بنك بعد"}'::jsonb) ->> 'id')::uuid;
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s2, 'iban', 'GB82WEST12345698765432'));
  perform tests.as_postgres();
  return next is((select bank_first_entry from public.supplier_bank where supplier_id = s2), true, 'sid_03b: a first IBAN on an existing supplier is a first entry');
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s2, 'bank_name', 'Barclays'));
  perform tests.as_postgres();
  return next is((select bank_first_entry from public.supplier_bank where supplier_id = s2), false, 'sid_03b: ... and adding the bank''s name to it is a change');
  -- no writer sets the flag: an update that changes no bank value keeps it; an insert is always a first entry
  update public.supplier_bank set bank_first_entry = true where supplier_id = s2;
  return next is((select bank_first_entry from public.supplier_bank where supplier_id = s2), false, 'sid_03b: the flag cannot be set back by a write');
  s3 := (tests.sup_up(r, 'acc_u', '{"name":"مورد إدخال مباشر"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  insert into public.supplier_bank (company_id, supplier_id, bank_account_no, bank_first_entry) values (c, s3, '5550001', false);
  return next is((select bank_first_entry from public.supplier_bank where supplier_id = s3), true, 'sid_03b: an insert is a first entry whatever the writer sends');
  -- the import enters bank data of a new supplier: a first entry too
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  perform public.import_suppliers_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(
            jsonb_build_object('name', 'مورد مستورد ببنك', 'bank_account_no', '4440009'))));
  perform tests.as_postgres();
  return next is((select b.bank_first_entry from public.supplier_bank b join public.suppliers x on x.id = b.supplier_id
                   where x.company_id = c and x.name = 'مورد مستورد ببنك'), true, 'sid_03b: the import''s bank data of a new supplier is a first entry');
end $$;

-- ------------------------------------------------------------------ sid_04 audit
create or replace function tests.test_sid_04_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid04@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; b uuid;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد التدقيق","tax_number":"111","bank_account_no":"1000001"}'::jsonb) ->> 'id')::uuid;
  perform tests.sup_up(r, 'user', jsonb_build_object('id', s, 'bank_account_no', '2000002', 'iban', 'SD2129010501234001', 'tax_number', '222'));
  perform tests.as_postgres();
  return next is((select string_agg(action, ',' order by id) from audit.log where company_id = c and table_name = 'supplier_bank'), 'insert,update',
                 'sid_04: the bank row''s insert and update are audited');
  return next is((select (old_data ->> 'bank_account_no') || '>' || (new_data ->> 'bank_account_no') || ':' || coalesce(old_data ->> 'iban', 'null') || '>'
                         || (new_data ->> 'iban') || ':' || (new_data ->> 'supplier_id' = s::text) || ':' || (user_id = tests.tr_k(r, 'user'))
                    from audit.log where company_id = c and table_name = 'supplier_bank' and action = 'update'),
                 '1000001>2000002:null>SD2129010501234001:true:true', 'sid_04: the update carries the old and the new values, the supplier and who');
  return next is((select (old_data ->> 'tax_number') || '>' || (new_data ->> 'tax_number') from audit.log
                   where company_id = c and table_name = 'suppliers' and action = 'update' and record_id = s),
                 '111>222', 'sid_04: the suppliers row audit carries the old and new tax number');
  -- audit_log_list: the owner and the accountant (audit.view + both purchases rights) list the bank rows
  return next is(tests.sid_audit(r, 'user', 'supplier_bank') || '/' || tests.sid_audit(r, 'acc_u', 'supplier_bank'), '2/2',
                 'sid_04: the owner and the accountant list the bank rows');
  -- a branch manager given audit.view (no purchases.suppliers.manage, no purchases.payment.post): no bank row, the supplier rows still
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'audit.view', true);
  perform tests.audit_apart(c);   -- the supplier was added by a call of its own, not in one call with the fixture's documents
  return next is(tests.sid_audit(r, 'mgr_u', 'supplier_bank'), 0, 'sid_04: audit.view without a bank right lists no bank row');
  b := (select id from public.supplier_bank where supplier_id = s);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from jsonb_array_elements(public.audit_log_list(c, jsonb_build_object('limit', 200)) -> 'items') x
                   where x ->> 'table_name' = 'supplier_bank'), 0, 'sid_04: ... nor in the whole log');
  return next is((select count(*)::int from jsonb_array_elements(public.audit_log_list(c, jsonb_build_object('record_id', b)) -> 'items') x), 0,
                 'sid_04: ... nor by the row''s id');
  perform tests.as_postgres();
  return next ok(tests.sid_audit(r, 'mgr_u', 'suppliers') >= 2, 'sid_04: ... and still lists the supplier rows');
  -- given purchases.payment.post, he lists them
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.payment.post', true);
  return next is(tests.sid_audit(r, 'mgr_u', 'supplier_bank'), 2, 'sid_04: with purchases.payment.post the bank rows are listed');
  -- the accountant whose two purchases rights are withdrawn lists none
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (c, 'accountant', 'purchases.suppliers.manage', false), (c, 'accountant', 'purchases.payment.post', false);
  return next is(tests.sid_audit(r, 'acc_u', 'supplier_bank'), 0, 'sid_04: the accountant without both rights lists no bank row');
end $$;

-- ------------------------------------------------------------------ sid_05 duplicates
create or replace function tests.test_sid_05_duplicates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid05@x.test'); c uuid := tests.tr_k(r, 'company');
  o jsonb := tests.acc_new_company('sid05o@x.test'); a jsonb; b jsonb; s1 uuid; s2 uuid; e jsonb;
begin
  a := tests.sup_up(r, 'acc_u', '{"name":"المورد الأول","tax_number":"300-123-456","commercial_registration":"CR 77"}'::jsonb);
  s1 := (a ->> 'id')::uuid;
  return next is(a -> 'warnings', '[]'::jsonb, 'sid_05: the first holder: no warning');
  perform tests.as_postgres();
  return next is((select tax_number || '|' || commercial_registration from public.suppliers where id = s1), '300-123-456|CR 77',
                 'sid_05: (an ASCII number is stored as typed)');
  -- the same numbers written differently (blanks, dashes, Arabic digits, case) are the same number: saved, with a warning
  b := tests.sup_up(r, 'acc_u', '{"name":"المورد الثاني","tax_number":"٣٠٠ ١٢٣ ٤٥٦","commercial_registration":"cr-77"}'::jsonb);
  s2 := (b ->> 'id')::uuid;
  return next ok(s2 is not null, 'sid_05: a supplier with a tax number already used is saved (not refused)');
  perform tests.as_postgres();
  return next is((select tax_number from public.suppliers where id = s2), '300 123 456',
                 'sid_05: ... its Arabic-Indic digits stored as ASCII, its separators kept (wave-2 fix: as a customer''s)');
  return next is(b -> 'warnings', jsonb_build_array(
                   jsonb_build_object('code', 'TAX_NUMBER_IN_USE', 'field', 'tax_number', 'party_id', s1, 'party_code', 'S00001', 'party_name', 'المورد الأول',
                                      'count', 1),
                   jsonb_build_object('code', 'COMMERCIAL_REGISTRATION_IN_USE', 'field', 'commercial_registration', 'party_id', s1,
                                      'party_code', 'S00001', 'party_name', 'المورد الأول', 'count', 1)),
                 'sid_05: ... with a warning per number naming the other supplier {code, field, party_id, party_code, party_name, count} (the customers'' shape)');
  -- an update sending the number warns too (naming the other one); an update not sending it does not
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s1, 'tax_number', '300-123-456'));
  return next is(a -> 'warnings' -> 0 ->> 'party_id', s2::text, 'sid_05: the first one, saved with its number, is warned of the second');
  a := tests.sup_up(r, 'acc_u', jsonb_build_object('id', s1, 'name', 'المورد الأول المعدل'));
  return next is(a -> 'warnings', '[]'::jsonb, 'sid_05: a save that does not send the numbers warns of nothing');
  -- a stopped supplier counts (a duplicate is still worth a look)
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  perform public.supplier_deactivate(c, s1);
  perform public.supplier_deactivate(c, s2);
  b := tests.sup_up(r, 'acc_u', '{"name":"المورد الثالث","tax_number":"300123456"}'::jsonb);
  return next is((b -> 'warnings' -> 0 ->> 'code') || ':' || (b -> 'warnings' -> 0 ->> 'party_code'), 'TAX_NUMBER_IN_USE:S00001',
                 'sid_05: stopped suppliers count; the other supplier named is the first by code');
  return next is(b -> 'warnings' -> 0 ->> 'count', '2', 'sid_05: ... and every holder is counted');
  -- another company's supplier with the same number: no warning (nothing of another company is compared)
  perform tests.as_user((o ->> 'user')::uuid);
  a := public.supplier_upsert((o ->> 'company')::uuid, '{"name":"مورد شركة أخرى","tax_number":"300-123-456"}'::jsonb);
  return next is(a -> 'warnings', '[]'::jsonb, 'sid_05: the same number in another company: no warning');
  -- a separator-only number has no key: never compared
  a := tests.sup_up(r, 'acc_u', '{"name":"مورد ٤","tax_number":"--"}'::jsonb);
  b := tests.sup_up(r, 'acc_u', '{"name":"مورد ٥","tax_number":"- -"}'::jsonb);
  return next is(b -> 'warnings', '[]'::jsonb, 'sid_05: a number of separators only is not compared');
  -- the invisible direction marks LRM, RLM and ALM inside a pasted number do not hide it (kept as typed, left out of the key)
  b := tests.sup_up(r, 'acc_u', jsonb_build_object('name', 'مورد بعلامات الاتجاه', 'tax_number', '300' || chr(8206) || '-123' || chr(8207) || '-4' || chr(1564) || '56'));
  return next is((b -> 'warnings' -> 0 ->> 'code') || ':' || (b -> 'warnings' -> 0 ->> 'party_code'), 'TAX_NUMBER_IN_USE:S00001',
                 'sid_05: a number with LRM / RLM / ALM inside is the same number (warned)');
  perform tests.as_postgres();
  return next is((select tax_number from public.suppliers where id = (b ->> 'id')::uuid), '300' || chr(8206) || '-123' || chr(8207) || '-4' || chr(1564) || '56',
                 'sid_05: ... and is stored as typed');
  -- wave-2 fix: ANY invisible mark inside does not hide it either (the key keeps only ASCII letters and digits): ZWSP, ZWNJ, ZWJ, WORD
  -- JOINER, BOM, the soft hyphen; Persian digits too
  b := tests.sup_up(r, 'acc_u', jsonb_build_object('name', 'مورد بعلامات خفية', 'tax_number',
         '۳' || chr(8203) || '0' || chr(8204) || '0' || chr(8205) || '1' || chr(8288) || '2' || chr(65279) || '3' || chr(173) || '456'));
  return next is((b -> 'warnings' -> 0 ->> 'code') || ':' || (b -> 'warnings' -> 0 ->> 'party_code'), 'TAX_NUMBER_IN_USE:S00001',
                 'sid_05: a number with ZWSP / ZWNJ / ZWJ / WORD JOINER / BOM / soft hyphen inside and Persian digits is the same number (warned)');
  perform tests.as_postgres();
  return next is(private.supplier_ident_key('٣٠٠' || chr(8203) || '-a/b_c.' || chr(173) || 'ض'), '300ABC',
                 'sid_05: the key: ASCII digits, Latin letters upper case, nothing else');
  -- suppliers are company-wide: a branch-limited supplier manager reads every supplier, so a warning tells him nothing new
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.suppliers.manage', true);
  return next is(tests.sup_count(r, 'bm_u', 'suppliers'), (select count(*)::int from public.suppliers where company_id = c),
                 'sid_05: a manager of branch B only reads every supplier of the company (no branch on a supplier)');
  b := tests.sup_up(r, 'bm_u', '{"name":"مورد الفرع","commercial_registration":"CR77"}'::jsonb);
  return next is(b -> 'warnings' -> 0 ->> 'code', 'COMMERCIAL_REGISTRATION_IN_USE', 'sid_05: ... and is warned like anyone else');
end $$;

-- ------------------------------------------------------------------ sid_06 who reads and writes the bank data
create or replace function tests.test_sid_06_bank_read_access()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid06@x.test'); c uuid := tests.tr_k(r, 'company');
  o jsonb := tests.acc_new_company('sid06o@x.test'); s uuid;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد سري","tax_number":"999","bank_account_no":"5550001","iban":"SD2129010501234001"}'::jsonb) ->> 'id')::uuid;
  return next is(tests.sup_count(r, 'user', 'supplier_bank'), 1, 'sid_06: the owner reads the bank row');
  return next is(tests.sup_count(r, 'acc_u', 'supplier_bank'), 1, 'sid_06: the accountant (suppliers manager and payer) reads it');
  return next is(tests.sup_count(r, 'bm_u', 'suppliers'), 1, 'sid_06: a branch manager (purchases.invoice.post) reads the supplier');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select tax_number from public.suppliers where id = s), '999', 'sid_06: ... with its tax number (printed on documents)');
  return next is(tests.sup_count(r, 'bm_u', 'supplier_bank'), 0, 'sid_06: ... but not the bank data');
  return next is(tests.sup_count(r, 'mgr_u', 'supplier_bank'), 0, 'sid_06: an all-branch branch manager neither');
  return next is(tests.sup_count(r, 'cash_u', 'supplier_bank'), 0, 'sid_06: a cashier reads none');
  return next is(tests.sup_count(r, 'km_u', 'supplier_bank'), 0, 'sid_06: a storekeeper reads none');
  -- the owner of another company reads none
  perform tests.as_user((o ->> 'user')::uuid);
  return next is((select count(*)::int from public.supplier_bank where supplier_id = s), 0, 'sid_06: another company''s owner reads none');
  -- a payer (purchases.payment.post by override) reads it; a suppliers manager (by override) reads it
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.payment.post', true);
  return next is(tests.sup_count(r, 'bm_u', 'supplier_bank'), 1, 'sid_06: given purchases.payment.post, the branch manager reads it');
  delete from public.company_role_overrides where company_id = c and role_code = 'branch_manager';
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.suppliers.manage', true);
  return next is(tests.sup_count(r, 'bm_u', 'supplier_bank'), 1, 'sid_06: given purchases.suppliers.manage, he reads it');
  -- the accountant with both rights withdrawn reads none
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  values (c, 'accountant', 'purchases.suppliers.manage', false), (c, 'accountant', 'purchases.payment.post', false);
  return next is(tests.sup_count(r, 'acc_u', 'supplier_bank'), 0, 'sid_06: the accountant without either right reads none');
  -- no direct write
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format($q$update public.supplier_bank set iban = null where supplier_id = %L$q$, s), '42501', null,
                        'sid_06: no member writes the table directly (the owner neither)');
  return next throws_ok(format($q$insert into public.supplier_bank (company_id, supplier_id) values (%L, %L)$q$, c, s), '42501', null,
                        'sid_06: ... nor inserts');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ sid_07 the import
create or replace function tests.test_sid_07_import()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sid07@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; a jsonb; s0 uuid; s uuid; e jsonb;
begin
  s0 := (tests.sup_up(r, 'acc_u', '{"name":"مورد قائم","tax_number":"TX-1","commercial_registration":"CR-9"}'::jsonb) ->> 'id')::uuid;
  -- an old file: as before
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  v := public.import_suppliers_validate(c, '[{"name":"مورد ملف قديم","phone":"0912000400"}]'::jsonb);
  return next is((v ->> 'valid') || ':' || (v -> 'warnings') || ':' || ((v -> 'preview' -> 0) - 'row'),
                 'true:[]:{"name": "مورد ملف قديم", "notes": null, "phone": "0912000400", "address": null, "currency": "SDG", "opening_balance": null, "opening_branch_id": null, "payment_terms_days": null}',
                 'sid_07: a file without the new columns validates exactly as before (the same preview, warnings [])');
  -- the new columns: cleaned as supplier_upsert cleans them; the duplicate numbers are warnings (existing supplier; an earlier row)
  v := public.import_suppliers_validate(c, jsonb_build_array(
         jsonb_build_object('name', 'مورد أ', 'tax_number', ' tx 1 ', 'contact_name', 'سامي', 'email', 'a@example.org', 'bank_name', 'بنك النيل',
                            'bank_account_no', '٩٨٧٦', 'iban', 'gb82 west 1234 5698 7654 32'),
         jsonb_build_object('name', 'مورد ب', 'commercial_registration', 'CR 5'),
         jsonb_build_object('name', 'مورد ج', 'commercial_registration', 'cr5')));
  return next is((v ->> 'valid') || ':' || (v -> 'errors'), 'true:[]', 'sid_07: a file with the new columns is valid');
  return next is((v -> 'preview' -> 0) - 'row' - 'phone' - 'address' - 'currency' - 'payment_terms_days' - 'notes' - 'opening_balance' - 'opening_branch_id',
                 '{"name":"مورد أ","tax_number":"tx 1","contact_name":"سامي","email":"a@example.org","bank_name":"بنك النيل","bank_account_no":"9876","iban":"GB82WEST12345698765432"}'::jsonb,
                 'sid_07: the preview carries the cleaned values of the columns the row has');
  return next is(v -> 'warnings', jsonb_build_array(
                   jsonb_build_object('code', 'TAX_NUMBER_IN_USE', 'row', 1, 'field', 'tax_number', 'party_id', s0, 'party_code', 'S00001', 'party_name', 'مورد قائم',
                                      'count', 1),
                   jsonb_build_object('code', 'COMMERCIAL_REGISTRATION_IN_USE', 'row', 3, 'field', 'commercial_registration', 'first_row', 2)),
                 'sid_07: warnings: a number held by a supplier (named), a number of an earlier row (its row)');
  -- wave-2 fix: the numbers' Arabic-Indic and Persian digits are made ASCII in the preview, as supplier_upsert stores them
  v := public.import_suppliers_validate(c, '[{"name":"مورد أرقام","tax_number":"٧٧٧-١٢","commercial_registration":"CR ۸۸"}]'::jsonb);
  return next is((v -> 'preview' -> 0 ->> 'tax_number') || '|' || (v -> 'preview' -> 0 ->> 'commercial_registration'), '777-12|CR 88',
                 'sid_07: the preview carries the numbers with ASCII digits');
  -- the rules: an invalid value is the row's error
  v := public.import_suppliers_validate(c, '[{"name":"مورد خطأ","iban":"SD2129010501234002","email":"x","bank_account_no":"12#3"}]'::jsonb);
  return next is((v ->> 'valid') || ':' || (select string_agg((x ->> 'row') || '/' || (x ->> 'field') || '/' || (x ->> 'code'), ' ' order by x ->> 'field')
                                           from jsonb_array_elements(v -> 'errors') x),
                 'false:1/bank_account_no/invalid 1/email/invalid 1/iban/checksum', 'sid_07: a wrong value is its row''s error');
  -- apply: suppliers with their data, the bank stamped by the importer, the warnings returned and stored, no bank value in the job
  a := public.import_suppliers_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(
         jsonb_build_object('name', 'مورد مستورد', 'tax_number', 'TX1', 'bank_name', 'بنك أمدرمان', 'bank_account_no', '4440001', 'iban', 'SD2129010501234001'),
         jsonb_build_object('name', 'مورد مستورد ٢', 'tax_number', 'tx-1', 'commercial_registration', 'CR ٥٥'))));
  perform tests.as_postgres();
  return next is((select commercial_registration from public.suppliers where company_id = c and name = 'مورد مستورد ٢'), 'CR 55',
                 'sid_07: apply stores the numbers with ASCII digits');
  s := (select id from public.suppliers where company_id = c and name = 'مورد مستورد');
  return next is((a ->> 'suppliers') || ':' || (select tax_number from public.suppliers where id = s) || ':' || tests.sid_bank(s),
                 '2:TX1:بنك أمدرمان|4440001|SD2129010501234001', 'sid_07: apply writes the legal and bank data');
  return next is((select (bank_changed_at = now())::text || ':' || (bank_changed_by = tests.tr_k(r, 'acc_u'))::text from public.supplier_bank where supplier_id = s),
                 'true:true', 'sid_07: ... the bank stamped by the importer (the same rule)');
  return next is((select string_agg((w ->> 'row') || '/' || (w ->> 'code') || '/' || (w ->> 'party_code') || '/' || (w ->> 'count'), ' '
                           order by (w ->> 'row')::int, w ->> 'party_code')
                    from jsonb_array_elements(a -> 'warnings') w),
                 '1/TAX_NUMBER_IN_USE/S00001/1 2/TAX_NUMBER_IN_USE/S00001/2', 'sid_07: apply returns the duplicate warnings with their rows');
  return next is((select (result -> 'warnings') = (a -> 'warnings') from public.import_jobs where id = (a ->> 'id')::uuid), true,
                 'sid_07: ... the job keeps them (a replay answers the same)');
  return next ok((select position('4440001' in result::text) = 0 and position('SD2129' in result::text) = 0 from public.import_jobs
                   where id = (a ->> 'id')::uuid), 'sid_07: no bank value is stored in the job');
  -- the import needs purchases.suppliers.manage (a payer may not import bank data)
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.payment.post', true);
  e := tests.sup_err(r, 'bm_u', format($q$select public.import_suppliers_validate(%L, '[{"name":"x","iban":"SD2129010501234001"}]')$q$, c));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.suppliers.manage',
                 'sid_07: a payer cannot import suppliers');
end $$;
