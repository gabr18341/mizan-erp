-- T013 PR 4a: the import invoice (its flag and three fields, and what an old page or another RPC may not do to it) and the accounts of import expenses.
--   imp_01 set, read, taken off      imp_02 every refusal of purchase_import_set, nothing written      imp_03 roles and branches      imp_04 what an old page may do to an import
--   imp_05 the accounts of a new company, both charts      imp_06 existing companies: 512 free, taken, all eight taken      imp_07 the guard on an import account
--   imp_08 import_account_set      imp_09 an account made by hand is none
create or replace function tests.imp_set(r jsonb, p_inv uuid, p_import jsonb, p_user text default 'user')
returns jsonb language sql as $$ select tests.dst_call(r, p_user, format('select public.purchase_import_set(%L, %L, %L::jsonb)', r ->> 'company', p_inv, p_import)) $$;
create or replace function tests.imp_is(p_inv uuid) returns text language sql stable as $$ select concat_ws(' ', is_import, coalesce(incoterm, '-'), coalesce(bill_of_lading, '-'), coalesce(customs_declaration_no, '-')) from public.purchase_invoices where id = p_inv $$;
-- a dollar purchase received later: a draft
create or replace function tests.imp_draft(r jsonb, p_lines jsonb default null, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
declare v uuid;
begin
  v := (tests.pin_save(r, 'user', tests.pin_pl(r, 's2', coalesce(p_lines, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 4))), '{"receipt_mode": "later"}'::jsonb || p_extra)) ->> 'id')::uuid;
  perform tests.as_postgres(); return v;
end $$;

create or replace function tests.test_imp_01_set()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('imp01@x.test'); v uuid := tests.imp_draft(r); u timestamptz; e text;
begin
  return next is(tests.imp_is(v), 'f - - -', 'a purchase is no import until he says so');
  return next is(tests.imp_set(r, v, '{"is_import": true, "incoterm": "FOB", "bill_of_lading": "  BL 7 "}'), null, 'on a draft');
  return next is(tests.imp_is(v), 't FOB BL 7 -', 'kept, without the spaces around');
  perform tests.pin_post(r, 'user', v); perform tests.as_postgres();
  select updated_at into u from public.purchase_invoices where id = v;
  e := (select md5(string_agg(x::text, ',' order by x::text)) from public.journal_lines x where company_id = tests.tr_k(r, 'company'));
  return next is(tests.imp_set(r, v, '{"is_import": true, "incoterm": "CIF", "bill_of_lading": "BL 7", "customs_declaration_no": "ش-11"}'), null, 'after the post: the customs number is known only then');
  return next is(tests.imp_set(r, v, '{"is_import": true, "incoterm": "CIF", "bill_of_lading": "BL 7", "customs_declaration_no": "ش-11"}'), null, 'the same again');
  return next is(tests.imp_is(v), 't CIF BL 7 ش-11', 'the whole of it is replaced');
  return next is((select md5(string_agg(x::text, ',' order by x::text)) from public.journal_lines x where company_id = tests.tr_k(r, 'company')), e, 'the books do not know it');
  return next ok((select updated_at from public.purchase_invoices where id = v) >= u, 'the invoice was touched: a draft form open elsewhere is refused as changed');
  return next is(tests.imp_set(r, v, '{"is_import": false}'), null, 'taken off');
  return next is(tests.imp_is(v), 'f - - -', '... with its three fields');
end $$;

