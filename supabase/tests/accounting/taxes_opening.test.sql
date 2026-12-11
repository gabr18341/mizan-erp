-- T002 Task 6: taxes (tax_upsert, private.compute_tax) and opening balances (opening_balances_validate / _apply).
-- Uses tests.acc_new_company / acc_id / acc_err (accounts.test.sql), tests.jv_* (journals.test.sql) and tests.fp_period
-- (periods.test.sql); all helper functions are created before any test runs.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a row on an account code: p_side 'debit' | 'credit'; p_extra adds branch, currency, exchange_rate, party, memo ...
create or replace function tests.ob_row(p_code text, p_side text, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as
$$ select jsonb_build_object('account_code', p_code, p_side, p_amount) || coalesce(p_extra, '{}'::jsonb) $$;

-- "row:field:code,..." of {errors:[...]}; an error without a row shows "-"
create or replace function tests.ob_errs(p jsonb)
returns text language sql immutable as
$$ select coalesce(string_agg(coalesce(e ->> 'row', '-') || ':' || (e ->> 'field') || ':' || (e ->> 'code'), ','
                              order by coalesce((e ->> 'row')::int, 0), e ->> 'field' collate "C", e ->> 'code' collate "C"), '')
     from jsonb_array_elements(coalesce(p -> 'errors', '[]'::jsonb)) e $$;

create or replace function tests.ob_validate(p_company uuid, p_rows jsonb)
returns jsonb language sql as $$ select public.opening_balances_validate(p_company, p_rows) $$;
create or replace function tests.ob_apply(p_company uuid, p_rows jsonb)
returns jsonb language sql as $$ select public.opening_balances_apply(p_company, p_rows) $$;

create or replace function tests.ob_jan1(p_company uuid)
returns date language sql stable as
$$ select make_date(extract(year from (now() at time zone c.timezone))::int, 1, 1) from public.companies c where c.id = p_company $$;

-- ------------------------------------------------------------------ compute_tax
create or replace function tests.test_taxes_01_compute_tax()
returns setof text language plpgsql as $$
begin
  return next is((select net from private.compute_tax(1150, 15, true)), 1000::numeric, 'inclusive 1150 @15: net 1000');
  return next is((select tax from private.compute_tax(1150, 15, true)), 150::numeric, 'inclusive 1150 @15: tax 150');
  return next is((select net from private.compute_tax(1000, 15, false)), 1000::numeric, 'exclusive 1000 @15: net 1000');
  return next is((select tax from private.compute_tax(1000, 15, false)), 150::numeric, 'exclusive 1000 @15: tax 150');
  -- 100 / 1.17 = 85.4700...: net is rounded, tax is the rest, so net + tax is always the amount (amendment F)
  return next is((select net from private.compute_tax(100, 17, true)), 85.47::numeric, 'inclusive 100 @17: net 85.47');
  return next is((select tax from private.compute_tax(100, 17, true)), 14.53::numeric, 'inclusive 100 @17: tax = 100 - net = 14.53');
  return next is((select net + tax from private.compute_tax(100, 17, true)), 100::numeric, 'inclusive: net + tax = the amount');
  return next is((select net + tax from private.compute_tax(99.99, 15, true)), 99.99::numeric, 'inclusive 99.99 @15: net + tax = the amount');
  return next is((select tax from private.compute_tax(10.01, 15, false)), 1.50::numeric, 'exclusive 10.01 @15: tax 1.5015 -> 1.50 (round_money)');
  return next is((select tax from private.compute_tax(10.03, 15, false)), 1.50::numeric, 'exclusive 10.03 @15: tax 1.5045 -> 1.50');
  return next is((select tax from private.compute_tax(10.10, 15, false)), 1.52::numeric, 'exclusive 10.10 @15: tax 1.515 -> 1.52 (half-up)');
  return next is((select tax from private.compute_tax(500, 0, true)), 0::numeric, 'rate 0 inclusive: no tax');
  return next is((select net from private.compute_tax(500, 0, true)), 500::numeric, 'rate 0 inclusive: net = amount');
  return next is((select count(*)::int from private.compute_tax(1000, 15, false)), 1, 'one row');
  return next throws_ok($q$select * from private.compute_tax(100, 101, false)$q$, 'P0001', 'VALIDATION_FAILED', 'rate above 100');
  return next throws_ok($q$select * from private.compute_tax(100, -1, false)$q$, 'P0001', 'VALIDATION_FAILED', 'negative rate');
  return next throws_ok($q$select * from private.compute_tax(null, 15, false)$q$, 'P0001', 'VALIDATION_FAILED', 'null amount');
  return next throws_ok($q$select * from private.compute_tax(100, 15, null)$q$, 'P0001', 'VALIDATION_FAILED', 'null inclusive flag');
end $$;

-- ------------------------------------------------------------------ taxes table and tax_upsert
create or replace function tests.test_taxes_02_tax_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('tx2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  r2 jsonb := tests.acc_new_company('tx2b@x.test');
  v_acct uuid := tests.create_user('tx2a@x.test'); v_cash uuid := tests.create_user('tx2c@x.test');
  v_id uuid; v_t public.taxes; v_other_acc uuid; v_foreign uuid;
begin
  v_other_acc := tests.acc_id((r2 ->> 'company')::uuid, 'cash');
  perform tests.set_claims(v_owner);
  return next is((select count(*)::int from public.taxes where company_id = v_c), 0, 'no tax rows are seeded');

  v_id := (public.tax_upsert(v_c, '{"name_ar":"ضريبة القيمة المضافة","rate":15,"is_inclusive":true}'::jsonb) ->> 'id')::uuid;
  select * into v_t from public.taxes where id = v_id;
  return next is(v_t.company_id, v_c, 'created in the company');
  return next is(v_t.name_ar, 'ضريبة القيمة المضافة', 'name');
  return next is(v_t.rate, 15::numeric, 'rate');
  return next is(v_t.is_inclusive, true, 'inclusive');
  return next is(v_t.is_active, true, 'active by default');
  return next is(v_t.account_out, null::uuid, 'account_out defaults to null (= the tax_output mapping)');
  return next is(v_t.account_in, null::uuid, 'account_in defaults to null (= the tax_input mapping)');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'taxes' and action = 'insert'), 1, 'the insert is audited');

  perform public.tax_upsert(v_c, jsonb_build_object('id', v_id, 'rate', 17.5, 'account_out', tests.acc_id(v_c, 'tax_output'),
                                                    'account_in', tests.acc_id(v_c, 'tax_input')));
  select * into v_t from public.taxes where id = v_id;
  return next is(v_t.rate, 17.5::numeric, 'update: rate');
  return next is(v_t.name_ar, 'ضريبة القيمة المضافة', 'update: name kept');
  return next is(v_t.is_inclusive, true, 'update: inclusive kept');
  return next is(v_t.account_out, tests.acc_id(v_c, 'tax_output'), 'update: own output account');
  return next is(v_t.account_in, tests.acc_id(v_c, 'tax_input'), 'update: own input account');
  perform public.tax_upsert(v_c, jsonb_build_object('id', v_id, 'account_out', null, 'is_active', false));
  select * into v_t from public.taxes where id = v_id;
  return next is(v_t.account_out, null::uuid, 'update: json null clears the account');
  return next is(v_t.account_in, tests.acc_id(v_c, 'tax_input'), 'update: an absent account key keeps it');
  return next is(v_t.is_active, false, 'update: deactivated');
  return next is((select count(*)::int from public.taxes where company_id = v_c), 1, 'still one row');

  -- validation
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":101}')$q$, v_c)))),
    '-:rate:invalid', 'rate 101');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":-0.5}')$q$, v_c)))),
    '-:rate:invalid', 'negative rate');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":"15"}')$q$, v_c)))),
    '-:rate:invalid', 'rate as a string');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":15.00001}')$q$, v_c)))),
    '-:rate:invalid', 'more than 4 decimals');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, '{"rate":5}')$q$, v_c)))),
    '-:name_ar:invalid', 'name required on create');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, '{"name_ar":"x"}')$q$, v_c)))),
    '-:rate:invalid', 'rate required on create');
  return next lives_ok(format($q$select public.tax_upsert(%L, '{"name_ar":"صفر","rate":0}')$q$, v_c), 'rate 0 is valid');
  return next lives_ok(format($q$select public.tax_upsert(%L, '{"name_ar":"مئة","rate":100}')$q$, v_c), 'rate 100 is valid');
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L,'account_in',%L))$q$, v_c,
      tests.acc_id(v_c, 'tax_output'), tests.acc_id(v_c, 'tax_input')), 'an SDG liability out / SDG asset in is accepted');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L))$q$, v_c, tests.acc_id(v_c, 'cash'))))),
    '-:account_out:not_allowed', 'a cash account is not an output tax account');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_in',%L))$q$, v_c, tests.acc_id(v_c, 'cash'))))),
    '-:account_in:not_allowed', 'a cash-box account is not an input tax account (asset, SDG, but a cash box)');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L,'account_in',%L))$q$, v_c,
      tests.acc_id(v_c, 'tax_input'), tests.acc_id(v_c, 'tax_output'))))),
    '-:account_in:not_allowed,-:account_out:not_allowed', 'type must match: asset as out, liability as in');
  update public.accounts set currency = 'USD' where company_id = v_c and system_key = 'tax_output';
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L))$q$, v_c, tests.acc_id(v_c, 'tax_output'))))),
    '-:account_out:not_allowed', 'a USD account is refused');
  update public.accounts set currency = 'SDG' where company_id = v_c and system_key = 'tax_output';
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L))$q$, v_c,
      (select id from public.accounts where company_id = v_c and code = '213'))))), '-:account_out:group', 'a group account is refused');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_in',%L))$q$, v_c, v_other_acc)))),
    '-:account_in:not_found', 'another company''s account is not_found');
  return next throws_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 5))$q$, v_c, gen_random_uuid()),
    'P0001', 'NOT_FOUND', 'unknown id');
  perform tests.set_claims((r2 ->> 'user')::uuid);
  v_foreign := (public.tax_upsert((r2 ->> 'company')::uuid, '{"name_ar":"أجنبية","rate":1}'::jsonb) ->> 'id')::uuid;
  perform tests.set_claims(v_owner);
  return next throws_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 5))$q$, v_c, v_foreign),
    'P0001', 'NOT_FOUND', 'an id of another company is NOT_FOUND');

  -- permissions: accountant yes, cashier no
  perform tests.add_member(v_c, v_acct, 'accountant');
  perform tests.add_member(v_c, v_cash, 'cashier');
  perform tests.set_claims(v_acct);
  return next lives_ok(format($q$select public.tax_upsert(%L, '{"name_ar":"محاسب","rate":2}')$q$, v_c), 'an accountant manages taxes');
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.tax_upsert(%L, '{"name_ar":"كاشير","rate":2}')$q$, v_c), 'P0001', 'INSUFFICIENT_PERMISSION', 'a cashier cannot');
  -- a cashier still reads taxes (RLS: members)
  perform tests.as_user(v_cash);
  return next ok((select count(*) from public.taxes where company_id = v_c) > 0, 'members read taxes');
  perform tests.as_postgres();
  perform tests.as_user((r2 ->> 'user')::uuid);
  return next is((select count(*)::int from public.taxes where company_id = v_c), 0, 'another company''s member sees none (RLS)');
  perform tests.as_postgres();
  return next ok(has_function_privilege('authenticated', 'public.tax_upsert(uuid, jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.tax_upsert(uuid, jsonb)', 'execute'), 'tax_upsert: authenticated yes, anon no');