create or replace function tests.test_imp_02_refusals()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('imp02@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); usd uuid := tests.imp_draft(r); now_ uuid; sdg uuid; taxed uuid; extra uuid; gone uuid; f text; t uuid; q record;
begin
  t := tests.dst_tax(r);
  now_ := (tests.pin_save(r, 'user', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(x, 1, 4)))) ->> 'id')::uuid; perform tests.as_postgres();
  sdg := (tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 4)), '{"receipt_mode": "later"}')) ->> 'id')::uuid; perform tests.as_postgres();
  taxed := tests.imp_draft(r, jsonb_build_array(tests.pin_l(x, 1, 4, jsonb_build_object('tax_id', t))));
  extra := tests.imp_draft(r, null, '{"extra_costs": [{"amount": 180, "paid_by": "supplier"}]}');
  gone := tests.imp_draft(r); perform tests.pin_post(r, 'user', gone); perform tests.pin_cancel(r, 'user', gone);
  f := tests.dst_print(r);
  for q in select * from (values
      (usd, null::jsonb, 'import/invalid'), (usd, '[]', 'import/invalid'), (usd, '{}', 'is_import/invalid'), (usd, '{"is_import": "true"}', 'is_import/invalid'), (usd, '{"is_import": true, "port": 1}', 'port/unknown'),
      (usd, '{"is_import": true, "incoterm": "DDP"}', 'incoterm/invalid'), (usd, '{"is_import": true, "incoterm": 7}', 'incoterm/invalid'), (usd, '{"is_import": true, "bill_of_lading": 7}', 'bill_of_lading/invalid'),
      (usd, jsonb_build_object('is_import', true, 'bill_of_lading', repeat('س', 61), 'customs_declaration_no', repeat('1', 61)), 'bill_of_lading/invalid customs_declaration_no/invalid'),
      (usd, '{"is_import": false, "incoterm": "FOB"}', 'incoterm/invalid'),
      (now_, '{"is_import": true}', 'receipt_mode/import_is_later'), (sdg, '{"is_import": true}', 'supplier_id/import_usd_only'), (taxed, '{"is_import": true}', 'tax_id/import_no_tax'), (extra, '{"is_import": true}', 'extra_costs/import_expenses_after')) z(inv, imp, want) loop
    return next is(tests.lat_errs(tests.imp_set(r, q.inv, q.imp)), 'VALIDATION_FAILED ' || q.want, q.want || ' ' || coalesce(left(q.imp::text, 60), 'null'));
  end loop;
  return next is(tests.imp_set(r, gone, '{"is_import": true}'), '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "cancelled"}}'::jsonb, 'a cancelled one');
  return next is(tests.imp_set(r, gen_random_uuid(), '{"is_import": true}') ->> 'code', 'NOT_FOUND', 'none');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