end $$;

-- ------------------------------------------------------------------ opening balances: row errors, nothing written
create or replace function tests.test_opening_01_row_errors()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob1@x.test'); v_c uuid := (r ->> 'company')::uuid;
  r2 jsonb := tests.acc_new_company('ob1b@x.test');
  v_rows jsonb; v_res jsonb; v_expected text;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform public.account_deactivate(v_c, (select id from public.accounts where company_id = v_c and code = '5222'));
  v_rows := jsonb_build_array(
    tests.ob_row('1111', 'debit', 1000),                                              -- 1 ok
    tests.ob_row('9999999', 'debit', 5),                                               -- 2 no such account
    tests.ob_row('11', 'debit', 5),                                                    -- 3 group
    tests.ob_row('5222', 'debit', 5),                                                  -- 4 inactive
    tests.ob_row('3213', 'credit', 5),                                                 -- 5 current-year earnings
    tests.ob_row('3214', 'credit', 5),                                                 -- 6 the opening account itself
    jsonb_build_object('account_id', (select id from public.accounts where company_id = (r2 ->> 'company')::uuid and code = '1111'),
                       'debit', 5),                                                    -- 7 another company's account
    tests.ob_row('3111', 'credit', 1000),                                              -- 8 ok
    jsonb_build_object('account_code', '1132', 'debit', 5, 'credit', 5),               -- 9 both sides
    jsonb_build_object('account_code', '1132'),                                        -- 10 no amount
    to_jsonb('x'::text),                                                               -- 11 not an object
    tests.ob_row('1132', 'debit', 5.005),                                              -- 12 3 decimals in SDG
    tests.ob_row('1132', 'debit', -5),                                                 -- 13 negative
    jsonb_build_object('debit', 5),                                                    -- 14 no account
    tests.ob_row('1132', 'debit', 5, '{"party_type":"customer"}'),                     -- 15 party without id
    tests.ob_row('1132', 'debit', 5, '{"party_type":"alien","party_id":"00000000-0000-0000-0000-000000000001"}'));  -- 16 bad party type
  v_expected := '2:account:not_found,3:account:group,4:account:inactive,5:account:not_allowed,6:account:not_allowed,'
                '7:account:not_found,9:amount:both_sides,10:amount:required,11:row:invalid,12:amount:invalid,13:debit:invalid,'
                '14:account:required,15:party:invalid,16:party:invalid';
  v_res := tests.ob_validate(v_c, v_rows);
  return next is(tests.ob_errs(v_res), v_expected, 'validate: an error for the bad rows only, each {row, field, code}');
  return next is(v_res -> 'valid', 'false'::jsonb, 'validate: valid = false');
  return next ok(not exists (select 1 from jsonb_array_elements(v_res -> 'errors') e where (e ->> 'row')::int in (1, 8)),
    'validate: rows 1 and 8 have no error');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_rows)))),
    v_expected, 'apply: VALIDATION_FAILED with the same row errors');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and source_type = 'opening'), 0, 'apply wrote no entry');
  return next is((select count(*)::int from public.journal_lines where company_id = v_c), 0, 'apply wrote no line');

  -- only the good rows: valid
  v_res := tests.ob_validate(v_c, jsonb_build_array(v_rows -> 0, v_rows -> 7));
  return next is(v_res -> 'valid', 'true'::jsonb, 'good rows: valid');
  return next is(v_res -> 'errors', '[]'::jsonb, 'good rows: no errors');

  -- the shape of the input
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_validate(%L, '[]'::jsonb)$q$, v_c)))),
    '-:rows:invalid', 'an empty list');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_apply(%L, '{}'::jsonb)$q$, v_c)))),
    '-:rows:invalid', 'not an array');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, v_c,
      (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 5001)))))),
    '-:rows:too_many_lines', 'more than 1000 rows are refused up front');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 1001)))) -> 0 ->> 'max', '1000', 'the up-front error carries max');
  -- the engine takes at most 1000 lines (the rows plus a 3214 line): a longer list is refused here, not half-posted
  return next is(tests.ob_errs(tests.ob_validate(v_c, (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 1000)))),
    '-:rows:too_many_lines', '1000 rows + the balancing line exceed the engine''s 1000 lines');
  return next is(tests.ob_validate(v_c, (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 999))) -> 'valid',
    'true'::jsonb, '999 rows + the balancing line fit');
end $$;

-- ------------------------------------------------------------------ opening balances: unbalanced rows => 3214 + warning
create or replace function tests.test_opening_02_apply_unbalanced()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_cust uuid := tests.party(v_c, 'customer'); v_supp uuid := tests.party(v_c, 'supplier');   -- T005-3: real parties
  v_res jsonb; v_e public.journal_entries; v_open uuid := tests.acc_id(v_c, 'opening_balance'); v_n0 int;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_res := tests.ob_apply(v_c, jsonb_build_array(
    tests.ob_row('1111', 'debit', 1000),
    tests.ob_row('1132', 'debit', 500, jsonb_build_object('party_type', 'customer', 'party_id', v_cust, 'memo', 'رصيد عميل')),
    tests.ob_row('2112', 'credit', 300, jsonb_build_object('party_type', 'supplier', 'party_id', v_supp))));
  select * into v_e from public.journal_entries where company_id = v_c and id = (v_res ->> 'entry_id')::uuid;
  return next is(v_e.source_type, 'opening', 'one entry, source_type opening');
  return next is(v_e.status, 'posted', 'posted');
  return next is(v_e.entry_date, tests.ob_jan1(v_c), 'dated the first day of the current fiscal year');
  return next is(v_e.source_id, (select f.id from public.fiscal_years f where f.company_id = v_c and f.start_date = tests.ob_jan1(v_c)), 'source_id = the fiscal year');
  return next is(v_e.branch_id, v_b, 'on the main branch');
  return next is(v_res ->> 'entry_date', tests.ob_jan1(v_c)::text, 'the result carries the entry date');
  return next is(v_res ->> 'number', v_e.number, 'the result carries the number');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e.id), 4, '3 rows + 1 balancing line');
  return next is((select sum(debit) - sum(credit) from public.journal_lines where entry_id = v_e.id), 0::numeric, 'the entry balances');
  return next is((select credit from public.journal_lines where entry_id = v_e.id and account_id = v_open), 1200::numeric, '3214 is credited with the difference 1000 + 500 - 300 = 1200');
  return next is((select branch_id from public.journal_lines where entry_id = v_e.id and account_id = v_open), v_b, 'the 3214 line is on the branch');
  return next is((select party_id from public.journal_lines where entry_id = v_e.id and account_id = (select id from public.accounts where company_id = v_c and code = '1132')), v_cust, 'AR line keeps the party');
  return next is((select party_type from public.journal_lines where entry_id = v_e.id and account_id = (select id from public.accounts where company_id = v_c and code = '2112')), 'supplier', 'AP line keeps the party type');
  return next is((select memo from public.journal_lines where entry_id = v_e.id and account_id = (select id from public.accounts where company_id = v_c and code = '1132')), 'رصيد عميل', 'row memo kept');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e.id and account_id = v_open and party_id is not null), 0, '3214 line has no party');
  -- the owner's warning (amendment B)
  return next is(jsonb_array_length(v_res -> 'warnings'), 1, 'one warning');
  return next is(v_res -> 'warnings' -> 0 ->> 'code', 'OPENING_NOT_ZERO', 'OPENING_NOT_ZERO');
  return next is((v_res -> 'warnings' -> 0 ->> 'balance')::numeric, -1200::numeric, 'balance = signed (debit - credit) base balance of 3214 = -1200');
  return next is(tests.jv_bal(v_c, v_open), -1200::numeric, 'the ledger agrees');
  return next is((v_res ->> 'difference')::numeric, 1200::numeric, 'difference = debits - credits of the rows');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'opening_apply' and record_id = v_e.id), 1, 'audited (opening_apply)');
  -- once per company and fiscal year: the engine's DUPLICATE, as is
  select count(*) into v_n0 from public.journal_entries where company_id = v_c;
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, jsonb_build_array(tests.ob_row('1111', 'debit', 1), tests.ob_row('3111', 'credit', 1))),
    'P0001', 'DUPLICATE', 'a second apply for the same year => DUPLICATE');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), v_n0, 'nothing more written');
  return next is(tests.ob_validate(v_c, jsonb_build_array(tests.ob_row('1111', 'debit', 1))) -> 'already_applied', 'true'::jsonb, 'validate says the year already has its opening entry');
  -- an opening entry is never reversed (engine rule)
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, v_e.id), 'P0001', 'VALIDATION_FAILED', 'the opening entry cannot be reversed');
end $$;