create or replace function tests.test_imp_03_who()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('imp03@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid := tests.imp_draft(r); b uuid; o jsonb := tests.dst_co('imp03b@x.test'); f text;
begin
  b := tests.create_user('bacc.imp03@x.test'); perform tests.add_member(c, b, 'accountant', array['B']); r := r || jsonb_build_object('bacc', b);
  f := tests.dst_print(r);
  return next is(tests.imp_set(r, v, '{"is_import": true}', 'km_u') ->> 'code', 'INSUFFICIENT_PERMISSION', 'the storekeeper');
  return next is(tests.imp_set(r, v, '{"is_import": true}', 'bacc') ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the accountant of another branch');
  return next is(tests.dst_print(r), f, 'nothing written');
  return next is(tests.imp_set(o, v, '{"is_import": true}') ->> 'code', 'NOT_FOUND', 'another company''s owner, in his own');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false); f := tests.dst_print(r);
  return next is(tests.imp_set(r, v, '{"is_import": true}', 'mgr_u') ->> 'code', 'INSUFFICIENT_PERMISSION', 'who may post purchases and not see costs');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

create or replace function tests.test_imp_04_an_old_page()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('imp04@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid := tests.imp_draft(r); t uuid; f text; pl jsonb; q record;
begin
  t := tests.dst_tax(r);
  perform tests.imp_set(r, v, '{"is_import": true, "incoterm": "FOB"}');
  pl := tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(x, 10, 4)), '{"receipt_mode": "later"}'::jsonb) || jsonb_build_object('id', v);
  perform tests.pin_save(r, 'user', pl || jsonb_build_object('notes', 'عُدّلت')); perform tests.as_postgres();
  return next is(tests.imp_is(v), 't FOB - -', 'saved again by a page that does not know the import: it stays one');
  f := tests.dst_print(r);
  for q in select * from (values ('import_is_later', '{"receipt_mode": "immediate"}'::jsonb), ('import_usd_only', jsonb_build_object('supplier_id', r -> 's1')),
      ('import_no_tax', jsonb_build_object('lines', jsonb_build_array(tests.pin_l(x, 10, 4, jsonb_build_object('tax_id', t))))), ('import_expenses_after', '{"extra_costs": [{"amount": 180, "paid_by": "supplier"}]}')) z(why, ch) loop
    return next is(tests.dst_call(r, 'user', format('select public.purchase_invoice_save_draft(%L, %L::jsonb)', r ->> 'company', pl || q.ch)), jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', q.why)))), 'an old page: ' || q.why);
  end loop;
  return next is(tests.dst_print(r), f, 'nothing written');
  -- a price credit with a tax, by any way in (the lines of an import have none, so the RPC asks for none)
  perform tests.pin_post(r, 'user', v); perform tests.as_postgres();
  perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 2));
  return next is((select count(*)::int from public.purchase_returns where original_invoice_id = v), 1, 'a credit without a tax is written');
  return next is(tests.inv_err(format('insert into public.purchase_returns select (jsonb_populate_record(null::public.purchase_returns, to_jsonb(x) || jsonb_build_object(''id'', gen_random_uuid(), ''number'', ''X'', ''request_id'', gen_random_uuid(), ''tax_total'', 1))).* from public.purchase_returns x where original_invoice_id = %L', v)) #>> '{detail,errors,0,reason}', 'import_no_tax', 'one with a tax is not');
end $$;

-- «code basis» of the ten, and the group
create or replace function tests.imp_ten(p_c uuid, p_group text) returns text language sql stable as $$
  select string_agg(a.code || ' ' || coalesce(a.import_basis, '-') || case when a.is_cost_sensitive then '' else '!' end, ', ' order by a.code) from public.accounts a join public.accounts g on g.id = a.parent_id where a.company_id = p_c and g.code = p_group $$;
create or replace function tests.test_imp_05_new_companies()
returns setof text language plpgsql as $$
declare a record; c uuid; want text := '5120 value, 5121 value, 5122 quantity, 5123 value, 5124 value, 5125 quantity, 5126 quantity, 5127 quantity, 5128 value, 5129 value';
begin
  perform tests.as_postgres();
  return next is((select string_agg(distinct q.s, '|') from (select string_agg(code || ' ' || import_basis, ', ' order by code) as s from private.coa_templates where parent_code = '512' group by activity_type) q), want, 'both template charts: the ten codes and their methods');
  return next is((select count(*)::int from private.coa_templates where import_basis is not null), 20, '... and no other row has one');
  for a in select * from (values ('supermarket'), ('wholesale'), ('other')) z(act) loop
    perform tests.set_claims(tests.create_user('imp05.' || a.act || '@x.test'));
    c := (public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة', 'branch_name', 'الرئيسي', 'activity_type', a.act)) ->> 'company_id')::uuid; perform tests.as_postgres();
    return next is(tests.imp_ten(c, '512'), want, a.act || ': the ten, cost-sensitive, with their methods');
    return next is((select count(*)::int from audit.log where company_id = c and table_name = 'accounts' and action = 'update'), 0, '... inserted whole: no update in the log');
    return next is((select g.code || ' ' || g.is_group || ' ' || p.code from public.accounts g join public.accounts p on p.id = g.parent_id where g.company_id = c and g.code = '512'), '512 true 51', '... under 512, under 51');
  end loop;
end $$;

-- the text of the migration's seeding of existing companies (scripts/__tests__/t13-bodies.test.mjs keeps the two identical)
create or replace function tests.imp_seed() returns void language plpgsql as $f$
begin
-- ==== BEGIN BACKFILL T13-512 ====
do $$
declare
  r record;
  v_group text;
  v_id uuid;
begin
  for r in select g.company_id, g.id from public.accounts g where g.code = '51' and g.is_group
              and not exists (select 1 from public.accounts a where a.company_id = g.company_id and a.import_basis is not null) order by g.company_id loop
    select min(c.code) into v_group from generate_series(512, 519) n cross join lateral (select n::text as code) c
     where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code like c.code || '%');
    if v_group is null then
      raise exception 'T13: company % has no free group from 512 to 519 for the import expenses', r.company_id;
    end if;
    insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance)
    select r.company_id, r.id, v_group, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance from private.coa_templates t where t.activity_type = 'supermarket' and t.code = '512' returning id into v_id;
    insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, is_cost_sensitive, import_basis)
    select r.company_id, v_id, v_group || right(t.code, 1), t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.is_cost_sensitive, t.import_basis
      from private.coa_templates t where t.activity_type = 'supermarket' and t.parent_code = '512' order by t.code;
  end loop;