-- ------------------------------------------------------------------ opening balances: balanced rows => no warning
create or replace function tests.test_opening_03_apply_balanced()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob3@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_rows jsonb; v_res jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_rows := jsonb_build_array(tests.ob_row('1111', 'debit', 1000), tests.ob_row('1132', 'debit', 250.50), tests.ob_row('3111', 'credit', 1250.50));
  v_res := tests.ob_validate(v_c, v_rows);
  return next is(v_res -> 'valid', 'true'::jsonb, 'validate: valid');
  return next is((v_res ->> 'difference')::numeric, 0::numeric, 'validate: difference 0');
  return next is(v_res -> 'warnings', '[]'::jsonb, 'validate: no warning');
  return next is(v_res ->> 'entry_date', tests.ob_jan1(v_c)::text, 'validate: the entry date');
  return next is(v_res -> 'already_applied', 'false'::jsonb, 'validate: not applied yet');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'validate wrote nothing');
  v_res := tests.ob_apply(v_c, v_rows);
  return next is(v_res -> 'warnings', '[]'::jsonb, 'apply: no warning when 3214 stays at zero');
  return next is((select count(*)::int from public.journal_lines where entry_id = (v_res ->> 'entry_id')::uuid), 3, 'apply: no 3214 line');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'opening_balance')), 0::numeric, '3214 is zero');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), 1000::numeric, 'cash 1000');
end $$;

-- ------------------------------------------------------------------ validate reports the same would-be difference
create or replace function tests.test_opening_04_validate_difference()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob4@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_rows jsonb; v_v jsonb; v_a jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  -- credits exceed debits: 3214 is debited, the balance is +400
  v_rows := jsonb_build_array(tests.ob_row('1111', 'debit', 100), tests.ob_row('2112', 'credit', 500));
  v_v := tests.ob_validate(v_c, v_rows);
  return next is((v_v ->> 'difference')::numeric, -400::numeric, 'validate: difference = debits - credits = -400');
  return next is(v_v -> 'warnings' -> 0 ->> 'code', 'OPENING_NOT_ZERO', 'validate: OPENING_NOT_ZERO');
  return next is((v_v -> 'warnings' -> 0 ->> 'balance')::numeric, 400::numeric, 'validate: the would-be balance of 3214 is +400 (debit)');
  v_a := tests.ob_apply(v_c, v_rows);
  return next is(v_a -> 'warnings' -> 0, v_v -> 'warnings' -> 0, 'apply reports exactly what validate predicted');
  return next is(v_a ->> 'difference', v_v ->> 'difference', 'same difference');
  return next is((select debit from public.journal_lines where entry_id = (v_a ->> 'entry_id')::uuid and account_id = tests.acc_id(v_c, 'opening_balance')), 400::numeric, '3214 debited 400');
end $$;