end $$;
-- ==== END BACKFILL T13-512 ====
end $f$;
create or replace function tests.test_imp_06_existing_companies()
returns setof text language plpgsql as $$
declare r jsonb := tests.acc_new_company('imp06a@x.test'); b jsonb := tests.acc_new_company('imp06b@x.test'); z jsonb := tests.acc_new_company('imp06z@x.test'); q jsonb; i int; v uuid; n int; f text; e text;
begin
  perform tests.as_postgres();
  foreach q in array array[r, b, z] loop
    delete from public.accounts a using public.accounts g where g.id = a.parent_id and g.code = '512' and a.company_id = tests.tr_k(q, 'company'); delete from public.accounts where code = '512' and company_id = tests.tr_k(q, 'company');
  end loop;
  -- b: a group 512 of its own with 5123; z: every one of 512 .. 519
  insert into public.accounts (company_id, parent_id, code, name_ar, type, is_group, normal_balance) select tests.tr_k(b, 'company'), id, '512', 'مصاريفي', 'expense', true, 'debit' from public.accounts where company_id = tests.tr_k(b, 'company') and code = '51' returning id into v;
  insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (tests.tr_k(b, 'company'), v, '5123', 'تخليص', 'expense', 'debit');
  f := (select md5(string_agg(x::text, ',' order by x.id)) from public.accounts x where company_id = tests.tr_k(b, 'company')); select count(*) into n from audit.log where table_name = 'accounts' and action = 'update';
  perform tests.imp_seed();
  return next is(tests.imp_ten(tests.tr_k(r, 'company'), '512'), '5120 value, 5121 value, 5122 quantity, 5123 value, 5124 value, 5125 quantity, 5126 quantity, 5127 quantity, 5128 value, 5129 value', '512 free: the ten under it');
  return next is(tests.imp_ten(tests.tr_k(b, 'company'), '513'), '5130 value, 5131 value, 5132 quantity, 5133 value, 5134 value, 5135 quantity, 5136 quantity, 5137 quantity, 5138 value, 5139 value', '512 his own: under 513');
  return next is((select md5(string_agg(x::text, ',' order by x.id)) from public.accounts x where company_id = tests.tr_k(b, 'company') and code not like '513%'), f, '... and nothing of his own is touched');
  perform tests.imp_seed();
  return next is((select count(*)::int from public.accounts where company_id = tests.tr_k(r, 'company') and import_basis is not null), 10, 'a second run adds nothing');
  return next is((select count(*)::int from audit.log where table_name = 'accounts' and action = 'update'), n, 'inserted, never updated');
  delete from public.accounts a using public.accounts g where g.id = a.parent_id and g.code = '512' and a.company_id = tests.tr_k(z, 'company');
  for i in 2 .. 9 loop insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) select tests.tr_k(z, 'company'), id, '51' || i, 'ح', 'expense', 'debit' from public.accounts where company_id = tests.tr_k(z, 'company') and code = '51' on conflict do nothing; end loop;
  delete from public.accounts where company_id = tests.tr_k(z, 'company') and import_basis is not null;
  e := tests.rcp_msg('select tests.imp_seed()');
  return next ok(e like '%' || (z ->> 'company') || '%', 'all eight taken: it stops and names the company: ' || coalesce(e, 'it went on'));
end $$;

create or replace function tests.test_imp_07_the_guard()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('imp07@x.test'); c text := r ->> 'company'; a uuid := tests.dst_acc(r, '5121'); f text; q record;
begin
  f := tests.dst_print(r);
  for q in select * from (values ('stopped', format('select public.account_deactivate(%L, %L)', c, a)), ('a group', format('select public.account_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', a, 'is_group', true))),
      ('another type', format('select public.account_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', a, 'type', 'asset', 'parent_id', tests.dst_acc(r, '11'), 'code', '119')))) z(what, sql) loop
    return next is(tests.dst_call(r, 'user', q.sql), '{"code": "IN_USE", "detail": {"reason": "system"}}'::jsonb, q.what);
  end loop;
  foreach c in array array['system_key = ''sales''', 'is_control = true', 'currency = ''USD'''] loop
    return next is(tests.inv_err(format('update public.accounts set %s where id = %L', c, a)) -> 'detail' ->> 'reason', 'system', c);
  end loop;
  return next is(tests.lat_errs(tests.dst_call(r, 'user', format('select public.account_mapping_set(%L, ''cogs'', %L)', r ->> 'company', a))), 'VALIDATION_FAILED account_id/cost_account_type', 'no key is mapped to it');
  return next is(tests.lat_errs(tests.dst_call(r, 'user', format('select public.account_mapping_set(%L, ''rounding'', %L)', r ->> 'company', a))), 'VALIDATION_FAILED account_id/cost_account_type', '... whichever');
  return next is(tests.dst_print(r), f, 'nothing written');
  return next is(tests.dst_call(r, 'user', format('select public.account_upsert(%L, %L::jsonb)', r ->> 'company', jsonb_build_object('id', a, 'name_ar', 'جمارك بورتسودان'))), null, 'another name is his');
  return next is((select import_basis || is_cost_sensitive from public.accounts where id = a), 'valuetrue', '... and it stays what it was');
end $$;