-- ------------------------------------------------------------------ branch dimension (amendment C)
create or replace function tests.test_opening_05_branches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_b2 uuid; v_old uuid; v_res jsonb; v_open uuid := tests.acc_id(v_c, 'opening_balance'); v_e uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_b2 := tests.jv_branch(v_c, 'B2');
  v_old := tests.jv_branch(v_c, 'OLD', false);
  perform tests.set_claims((r ->> 'user')::uuid);
  -- row errors on the branch
  return next is(tests.ob_errs(tests.ob_validate(v_c, jsonb_build_array(
      tests.ob_row('1112', 'debit', 5, '{"branch":"ZZ"}'), tests.ob_row('1112', 'debit', 5, '{"branch":"OLD"}'),
      tests.ob_row('1112', 'debit', 5, jsonb_build_object('branch', gen_random_uuid())), tests.ob_row('1112', 'debit', 5, '{"branch":7}')))),
    '1:branch:not_found,2:branch:inactive,3:branch:not_found,4:branch:invalid', 'unknown, inactive and malformed branches are row errors');
  -- B2 by code, main by id, the rest default to the main branch
  v_res := tests.ob_apply(v_c, jsonb_build_array(
    tests.ob_row('1112', 'debit', 1000, '{"branch":"B2"}'),
    tests.ob_row('1132', 'debit', 200, jsonb_build_object('branch', v_main)),
    tests.ob_row('3111', 'credit', 700)));
  v_e := (v_res ->> 'entry_id')::uuid;
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e and branch_id = v_b2), 2, 'B2 has its row and its 3214 line');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e and branch_id = v_main), 3, 'main has two rows and its 3214 line');
  return next is((select count(*)::int from (select l.branch_id from public.journal_lines l where l.entry_id = v_e group by l.branch_id
                   having sum(l.debit) <> sum(l.credit)) x), 0, 'every branch balances on its own within the entry');
  return next is(tests.jv_bal(v_c, v_open, v_b2), -1000::numeric, '3214 on B2: credited 1000');
  return next is(tests.jv_bal(v_c, v_open, v_main), 500::numeric, '3214 on main: debited 500 (credits 700 > debits 200)');
  return next is((v_res -> 'warnings' -> 0 ->> 'balance')::numeric, -500::numeric, 'the warning shows the company balance of 3214: -500');
  return next is((select branch_id from public.journal_entries where id = v_e), v_b2, 'the entry header takes the first row''s branch');
end $$;

create or replace function tests.test_opening_06_branch_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob6@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_acct uuid := tests.create_user('ob6a@x.test'); v_b2 uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_b2 := tests.jv_branch(v_c, 'B2');
  perform tests.add_member(v_c, v_acct, 'accountant', array['MAIN']);
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      jsonb_build_array(tests.ob_row('1111', 'debit', 5, '{"branch":"B2"}'), tests.ob_row('3111', 'credit', 5))),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'apply: a branch the caller cannot see => BRANCH_OUT_OF_SCOPE');
  return next throws_ok(format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, v_c,
      jsonb_build_array(tests.ob_row('1111', 'debit', 5, jsonb_build_object('branch', v_b2)), tests.ob_row('3111', 'credit', 5))),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'validate: the same');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing written');
  return next lives_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('3111', 'credit', 5))),
    'rows on the caller''s own (default main) branch go through');
end $$;

-- ------------------------------------------------------------------ USD rows (amendment D)
create or replace function tests.test_opening_07_usd()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob7@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_usd uuid; v_usd_code text; v_res jsonb; v_e uuid; v_cust uuid := tests.party(v_c, 'customer', null, 'USD'); v_open uuid := tests.acc_id(v_c, 'opening_balance');
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_usd := (public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_b, 'currency', 'USD', 'name', 'خزينة الدولار')) ->> 'account_id')::uuid;
  select code into v_usd_code from public.accounts where id = v_usd;
  return next is(tests.ob_errs(tests.ob_validate(v_c, jsonb_build_array(
      tests.ob_row(v_usd_code, 'debit', 100, '{"exchange_rate":2500}'),                       -- 1 ok
      tests.ob_row(v_usd_code, 'debit', 100, '{"exchange_rate":2600}'),                       -- 2 another USD rate
      tests.ob_row('1132', 'debit', 40, '{"currency":"USD"}'),                                -- 3 USD without a rate
      tests.ob_row(v_usd_code, 'debit', 10, '{"currency":"SDG"}'),                            -- 4 USD box with SDG
      tests.ob_row('1132', 'debit', 40, '{"currency":"USD","exchange_rate":2500}'),           -- 5 ok
      tests.ob_row('1111', 'debit', 40, '{"exchange_rate":2}'),                               -- 6 SDG with a rate
      tests.ob_row('1132', 'debit', 0.00001, '{"currency":"USD","exchange_rate":2500}'),      -- 7 5 decimals in USD
      tests.ob_row('1132', 'debit', 1, '{"currency":"EUR","exchange_rate":2500}')))),         -- 8 unknown currency
    '2:exchange_rate:conflict,3:exchange_rate:required,4:currency:account_currency,6:exchange_rate:invalid,7:amount:invalid,8:currency:invalid',
    'USD rows: one rate per currency, a rate is required, the account currency is respected');
  v_res := tests.ob_apply(v_c, jsonb_build_array(
    tests.ob_row(v_usd_code, 'debit', 100, '{"exchange_rate":2500}'),
    tests.ob_row('1132', 'debit', 40, jsonb_build_object('currency', 'USD', 'exchange_rate', 2500, 'party_type', 'customer', 'party_id', v_cust)),
    tests.ob_row('2112', 'credit', 50000)));
  v_e := (v_res ->> 'entry_id')::uuid;
  return next is((select debit from public.journal_lines where entry_id = v_e and account_id = v_usd), 250000::numeric, 'USD box: 100 x 2500 = 250000 SDG');
  return next is((select amount_currency from public.journal_lines where entry_id = v_e and account_id = v_usd), 100::numeric, 'the line keeps the USD amount');
  return next is((select currency from public.journal_lines where entry_id = v_e and account_id = v_usd), 'USD', 'currency USD');
  return next is((select exchange_rate from public.journal_lines where entry_id = v_e and account_id = v_usd), 2500::numeric, 'rate 2500');
  return next is((select currency || ':' || amount_currency || ':' || debit from public.journal_lines where entry_id = v_e and account_id = (select id from public.accounts where company_id = v_c and code = '1132')),
    'USD:40.0000:100000.0000', 'a USD-denominated customer balance on the SDG AR account');
  return next is((select credit from public.journal_lines where entry_id = v_e and account_id = v_open), 300000::numeric, '3214 (SDG) takes 250000 + 100000 - 50000 = 300000');
  return next is((select currency from public.journal_lines where entry_id = v_e and account_id = v_open), 'SDG', 'the 3214 line is SDG');
  return next is((select sum(debit) - sum(credit) from public.journal_lines where entry_id = v_e), 0::numeric, 'balanced');
end $$;

-- ------------------------------------------------------------------ period, permissions, rate limit
create or replace function tests.test_opening_08_period_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob8@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_rows jsonb := jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('3111', 'credit', 5));
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, 1));
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_rows), 'P0001', 'PERIOD_CLOSED',
    'the first day of the year in a closed period => PERIOD_CLOSED, as is');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing written');
end $$;

create or replace function tests.test_opening_09_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob9@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_cash uuid := tests.create_user('ob9c@x.test'); v_stranger uuid := tests.create_user('ob9s@x.test');
  v_rows jsonb := jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('3111', 'credit', 5));
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.add_member(v_c, v_cash, 'cashier');
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_rows), 'P0001', 'INSUFFICIENT_PERMISSION', 'a cashier cannot apply');
  return next throws_ok(format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, v_c, v_rows), 'P0001', 'INSUFFICIENT_PERMISSION', 'a cashier cannot validate');
  perform tests.set_claims(v_stranger);
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_rows), 'P0001', 'NOT_A_MEMBER', 'a stranger is refused');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_rows), 'P0001', 'NOT_AUTHENTICATED', 'anonymous is refused');
  return next ok(has_function_privilege('authenticated', 'public.opening_balances_apply(uuid, jsonb)', 'execute')
                 and has_function_privilege('authenticated', 'public.opening_balances_validate(uuid, jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.opening_balances_apply(uuid, jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.opening_balances_validate(uuid, jsonb)', 'execute'),
    'authenticated yes, anon no');
  return next ok(not has_function_privilege('authenticated', 'private.compute_tax(numeric, numeric, boolean)', 'execute'), 'compute_tax is private');
  perform tests.set_claims((r ->> 'user')::uuid);
  return next lives_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_rows), 'the owner applies');
end $$;

create or replace function tests.test_opening_10_rate_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob10@x.test'); v_c uuid := (r ->> 'company')::uuid;
  i int; v_state text; v_msg text;
  v_rows jsonb := jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('3111', 'credit', 5));