create or replace function tests.imp_acc(r jsonb, p_code text, p_name text, p_parent text default '511') returns uuid language plpgsql as $$
declare v uuid; begin perform tests.as_user(tests.tr_k(r, 'user')); v := (public.account_upsert(tests.tr_k(r, 'company'), jsonb_build_object('code', p_code, 'name_ar', p_name, 'type', 'expense', 'parent_id', tests.dst_acc(r, p_parent))) ->> 'id')::uuid; perform tests.as_postgres(); return v; end $$;
create or replace function tests.imp_as(r jsonb, p_acc uuid, p_basis text, p_user text default 'user') returns jsonb language sql as $$ select tests.dst_call(r, p_user, format('select public.import_account_set(%L, %L, %L)', r ->> 'company', p_acc, p_basis)) $$;
create or replace function tests.test_imp_08_import_account_set()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('imp08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.imp_acc(r, '5119', 'جمارك قديمة'); used uuid := tests.imp_acc(r, '5118', 'شحن قديم'); off uuid := tests.imp_acc(r, '5117', 'موقوف'); mapped uuid := tests.imp_acc(r, '5116', 'مربوط'); q record; f text;
begin
  return next is(tests.imp_as(r, a, 'weight'), null, 'a method: it is an account of import expenses');
  return next is((select import_basis || ' ' || is_cost_sensitive from public.accounts where id = a), 'weight true', '... and hidden from who does not see costs');
  return next is(tests.imp_as(r, a, 'quantity'), null, 'another method');
  return next is(tests.imp_as(r, a, null), null, 'taken out');
  return next is((select coalesce(import_basis, '-') || ' ' || is_cost_sensitive from public.accounts where id = a), '- true', '... its flag stays');
  perform tests.dst_jv(r, '[["5118", 50]]'); perform tests.as_user(tests.tr_k(r, 'user')); perform public.account_deactivate(c, off); perform public.account_mapping_set(c, 'rounding', mapped); perform tests.as_postgres();
  perform tests.dst_jv(r, '[["5122", 50]]');
  f := tests.dst_print(r);
  for q in select * from (values ('basis/invalid', a, 'manual'), ('account_id/has_entries', used, 'value'), ('account_id/has_entries', tests.dst_acc(r, '5122'), null), ('account_id/not_expense', off, 'value'), ('account_id/not_expense', mapped, 'value'),
      ('account_id/not_expense', tests.dst_acc(r, '512'), 'value'), ('account_id/not_expense', tests.dst_acc(r, '1111'), 'value'), ('account_id/not_expense', tests.dst_acc(r, '5111'), 'value'), ('account_id/not_expense', tests.dst_acc(r, '5212'), 'value')) z(want, acc, b) loop
    return next is(tests.lat_errs(tests.imp_as(r, q.acc, q.b)), 'VALIDATION_FAILED ' || q.want, format('%s: %s', q.want, (select code from public.accounts where id = q.acc)));
  end loop;
  return next is(tests.imp_as(r, gen_random_uuid(), 'value') ->> 'code', 'NOT_FOUND', 'none');
  return next is(tests.imp_as(r, a, 'value', 'km_u') ->> 'code', 'INSUFFICIENT_PERMISSION', 'the storekeeper');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'inventory.cost.view', false);
  q := row(null, null, null); r := r || jsonb_build_object('acc_u', tests.create_user('acc.imp08@x.test')); perform tests.add_member(c, tests.tr_k(r, 'acc_u'), 'accountant', null);
  return next is(tests.imp_as(r, a, 'value', 'acc_u') ->> 'code', 'INSUFFICIENT_PERMISSION', 'who keeps the accounts and does not see costs');
  return next is(tests.imp_as(r, tests.dst_acc(r, '5122'), 'value'), null, 'the method of one with entries may change');
  return next is((select import_basis from public.accounts where id = a) is null and (select import_basis from public.accounts where id = tests.dst_acc(r, '5122')) = 'value', true, 'nothing else written');
end $$;

create or replace function tests.test_imp_09_by_hand()
returns setof text language plpgsql as $$
declare r jsonb := tests.acc_new_company('imp09@x.test'); v uuid;
begin
  perform tests.as_postgres();
  r := r || jsonb_build_object('user', r -> 'user');
  delete from public.accounts where company_id = tests.tr_k(r, 'company') and code = '5121';
  v := tests.imp_acc(r, '5121', 'جمارك', '512');
  return next is((select coalesce(import_basis, '-') || ' ' || is_cost_sensitive from public.accounts where id = v), '- false', 'the code and the name of the template, made by hand: no method, no flag');
  return next is(tests.imp_as(r, v, 'value'), null, 'he says so himself');
end $$;