begin
  -- same values as import_*_apply (TRD 07 §1.3): 10 per hour per company
  return next is((select r2.key_type || ':' || r2.max_hits || ':' || r2.window_seconds from private.rate_limit_rules r2 where r2.scope = 'rpc:opening_balances_apply'),
    'company:10:3600', 'the rule row: company, 10 per hour');
  return next is((select r2.max_hits from private.rate_limit_rules r2 where r2.scope = 'rpc:import_*_apply'), 10, 'the same limit as import_*_apply');
  perform tests.set_claims((r ->> 'user')::uuid);
  for i in 1..10 loop
    perform private.hit('c:' || v_c::text || ':opening_balances_apply', 10, 3600);
  end loop;
  begin
    perform public.opening_balances_apply(v_c, v_rows);
    return next fail('the 11th call must be limited');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    v_msg := sqlerrm;
    return next is(v_state, 'PT429', '11th call => PT429');
    return next is(v_msg, 'RATE_LIMITED', 'message RATE_LIMITED');
  end;
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing written');
end $$;

-- ------------------------------------------------------------------ the 1000-line cap, at the boundary (fix round 1)
create or replace function tests.test_opening_11_line_cap_boundary()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob11@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_fit jsonb; v_over jsonb; v_res jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_fit := (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 999));      -- 999 rows + one 3214 line = 1000
  v_over := v_fit || jsonb_build_array(tests.ob_row('1111', 'debit', 1));                          -- 1000 rows + 3214 = 1001
  v_res := tests.ob_validate(v_c, v_over);
  return next is(tests.ob_errs(v_res), '-:rows:too_many_lines', 'validate refuses one row more');
  return next is(v_res -> 'errors' -> 0 ->> 'max', '999', 'max = the rows allowed for this payload (1000 - its 3214 line)');
  return next is(v_res -> 'valid', 'false'::jsonb, 'validate: not valid');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, v_over)))),
    '-:rows:too_many_lines', 'apply refuses it too');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing written');
  return next is(tests.ob_validate(v_c, v_fit) -> 'valid', 'true'::jsonb, 'validate accepts the list that exactly fits');
  v_res := tests.ob_apply(v_c, v_fit);
  return next is(v_res ->> 'lines', '1000', 'apply posts exactly 1000 lines');
  return next is((select count(*)::int from public.journal_lines where entry_id = (v_res ->> 'entry_id')::uuid), 1000, '1000 lines in the ledger');
end $$;

-- ------------------------------------------------------------------ validate has no side effects (fix round 1)
create or replace function tests.ob_counts(p_company uuid)
returns text language sql stable as $$
  select (select count(*) from public.journal_entries where company_id = p_company) || '/'
      || (select count(*) from public.journal_lines where company_id = p_company) || '/'
      || (select count(*) from public.fiscal_years where company_id = p_company) || '/'
      || (select count(*) from public.fiscal_periods where company_id = p_company) || '/'
      || (select count(*) from audit.log where company_id = p_company) $$;

create or replace function tests.test_opening_12_validate_writes_nothing()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ob12@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_before text; v_res jsonb; v_rows jsonb := jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('3111', 'credit', 5));
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_before := tests.ob_counts(v_c);
  v_res := tests.ob_validate(v_c, v_rows);
  perform tests.ob_validate(v_c, jsonb_build_array(tests.ob_row('9999999', 'debit', 5)));
  return next is(v_res -> 'fiscal_year_pending', 'false'::jsonb, 'the current year exists: not pending');
  return next is(tests.ob_counts(v_c), v_before, 'validate changes no row of journal_entries / lines / fiscal_years / fiscal_periods / audit.log');

  -- no fiscal year for today yet: the latest year ended on 31 Dec of last year. validate reports it and creates nothing;
  -- apply then creates the year (the engine's on-demand rule) and posts.
  update public.fiscal_periods set start_date = (start_date - interval '1 year')::date,
         end_date = ((start_date - interval '1 year') + interval '1 month' - interval '1 day')::date where company_id = v_c;
  update public.fiscal_years set start_date = (start_date - interval '1 year')::date, end_date = (end_date - interval '1 year')::date
   where company_id = v_c;
  v_before := tests.ob_counts(v_c);
  v_res := tests.ob_validate(v_c, v_rows);
  return next is(v_res -> 'valid', 'true'::jsonb, 'pending year: still valid');
  return next is(v_res -> 'fiscal_year_pending', 'true'::jsonb, 'pending year: reported as fiscal_year_pending');
  return next is(v_res ->> 'entry_date', tests.ob_jan1(v_c)::text, 'pending year: the entry date is 1 January of this year');
  return next is(v_res -> 'already_applied', 'false'::jsonb, 'pending year: not applied');
  return next is(tests.ob_counts(v_c), v_before, 'pending year: validate created no fiscal year or period');
  v_res := tests.ob_apply(v_c, v_rows);
  return next is(v_res ->> 'entry_date', tests.ob_jan1(v_c)::text, 'apply creates the year and posts on 1 January');
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c), 2, 'apply created the year');

end $$;
