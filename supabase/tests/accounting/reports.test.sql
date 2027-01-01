-- T002 Task 7: accounting reports (report_trial_balance, report_general_ledger, report_income_statement,
-- report_balance_sheet, report_cash_movement, report_tax, report_fx_differences).
-- Uses tests.acc_new_company / acc_id / acc_err (accounts.test.sql), tests.jv_line / jv_today (journals.test.sql) and
-- tests.ob_row (taxes_opening.test.sql); all helper functions are created before any test runs.
-- The fixture (tests.rp_fixture) is built through the real RPCs and the engine; year y = the company's current year.
--   B1 (MAIN, box 1111) / B2 (bank under 112 + the branch box). Known figures (SDG):
--   E1  Mar 10 B1  Dr 1111 100000 / Cr 3111 100000            E2  Mar 10 B2  Dr bank 50000 / Cr 3111 50000
--   E0  Mar 11 B1  Dr 1141 40000 / Cr 2111 40000              E3  Jun 15 B1  Dr 1111 34500 / Cr 4111 30000, Cr 2131 4500
--   E4  Jun 15 B2  Dr bank 20000 / Cr 4111 20000              E5  Jun 16 B1  Dr 5111 12000 / Cr 1141 12000
--   E6  Jun 17 B2  Dr 5221 5000, Dr 1154 750 / Cr bank 5750   E9  Jun 20 B1  Dr 4121 2000 / Cr 1111 2000
--   E7  Sep 20 B1  Dr 2111 1000 / Cr 4211 1000                E8  Sep 20 B2  Dr 5511 400 / Cr bank 400
--   E10 Sep 21 B1  Dr 3311 3000 / Cr 1111 3000                E11 Sep 22 B1  Dr 5411 1000 / Cr 1221 1000
--   V1  Jun 18 expense voucher B1 box: Dr 5222 500 / Cr 1111   V2  Jun 19 receipt voucher bank: Dr bank 3000 / Cr 4213 3000
--   M1  today B1 manual Dr 5226 700 / Cr 2122 700, posted and reversed (nets to zero)
-- Totals: revenue 52000 (B1 29000, B2 23000), expense 18900 (B1 13500, B2 5400), net income 33100 (B1 15500, B2 17600);
-- assets 223600 (B1 156000, B2 67600), liabilities 43500, equity 180100 incl. 3213 = 33100.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.rp_acc(p_company uuid, p_code text)
returns uuid language sql as $$ select id from public.accounts where company_id = p_company and code = p_code $$;

create or replace function tests.rp_d(p_y int, p_m int, p_d int)
returns text language sql immutable as $$ select make_date(p_y, p_m, p_d)::text $$;

-- a row of a report by account code: its field as numeric
create or replace function tests.rp_r(p_j jsonb, p_code text, p_key text)
returns numeric language sql immutable as
$$ select (r ->> p_key)::numeric from jsonb_array_elements(p_j -> 'rows') r where r ->> 'code' = p_code $$;

create or replace function tests.rp_t(p_j jsonb, p_key text)
returns numeric language sql immutable as $$ select (p_j -> 'totals' ->> p_key)::numeric $$;

-- the by_branch block of one branch
create or replace function tests.rp_br(p_j jsonb, p_branch uuid)
returns jsonb language sql immutable as
$$ select b from jsonb_array_elements(p_j -> 'branches') b where (b ->> 'branch_id')::uuid = p_branch $$;

create or replace function tests.rp_post(p_company uuid, p_branch uuid, p_date date, p_lines jsonb)
returns uuid language sql as
$$ select private.post_journal(p_company, p_branch, p_date, 'test', gen_random_uuid(), 'اختبار', p_lines) $$;

-- two-line entry on account codes
create or replace function tests.rp_e(p_company uuid, p_branch uuid, p_date date, p_dr text, p_cr text, p_amount numeric)
returns uuid language sql as
$$ select tests.rp_post(p_company, p_branch, p_date, jsonb_build_array(
     tests.jv_line(tests.rp_acc(p_company, p_dr), 'debit', p_amount), tests.jv_line(tests.rp_acc(p_company, p_cr), 'credit', p_amount))) $$;

-- {user, company, b1, b2, bank (account id), y}; claims = the owner
create or replace function tests.rp_fixture(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company(p_email); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b1 uuid := (r ->> 'branch')::uuid; b2 uuid; bank uuid; bank_box uuid; box1 uuid; y int; m uuid; v jsonb;
begin
  y := extract(year from tests.jv_today())::int;
  perform tests.set_claims(u);
  b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  v := public.cash_account_upsert(c, jsonb_build_object('kind', 'bank', 'branch_id', b2, 'name', 'بنك فرع 2'));
  bank := (v ->> 'account_id')::uuid; bank_box := (v ->> 'id')::uuid;
  select ca.id into box1 from public.cash_accounts ca where ca.company_id = c and ca.account_id = tests.rp_acc(c, '1111');

  perform tests.rp_e(c, b1, make_date(y, 3, 10), '1111', '3111', 100000);
  perform tests.rp_post(c, b2, make_date(y, 3, 10), jsonb_build_array(
    tests.jv_line(bank, 'debit', 50000), tests.jv_line(tests.rp_acc(c, '3111'), 'credit', 50000)));
  perform tests.rp_e(c, b1, make_date(y, 3, 11), '1141', '2111', 40000);
  perform tests.rp_post(c, b1, make_date(y, 6, 15), jsonb_build_array(
    tests.jv_line(tests.rp_acc(c, '1111'), 'debit', 34500), tests.jv_line(tests.rp_acc(c, '4111'), 'credit', 30000),
    tests.jv_line(tests.rp_acc(c, '2131'), 'credit', 4500)));
  perform tests.rp_post(c, b2, make_date(y, 6, 15), jsonb_build_array(
    tests.jv_line(bank, 'debit', 20000), tests.jv_line(tests.rp_acc(c, '4111'), 'credit', 20000)));
  perform tests.rp_e(c, b1, make_date(y, 6, 16), '5111', '1141', 12000);
  perform tests.rp_post(c, b2, make_date(y, 6, 17), jsonb_build_array(
    tests.jv_line(tests.rp_acc(c, '5221'), 'debit', 5000), tests.jv_line(tests.rp_acc(c, '1154'), 'debit', 750),
    tests.jv_line(bank, 'credit', 5750)));
  perform tests.rp_e(c, b1, make_date(y, 6, 20), '4121', '1111', 2000);
  perform tests.rp_e(c, b1, make_date(y, 9, 20), '2111', '4211', 1000);
  perform tests.rp_post(c, b2, make_date(y, 9, 20), jsonb_build_array(
    tests.jv_line(tests.rp_acc(c, '5511'), 'debit', 400), tests.jv_line(bank, 'credit', 400)));
  perform tests.rp_e(c, b1, make_date(y, 9, 21), '3311', '1111', 3000);
  perform tests.rp_e(c, b1, make_date(y, 9, 22), '5411', '1221', 1000);

  perform public.voucher_post(c, (public.voucher_save_draft(c, jsonb_build_object('type', 'expense', 'cash_account_id', box1,
    'category_account_id', tests.rp_acc(c, '5222'), 'amount', 500, 'voucher_date', make_date(y, 6, 18)::text, 'note', 'كهرباء')) ->> 'id')::uuid);
  perform public.voucher_post(c, (public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', bank_box,
    'counter_account_id', tests.rp_acc(c, '4213'), 'amount', 3000, 'voucher_date', make_date(y, 6, 19)::text, 'note', 'إيراد')) ->> 'id')::uuid);

  m := (public.journal_save_draft(c, jsonb_build_object('branch_id', b1, 'entry_date', tests.jv_today()::text, 'description', 'يدوي',
          'lines', jsonb_build_array(tests.jv_line(tests.rp_acc(c, '5226'), 'debit', 700), tests.jv_line(tests.rp_acc(c, '2122'), 'credit', 700)))) ->> 'id')::uuid;
  perform public.journal_post(c, m);
  perform public.journal_reverse(c, m, 'اختبار');
  perform tests.set_claims(u);
  return jsonb_build_object('user', u, 'company', c, 'b1', b1, 'b2', b2, 'bank', bank, 'y', y);
end $$;

-- ------------------------------------------------------------------ trial balance
create or replace function tests.test_reports_01_trial_balance()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp1@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  j jsonb; j2 jsonb; v_codes text[];
begin
  j := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j, 'debit'), tests.rp_t(j, 'credit'), 'trial balance: total debit = total credit');
  return next is(tests.rp_t(j, 'debit'), (select sum(debit) from public.journal_lines where company_id = c), 'total debit = all posted debits');
  return next is(tests.rp_t(j, 'closing_debit'), tests.rp_t(j, 'closing_credit'), 'closing debit = closing credit');
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'balanced');
  return next is(jsonb_array_length(j -> 'warnings'), 0, 'no OPENING_NOT_ZERO warning');
  return next is(j ->> 'from', tests.rp_d(y, 1, 1), 'echoes from');
  return next is(tests.rp_r(j, '1111', 'debit'), 134500::numeric, '1111 debit movement');
  return next is(tests.rp_r(j, '1111', 'credit'), 5500::numeric, '1111 credit movement');
  return next is(tests.rp_r(j, '1111', 'balance'), 129000::numeric, '1111 balance (asset: debit-positive)');
  return next is(tests.rp_r(j, '1111', 'opening'), 0::numeric, '1111 opening 0');
  return next is(tests.rp_r(j, '1221', 'balance'), -1000::numeric, 'contra asset 1221 is negative in the asset section');
  return next is(tests.rp_r(j, '122', 'balance'), -1000::numeric, 'group 122 subtotal');
  return next is(tests.rp_r(j, '3311', 'balance'), -3000::numeric, 'drawings are negative in equity');
  return next is(tests.rp_r(j, '4121', 'balance'), -2000::numeric, 'sales returns are negative in revenue');
  return next is(tests.rp_r(j, '1', 'balance'), 223600::numeric, 'group 1 = assets');
  return next is(tests.rp_r(j, '2', 'balance'), 43500::numeric, 'group 2 = liabilities');
  return next is(tests.rp_r(j, '3', 'balance'), 147000::numeric, 'group 3 = capital - drawings (no computed earnings in the TB)');
  return next is(tests.rp_r(j, '4', 'balance'), 52000::numeric, 'group 4 = revenue');
  return next is(tests.rp_r(j, '5', 'balance'), 18900::numeric, 'group 5 = expense');
  return next is(tests.rp_r(j, '5226', 'debit'), 700::numeric, 'reversed entry: debit 700 ...');
  return next is(tests.rp_r(j, '5226', 'credit'), 700::numeric, '... credit 700 ...');
  return next is(tests.rp_r(j, '5226', 'balance'), 0::numeric, '... nets to zero');
  return next is((select count(*)::int from jsonb_array_elements(j -> 'rows') r where r ->> 'code' in ('3213', '1112')), 0,
    'accounts without lines are not listed');
  v_codes := array(select r ->> 'code' from jsonb_array_elements(j -> 'rows') r);
  return next is(v_codes, array(select x from unnest(v_codes) x order by x collate "C"), 'rows are in code order (chart tree)');

  j2 := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'level', 1));
  return next is(jsonb_array_length(j2 -> 'rows'), 5, 'level 1: the five sections');
  return next is(tests.rp_t(j2, 'debit'), tests.rp_t(j, 'debit'), 'level filter does not change the totals');
  j2 := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'level', 2));
  return next is((select max(char_length(r ->> 'code')) from jsonb_array_elements(j2 -> 'rows') r), 2, 'level 2: codes up to 2 digits');

  j2 := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 6, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_r(j2, '1111', 'opening'), 100000::numeric, 'from Jun 1: opening 100000');
  return next is(tests.rp_r(j2, '1111', 'debit'), 34500::numeric, 'from Jun 1: movement 34500');
  return next is(tests.rp_r(j2, '1111', 'balance'), 129000::numeric, 'from Jun 1: closing 129000');
  return next is(tests.rp_t(j2, 'debit'), tests.rp_t(j2, 'credit'), 'window totals balance');

  j2 := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'by_branch', true));
  return next is(jsonb_array_length(j2 -> 'branches'), 2, 'by_branch: two branches');
  return next is(tests.rp_t(tests.rp_br(j2, (f ->> 'b1')::uuid), 'debit'), tests.rp_t(tests.rp_br(j2, (f ->> 'b1')::uuid), 'credit'), 'B1 balances on its own');
  return next is(tests.rp_t(tests.rp_br(j2, (f ->> 'b2')::uuid), 'debit'), tests.rp_t(tests.rp_br(j2, (f ->> 'b2')::uuid), 'credit'), 'B2 balances on its own');
  return next is(tests.rp_r(tests.rp_br(j2, (f ->> 'b2')::uuid), '1111', 'balance'), null::numeric, 'B2 has no 1111 line');
  return next is(tests.rp_t(tests.rp_br(j2, (f ->> 'b1')::uuid), 'debit') + tests.rp_t(tests.rp_br(j2, (f ->> 'b2')::uuid), 'debit'),
                 tests.rp_t(j2, 'debit'), 'branches add up to the consolidated total');
  return next is(tests.rp_t(public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31),
      'branch_ids', jsonb_build_array((f ->> 'b2')::uuid))), 'debit'),
    (select sum(debit) from public.journal_lines where company_id = c and branch_id = (f ->> 'b2')::uuid), 'branch_ids filter');

  j2 := public.report_trial_balance(c, '{}'::jsonb);
  return next is(j2 ->> 'to', tests.jv_today()::text, 'default to = today');
  return next is(j2 ->> 'from', tests.rp_d(y, 1, 1), 'default from = start of the fiscal year');
  return next is(tests.rp_t(public.report_trial_balance(c), 'debit'), tests.rp_t(j2, 'debit'), 'filters default to {}');

  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '{"to":"31/12/2026"}')$q$, c)) @> '[{"field":"to","code":"invalid"}]', 'bad date => VALIDATION_FAILED to');
  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '{"level":0}')$q$, c)) @> '[{"field":"level","code":"invalid"}]', 'level 0');
  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '{"branch_ids":"x"}')$q$, c)) @> '[{"field":"branch_ids","code":"invalid"}]', 'branch_ids not an array');
  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '{"branch_ids":["zz"]}')$q$, c)) @> '[{"field":"branch_ids","code":"invalid"}]', 'branch_ids not uuids');
  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '{"by_branch":"yes"}')$q$, c)) @> '[{"field":"by_branch","code":"invalid"}]', 'by_branch not boolean');
  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '{"from":"2026-05-01","to":"2026-04-01"}')$q$, c)) @> '[{"field":"from","code":"after_to"}]', 'from after to');
  return next ok(tests.acc_err(format($q$select public.report_trial_balance(%L, '[]')$q$, c)) @> '[{"field":"filters","code":"invalid"}]', 'filters not an object');
end $$;

-- ------------------------------------------------------------------ income statement
create or replace function tests.test_reports_02_income_statement()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp2@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  b1 uuid := (f ->> 'b1')::uuid; b2 uuid := (f ->> 'b2')::uuid; j jsonb; j2 jsonb;
begin
  j := public.report_income_statement(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'by_branch', true));
  return next is(tests.rp_t(j, 'revenue'), 52000::numeric, 'revenue 52000');
  return next is(tests.rp_t(j, 'cost_of_sales'), 12000::numeric, 'cost of sales 12000');
  return next is(tests.rp_t(j, 'gross_profit'), 40000::numeric, 'gross profit 40000');
  return next is(tests.rp_t(j, 'expense'), 18900::numeric, 'expense 18900');
  return next is(tests.rp_t(j, 'net_income'), 33100::numeric, 'net income 33100');
  return next is(tests.rp_r(j, '4', 'balance'), 52000::numeric, 'group 4 = revenue total');
  return next is(tests.rp_r(j, '4121', 'balance'), -2000::numeric, 'sales returns negative inside revenue');
  return next is(tests.rp_r(j, '412', 'balance'), -2000::numeric, 'group 412 subtotal');
  return next is(tests.rp_r(j, '4111', 'balance'), 50000::numeric, 'sales 50000');
  return next is(tests.rp_r(j, '5226', 'balance'), 0::numeric, 'reversed manual expense nets to zero');
  return next is((select count(*)::int from jsonb_array_elements(j -> 'rows') r where r ->> 'type' not in ('revenue', 'expense')), 0, 'only revenue and expense rows');
  return next is(tests.rp_t(tests.rp_br(j, b1), 'revenue'), 29000::numeric, 'B1 revenue');
  return next is(tests.rp_t(tests.rp_br(j, b1), 'net_income'), 15500::numeric, 'B1 net income');
  return next is(tests.rp_t(tests.rp_br(j, b2), 'revenue'), 23000::numeric, 'B2 revenue');
  return next is(tests.rp_t(tests.rp_br(j, b2), 'net_income'), 17600::numeric, 'B2 net income');
  return next is(jsonb_array_length(j -> 'warnings'), 0, 'warnings is an empty array');

  j2 := public.report_income_statement(c, jsonb_build_object('from', tests.rp_d(y, 6, 1), 'to', tests.rp_d(y, 6, 30)));
  return next is(tests.rp_t(j2, 'revenue'), 51000::numeric, 'June revenue');
  return next is(tests.rp_t(j2, 'expense'), 17500::numeric, 'June expense');
  return next is(tests.rp_t(j2, 'net_income'), 33500::numeric, 'June net income');
  j2 := public.report_income_statement(c, jsonb_build_object('from', tests.rp_d(y, 7, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j2, 'net_income'), -400::numeric, 'second half: a loss of 400 (negative net income)');
  j2 := public.report_income_statement(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'level', 2));
  return next is((select max(char_length(r ->> 'code')) from jsonb_array_elements(j2 -> 'rows') r), 2, 'level 2');
  return next is(tests.rp_t(j2, 'net_income'), 33100::numeric, 'level filter does not change the totals');
end $$;

-- ------------------------------------------------------------------ balance sheet
create or replace function tests.test_reports_03_balance_sheet()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp3@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  b1 uuid := (f ->> 'b1')::uuid; b2 uuid := (f ->> 'b2')::uuid; j jsonb; i_is jsonb; v_d date; v_dates date[];
begin
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31), 'by_branch', true));
  i_is := public.report_income_statement(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j, 'assets'), 223600::numeric, 'assets 223600');
  return next is(tests.rp_t(j, 'liabilities'), 43500::numeric, 'liabilities 43500');
  return next is(tests.rp_t(j, 'equity'), 180100::numeric, 'equity 180100');
  return next is(tests.rp_t(j, 'difference'), 0::numeric, 'assets = liabilities + equity');
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'balanced');
  return next is(tests.rp_t(j, 'current_year_earnings'), tests.rp_t(i_is, 'net_income'), 'computed 3213 = income statement net income');
  return next is(tests.rp_r(j, '3213', 'balance'), 33100::numeric, 'row 3213 carries the computed earnings');
  return next is(tests.rp_r(j, '3213', 'computed'), 33100::numeric, '... flagged as computed');
  return next is(tests.rp_r(j, '3', 'balance'), 180100::numeric, 'group 3 includes the computed line');
  return next is(tests.rp_r(j, '1221', 'balance'), -1000::numeric, 'accumulated depreciation negative under assets');
  return next is(tests.rp_r(j, '3311', 'balance'), -3000::numeric, 'drawings negative under equity');
  return next is((select count(*)::int from jsonb_array_elements(j -> 'rows') r where r ->> 'type' in ('revenue', 'expense')), 0, 'no revenue / expense rows');
  return next is(j ->> 'as_of', tests.rp_d(y, 12, 31), 'echoes as_of');
  return next is(tests.rp_t(tests.rp_br(j, b1), 'assets'), 156000::numeric, 'B1 assets');
  return next is(tests.rp_t(tests.rp_br(j, b1), 'equity'), 112500::numeric, 'B1 equity (capital 100000 - drawings 3000 + earnings 15500)');
  return next is(tests.rp_t(tests.rp_br(j, b1), 'difference'), 0::numeric, 'B1 balances on its own');
  return next is(tests.rp_t(tests.rp_br(j, b2), 'assets'), 67600::numeric, 'B2 assets');
  return next is(tests.rp_t(tests.rp_br(j, b2), 'difference'), 0::numeric, 'B2 balances on its own');

  -- balanced at every date, consolidated and per branch (also before any result exists and in a later, unclosed year)
  v_dates := array[make_date(y, 1, 31), make_date(y, 3, 10), make_date(y, 3, 11), make_date(y, 6, 15), make_date(y, 6, 17),
                   make_date(y, 6, 30), make_date(y, 9, 20), make_date(y, 12, 31), make_date(y + 1, 1, 31)];
  foreach v_d in array v_dates loop
    j := public.report_balance_sheet(c, jsonb_build_object('as_of', v_d::text, 'by_branch', true));
    return next is(tests.rp_t(j, 'difference'), 0::numeric, 'balanced as of ' || v_d);
    return next is((select count(*)::int from jsonb_array_elements(j -> 'branches') b where (b -> 'totals' ->> 'balanced')::boolean), 2, 'every branch balanced as of ' || v_d);
  end loop;
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y + 1, 1, 31)));
  return next is(tests.rp_t(j, 'current_year_earnings'), 33100::numeric, 'an unclosed earlier year stays in current-year earnings');
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 3, 10)));
  return next is(tests.rp_t(j, 'assets'), 150000::numeric, 'as of Mar 10: assets 150000');
  return next is(tests.rp_t(j, 'equity'), 150000::numeric, 'as of Mar 10: equity 150000');
  return next is(tests.rp_t(j, 'current_year_earnings'), 0::numeric, 'as of Mar 10: no earnings');
  -- the last day of the year before: entry M1 of the fixture is dated today, so no day of this year is before every posting on every day of the run
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y - 1, 12, 31)));
  return next is(jsonb_array_length(j -> 'rows'), 0, 'before any posting: no rows');
  j := public.report_balance_sheet(c, jsonb_build_object('to', tests.rp_d(y, 3, 10)));
  return next is(tests.rp_t(j, 'assets'), 150000::numeric, '`to` is accepted in place of as_of');
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31), 'level', 1));
  return next is(jsonb_array_length(j -> 'rows'), 3, 'level 1: assets, liabilities, equity');
  return next is(tests.rp_t(j, 'equity'), 180100::numeric, 'level filter does not change the totals');
  return next ok(tests.acc_err(format($q$select public.report_balance_sheet(%L, '{"as_of":"x"}')$q$, c)) @> '[{"field":"as_of","code":"invalid"}]', 'bad as_of');
end $$;

-- ------------------------------------------------------------------ branch scope, permissions
create or replace function tests.test_reports_04_scope_and_permissions()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp4@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  b1 uuid := (f ->> 'b1')::uuid; b2 uuid := (f ->> 'b2')::uuid; v_owner uuid := (f ->> 'user')::uuid;
  v_lim uuid := tests.create_user('rp4l@x.test'); v_all uuid := tests.create_user('rp4a@x.test');
  v_cash uuid := tests.create_user('rp4c@x.test'); v_out uuid := tests.create_user('rp4o@x.test');
  v_fil text := jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31))::text;
  v_both text; v_only1 text; v_n text; j jsonb;
begin
  perform tests.acc_new_company('rp4x@x.test');
  perform tests.add_member(c, v_lim, 'accountant', array['B2']);
  perform tests.add_member(c, v_all, 'accountant');
  perform tests.add_member(c, v_cash, 'cashier');
  v_both := jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'branch_ids', jsonb_build_array(b1, b2))::text;
  v_only1 := jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'branch_ids', jsonb_build_array(b1))::text;

  perform tests.set_claims(v_lim);
  j := public.report_trial_balance(c, v_both::jsonb);
  return next is(tests.rp_t(j, 'debit'), (select sum(debit) from public.journal_lines where company_id = c and branch_id = b2),
    'limited to B2 asking for B1 + B2: sees B2 only (trial balance total)');
  return next is(tests.rp_r(j, '1111', 'balance'), null::numeric, '... no B1 account row');
  j := public.report_trial_balance(c, v_fil::jsonb);
  return next is(tests.rp_t(j, 'debit'), (select sum(debit) from public.journal_lines where company_id = c and branch_id = b2), 'no branch_ids: the caller''s scope');
  j := public.report_trial_balance(c, v_only1::jsonb);
  return next is(jsonb_array_length(j -> 'rows'), 0, 'asking only for B1: nothing');
  return next is(tests.rp_t(j, 'debit'), 0::numeric, '... and zero totals');
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31), 'by_branch', true, 'branch_ids', jsonb_build_array(b1, b2)));
  return next is(tests.rp_t(j, 'assets'), 67600::numeric, 'balance sheet: assets of B2 only');
  return next is(tests.rp_t(j, 'equity'), 67600::numeric, 'balance sheet: equity of B2 only');
  return next is(jsonb_array_length(j -> 'branches'), 1, 'by_branch lists only the caller''s branch');
  return next is((j -> 'branches' -> 0 ->> 'branch_id')::uuid, b2, '... B2');
  j := public.report_income_statement(c, v_both::jsonb);
  return next is(tests.rp_t(j, 'net_income'), 17600::numeric, 'income statement: B2 only');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '1111'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(jsonb_array_length(j -> 'rows'), 0, 'general ledger of a B1 account: no rows for a B2 user');
  j := public.report_cash_movement(c, v_both::jsonb);
  return next is(tests.rp_t(j, 'closing'), 66850::numeric, 'cash movement: B2 boxes only');
  j := public.report_tax(c, v_both::jsonb);
  return next is(tests.rp_t(j, 'output'), 0::numeric, 'tax: B1 output tax is not visible');
  return next is(tests.rp_t(j, 'input'), 750::numeric, 'tax: B2 input tax');
  j := public.report_fx_differences(c, v_both::jsonb);
  return next is(tests.rp_t(j, 'fx_gain'), 0::numeric, 'fx: B1 gain not visible');
  return next is(tests.rp_t(j, 'fx_loss'), 400::numeric, 'fx: B2 loss');

  perform tests.set_claims(v_all);
  return next is(tests.rp_t(public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31))), 'assets'), 223600::numeric, 'company-wide accountant sees every branch');
  j := public.report_trial_balance(c, v_only1::jsonb);
  return next is(tests.rp_t(j, 'debit'), (select sum(debit) from public.journal_lines where company_id = c and branch_id = b1), 'company-wide accountant filters to B1');

  perform tests.set_claims(v_owner);
  return next is(tests.rp_t(public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31))), 'assets'), 223600::numeric, 'owner');

  perform tests.set_claims(v_cash);
  foreach v_n in array array['report_trial_balance', 'report_general_ledger', 'report_income_statement', 'report_balance_sheet',
                             'report_cash_movement', 'report_tax', 'report_fx_differences', 'report_interbranch'] loop
    return next throws_ok(format($q$select public.%I(%L, '{}')$q$, v_n, c), 'P0001', 'INSUFFICIENT_PERMISSION', 'cashier: ' || v_n);
  end loop;

  perform tests.set_claims(v_out);
  return next throws_ok(format($q$select public.report_trial_balance(%L, '{}')$q$, c), 'P0001', 'NOT_A_MEMBER', 'a user of another company is not a member');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.report_balance_sheet(%L, '{}')$q$, c), 'P0001', 'NOT_AUTHENTICATED', 'no session');
end $$;

-- ------------------------------------------------------------------ year close
create or replace function tests.test_reports_05_year_close()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp5@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  b1 uuid := (f ->> 'b1')::uuid; b2 uuid := (f ->> 'b2')::uuid; v_fy uuid; v_m int; j jsonb;
begin
  select id into v_fy from public.fiscal_years where company_id = c and start_date = make_date(y, 1, 1);
  for v_m in 1..12 loop
    perform public.fiscal_period_close(c, (select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy
                                              and extract(month from p.start_date) = v_m));
  end loop;
  perform public.fiscal_year_close(c, v_fy);

  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31), 'by_branch', true));
  return next is(tests.rp_t(j, 'difference'), 0::numeric, 'after the close: assets = liabilities + equity');
  return next is(tests.rp_t(j, 'assets'), 223600::numeric, 'after the close: assets unchanged');
  return next is(tests.rp_t(j, 'equity'), 180100::numeric, 'after the close: equity unchanged');
  return next is(tests.rp_t(j, 'current_year_earnings'), 0::numeric, 'after the close: nothing computed (no double count)');
  return next is(tests.rp_r(j, '3212', 'balance'), 33100::numeric, 'after the close: the result sits in 3212');
  return next is(tests.rp_t(tests.rp_br(j, b1), 'difference'), 0::numeric, 'after the close: B1 balances on its own');
  return next is(tests.rp_t(tests.rp_br(j, b2), 'difference'), 0::numeric, 'after the close: B2 balances on its own');
  return next is(tests.rp_r(tests.rp_br(j, b1), '3212', 'balance'), 15500::numeric, 'B1 retained earnings');

  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 30)));
  return next is(tests.rp_t(j, 'difference'), 0::numeric, 'the day before the closing entry: balanced');
  return next is(tests.rp_t(j, 'current_year_earnings'), 33100::numeric, 'the day before: result still computed');
  return next is(tests.rp_r(j, '3212', 'balance'), null::numeric, 'the day before: nothing in 3212 yet');

  j := public.report_income_statement(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'by_branch', true));
  return next is(tests.rp_t(j, 'net_income'), 33100::numeric, 'income statement ignores the closing entry');
  return next is(tests.rp_t(tests.rp_br(j, b2), 'net_income'), 17600::numeric, '... per branch');

  j := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'trial balance balances with the closing entry');
  return next is(tests.rp_r(j, '4111', 'balance'), 0::numeric, 'trial balance: revenue is closed to zero');
  return next is(tests.rp_r(j, '4111', 'debit'), 50000::numeric, '... by a debit of 50000');

  perform tests.rp_e(c, b1, make_date(y + 1, 2, 1), '1111', '4111', 9);
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y + 1, 3, 1)));
  return next is(tests.rp_t(j, 'current_year_earnings'), 9::numeric, 'next year: only its own result is computed');
  return next is(tests.rp_r(j, '3212', 'balance'), 33100::numeric, 'next year: 3212 keeps the closed result');
  return next is(tests.rp_t(j, 'difference'), 0::numeric, 'next year: balanced');
  return next is(tests.rp_t(j, 'assets'), 223609::numeric, 'next year: assets 223609');
end $$;

-- ------------------------------------------------------------------ general ledger
create or replace function tests.test_reports_06_general_ledger()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp6@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  b2 uuid := (f ->> 'b2')::uuid; j jsonb; v_other jsonb := tests.acc_new_company('rp6x@x.test');
begin
  perform tests.set_claims((f ->> 'user')::uuid);
  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '1111'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(jsonb_array_length(j -> 'rows'), 5, '1111: five lines');
  return next is(array(select (r ->> 'balance')::numeric from jsonb_array_elements(j -> 'rows') r),
                 array[100000, 134500, 134000, 132000, 129000]::numeric[], 'running balance in date order');
  return next is(tests.rp_t(j, 'closing'), 129000::numeric, 'closing balance');
  return next is(tests.rp_t(j, 'debit'), 134500::numeric, 'total debit');
  return next is(tests.rp_t(j, 'credit'), 5500::numeric, 'total credit');
  return next is((j ->> 'opening_balance')::numeric, 0::numeric, 'opening 0');
  return next is(j -> 'account' ->> 'code', '1111', 'account block');
  return next is((j -> 'rows' -> 0 ->> 'number') is not null, true, 'rows carry the entry number');
  return next is(j -> 'rows' -> 0 ->> 'source_type', 'test', 'rows carry the source');

  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '1111'), 'from', tests.rp_d(y, 6, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is((j ->> 'opening_balance')::numeric, 100000::numeric, 'from Jun 1: opening 100000');
  return next is(jsonb_array_length(j -> 'rows'), 4, 'from Jun 1: four lines');
  return next is(tests.rp_t(j, 'closing'), 129000::numeric, 'from Jun 1: closing 129000');

  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '4111'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j, 'closing'), 50000::numeric, 'revenue account: credit-positive balance');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '5226'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(jsonb_array_length(j -> 'rows'), 2, 'reversed entry: original and reversal both listed');
  return next is(tests.rp_t(j, 'closing'), 0::numeric, '... net zero');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '11'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j, 'closing'), 224600::numeric, 'a group account lists every account under it');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '11'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31),
                                                          'branch_ids', jsonb_build_array(b2)));
  return next is(tests.rp_t(j, 'closing'), 67600::numeric, 'group 11 restricted to B2');

  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, '{}')$q$, c)) @> '[{"field":"account_id","code":"required"}]', 'account_id required');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, '{"account_id":"nope"}')$q$, c)) @> '[{"field":"account_id","code":"invalid"}]', 'account_id not a uuid');
  return next throws_ok(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, tests.acc_id((v_other ->> 'company')::uuid, 'cash')),
    'P0001', 'NOT_FOUND', 'an account of another company is NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ cash movement
create or replace function tests.test_reports_07_cash_movement()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp7@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int; j jsonb;
  v_bank text := (select code from public.accounts where id = (f ->> 'bank')::uuid);
begin
  j := public.report_cash_movement(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(jsonb_array_length(j -> 'rows'), 3, 'three boxes: main, B2 box and the bank');
  return next is(tests.rp_r(j, '1111', 'in'), 134500::numeric, 'main box in');
  return next is(tests.rp_r(j, '1111', 'out'), 5500::numeric, 'main box out');
  return next is(tests.rp_r(j, '1111', 'closing'), 129000::numeric, 'main box closing');
  return next is(tests.rp_r(j, v_bank, 'in'), 73000::numeric, 'bank in');
  return next is(tests.rp_r(j, v_bank, 'out'), 6150::numeric, 'bank out');
  return next is(tests.rp_r(j, v_bank, 'closing'), 66850::numeric, 'bank closing');
  return next is((select r ->> 'kind' from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = v_bank), 'bank', 'kind');
  return next is(tests.rp_t(j, 'opening'), 0::numeric, 'total opening');
  return next is(tests.rp_t(j, 'in'), 207500::numeric, 'total in');
  return next is(tests.rp_t(j, 'out'), 11650::numeric, 'total out');
  return next is(tests.rp_t(j, 'closing'), 195850::numeric, 'total closing');

  j := public.report_cash_movement(c, jsonb_build_object('from', tests.rp_d(y, 6, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_r(j, '1111', 'opening'), 100000::numeric, 'from Jun 1: main box opening');
  return next is(tests.rp_r(j, v_bank, 'opening'), 50000::numeric, 'from Jun 1: bank opening');
  return next is(tests.rp_t(j, 'opening'), 150000::numeric, 'from Jun 1: total opening');
  return next is(tests.rp_t(j, 'in'), 57500::numeric, 'from Jun 1: total in');
  return next is(tests.rp_t(j, 'closing'), 195850::numeric, 'from Jun 1: total closing');
  return next is(tests.rp_t(j, 'opening') + tests.rp_t(j, 'in') - tests.rp_t(j, 'out'), tests.rp_t(j, 'closing'), 'opening + in - out = closing');
end $$;

-- ------------------------------------------------------------------ tax
create or replace function tests.test_reports_08_tax()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp8@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  b1 uuid := (f ->> 'b1')::uuid; j jsonb; v_w text := jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31))::text;
begin
  j := public.report_tax(c, v_w::jsonb);
  return next is(tests.rp_t(j, 'output'), 4500::numeric, 'output tax 4500');
  return next is(tests.rp_t(j, 'input'), 750::numeric, 'input tax 750');
  return next is(tests.rp_t(j, 'net_payable'), 3750::numeric, 'net payable 3750');
  return next is(jsonb_array_length(j -> 'rows'), 2, 'two accounts: 2131 and 1154');
  return next is((select r ->> 'kind' from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '2131'), 'output', '2131 is output');
  return next is((select r ->> 'kind' from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '1154'), 'input', '1154 is input');

  -- a tax with its own output account
  perform public.tax_upsert(c, jsonb_build_object('name_ar', 'ضريبة خاصة', 'rate', 15, 'account_out', tests.rp_acc(c, '2132')));
  perform tests.rp_e(c, b1, make_date(y, 6, 20), '1111', '2132', 100);
  j := public.report_tax(c, v_w::jsonb);
  return next is(tests.rp_t(j, 'output'), 4600::numeric, 'taxes.account_out is included in the output tax');
  return next is(tests.rp_t(j, 'net_payable'), 3850::numeric, 'net payable follows');
  return next is(jsonb_array_length(j -> 'rows'), 3, 'three accounts');
  j := public.report_tax(c, jsonb_build_object('from', tests.rp_d(y, 7, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j, 'net_payable'), 0::numeric, 'window without tax postings: zero');
  j := public.report_tax(c, jsonb_build_object('from', tests.rp_d(y, 6, 17), 'to', tests.rp_d(y, 6, 17)));
  return next is(tests.rp_t(j, 'input'), 750::numeric, 'single-day window');
  return next is(tests.rp_t(j, 'output'), 0::numeric, 'single-day window: no output');
end $$;

-- ------------------------------------------------------------------ exchange differences
create or replace function tests.test_reports_09_fx_differences()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp9@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int; j jsonb;
begin
  j := public.report_fx_differences(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(tests.rp_t(j, 'fx_gain'), 1000::numeric, 'gain 1000');
  return next is(tests.rp_t(j, 'fx_loss'), 400::numeric, 'loss 400');
  return next is(tests.rp_t(j, 'net'), 600::numeric, 'net 600');
  return next is(jsonb_array_length(j -> 'rows'), 2, 'two rows');
  return next is((select r ->> 'key' from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '4211'), 'fx_gain', '4211 is fx_gain');
  return next is((select r ->> 'key' from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '5511'), 'fx_loss', '5511 is fx_loss');
  j := public.report_fx_differences(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 8, 31)));
  return next is(tests.rp_t(j, 'net'), 0::numeric, 'window before the postings: zero');
  return next is(jsonb_array_length(j -> 'rows'), 2, '... both rows still listed');
end $$;

-- ------------------------------------------------------------------ OPENING_NOT_ZERO
create or replace function tests.test_reports_10_opening_warning()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('rp10@x.test'); c uuid := (r ->> 'company')::uuid; y int := extract(year from tests.jv_today())::int;
  r2 jsonb := tests.acc_new_company('rp10b@x.test'); c2 uuid := (r2 ->> 'company')::uuid; j jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform public.opening_balances_apply(c, jsonb_build_array(tests.ob_row('1111', 'debit', 1000), tests.ob_row('3111', 'credit', 400)));
  j := public.report_trial_balance(c, jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(j -> 'warnings' -> 0 ->> 'code', 'OPENING_NOT_ZERO', 'trial balance warns');
  return next is((j -> 'warnings' -> 0 ->> 'balance')::numeric, -600::numeric, '... balance (debit - credit) -600');
  return next is(j -> 'warnings' -> 0 ->> 'side', 'credit', '... side credit');
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'the trial balance still balances');
  j := public.report_balance_sheet(c, jsonb_build_object('as_of', tests.rp_d(y, 12, 31)));
  return next is(j -> 'warnings' -> 0 ->> 'code', 'OPENING_NOT_ZERO', 'balance sheet warns');
  return next is((j -> 'warnings' -> 0 ->> 'balance')::numeric, -600::numeric, '... same balance');
  return next is(tests.rp_t(j, 'assets'), 1000::numeric, 'assets 1000');
  return next is(tests.rp_t(j, 'equity'), 1000::numeric, 'equity 1000 (400 + 600 in 3214)');
  return next is(tests.rp_t(j, 'difference'), 0::numeric, 'balanced');

  perform tests.set_claims((r2 ->> 'user')::uuid);
  perform public.opening_balances_apply(c2, jsonb_build_array(tests.ob_row('1111', 'debit', 1000), tests.ob_row('3111', 'credit', 1000)));
  j := public.report_balance_sheet(c2, jsonb_build_object('as_of', tests.rp_d(y, 12, 31)));
  return next is(jsonb_array_length(j -> 'warnings'), 0, 'a balanced opening: no warning');
end $$;

-- ------------------------------------------------------------------ general ledger paging (fix round 1)
create or replace function tests.rp_pages(p_c uuid, p_acc uuid, p_from text, p_to text, p_limit int)
returns jsonb language plpgsql as $$
declare
  j jsonb; v_after jsonb; n int := 0; v_ids text[] := '{}'; v_chain boolean := true; v_prev numeric; v_first numeric;
  v_f jsonb; v_max int := 0;
begin
  loop
    v_f := jsonb_build_object('account_id', p_acc, 'from', p_from, 'to', p_to, 'limit', p_limit);
    if v_after is not null then
      v_f := v_f || jsonb_build_object('after', v_after);
    end if;
    j := public.report_general_ledger(p_c, v_f);
    n := n + 1;
    if n = 1 then
      v_first := (j ->> 'opening_balance')::numeric;
    elsif (j ->> 'opening_balance')::numeric <> v_prev then
      v_chain := false;
    end if;
    v_max := greatest(v_max, jsonb_array_length(j -> 'rows'));
    v_ids := v_ids || array(select (r ->> 'entry_id') || ':' || (r ->> 'line_no') from jsonb_array_elements(j -> 'rows') r);
    v_prev := (j ->> 'closing_balance')::numeric;
    v_after := j -> 'next';
    exit when v_after is null or jsonb_typeof(v_after) = 'null' or n >= 100;
  end loop;
  return jsonb_build_object('pages', n, 'ids', to_jsonb(v_ids), 'chain', v_chain, 'first_open', v_first, 'last_close', v_prev, 'max_rows', v_max);
end $$;

create or replace function tests.test_reports_12_general_ledger_paging()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('rp12@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int;
  v_g uuid; p jsonb; u jsonb; j jsonb;
begin
  v_g := tests.rp_acc(c, '11');
  u := public.report_general_ledger(c, jsonb_build_object('account_id', v_g, 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'limit', 500));
  return next is(jsonb_array_length(u -> 'rows'), 13, 'unpaged: 13 lines under group 11');
  return next is(u -> 'next', 'null'::jsonb, 'last page: next is null');
  return next is((u ->> 'limit')::int, 500, 'echoes the limit');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', v_g, 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is((j ->> 'limit')::int, 200, 'default limit 200');

  p := tests.rp_pages(c, v_g, tests.rp_d(y, 1, 1), tests.rp_d(y, 12, 31), 3);
  return next is((p ->> 'pages')::int, 5, 'limit 3: five pages');
  return next is((p ->> 'max_rows')::int, 3, 'no page above the limit');
  return next is((p ->> 'chain')::boolean, true, 'closing of page n = opening of page n+1');
  return next is(p -> 'ids', (select jsonb_agg((r ->> 'entry_id') || ':' || (r ->> 'line_no') order by ord)
                                from jsonb_array_elements(u -> 'rows') with ordinality t(r, ord)), 'concatenated pages = the unpaged rows, in order');
  return next is((select count(distinct x)::int from jsonb_array_elements_text(p -> 'ids') x), 13, 'no row repeated');
  return next is((p ->> 'last_close')::numeric, 224600::numeric, 'last page closes at the whole-range balance');
  return next is((p ->> 'first_open')::numeric, 0::numeric, 'first page opens at 0');

  p := tests.rp_pages(c, v_g, tests.rp_d(y, 1, 1), tests.rp_d(y, 12, 31), 1);
  return next is((p ->> 'pages')::int, 13, 'limit 1: thirteen pages (cuts between lines of the same date)');
  return next is((p ->> 'chain')::boolean, true, 'limit 1: pages chain');
  return next is(p -> 'ids', (select jsonb_agg((r ->> 'entry_id') || ':' || (r ->> 'line_no') order by ord)
                                from jsonb_array_elements(u -> 'rows') with ordinality t(r, ord)), 'limit 1: nothing skipped, nothing repeated');

  p := tests.rp_pages(c, v_g, tests.rp_d(y, 6, 1), tests.rp_d(y, 12, 31), 4);
  return next is((p ->> 'first_open')::numeric, 190000::numeric, 'from Jun 1: first page opens with the history before `from`');
  return next is((p ->> 'chain')::boolean, true, 'from Jun 1: pages chain');
  return next is((p ->> 'last_close')::numeric, 224600::numeric, 'from Jun 1: closing');

  -- page figures and whole-range totals
  j := public.report_general_ledger(c, jsonb_build_object('account_id', v_g, 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'limit', 2));
  return next is(jsonb_array_length(j -> 'rows'), 2, 'limit 2: two rows');
  return next is(j -> 'next' ->> 'number', j -> 'rows' -> 1 ->> 'number', 'next = the last row of the page');
  return next is((j -> 'rows' -> 1 ->> 'balance')::numeric, (j ->> 'closing_balance')::numeric, 'last row balance = page closing');
  return next is(tests.rp_t(j, 'closing'), 224600::numeric, 'totals cover the whole range, not the page');
  return next is(tests.rp_t(j, 'opening'), 0::numeric, 'totals.opening = before from');

  -- validation
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'limit', 0))$q$, c, v_g)) @> '[{"field":"limit","code":"invalid"}]', 'limit 0');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'limit', 501))$q$, c, v_g)) @> '[{"field":"limit","code":"invalid"}]', 'limit 501');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'limit', 1.5))$q$, c, v_g)) @> '[{"field":"limit","code":"invalid"}]', 'limit 1.5');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'limit', 'x'))$q$, c, v_g)) @> '[{"field":"limit","code":"invalid"}]', 'limit as a string');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'after', 'x'))$q$, c, v_g)) @> '[{"field":"after","code":"invalid"}]', 'cursor not an object');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'after', '{"entry_date":"x","number":"a","line_no":1}'::jsonb))$q$, c, v_g)) @> '[{"field":"after","code":"invalid"}]', 'cursor with a bad date');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'after', '{"entry_date":"2026-01-01","number":"a"}'::jsonb))$q$, c, v_g)) @> '[{"field":"after","code":"invalid"}]', 'cursor without line_no');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'after', '{"entry_date":"2026-01-01","number":5,"line_no":1}'::jsonb))$q$, c, v_g)) @> '[{"field":"after","code":"invalid"}]', 'cursor number not a string');
  return next ok(tests.acc_err(format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'after', '{"entry_date":"2026-01-01","number":"a","line_no":0}'::jsonb))$q$, c, v_g)) @> '[{"field":"after","code":"invalid"}]', 'cursor line_no 0');
end $$;

-- ------------------------------------------------------------------ foreign-currency balances (fix round 1)
create or replace function tests.test_reports_13_currency_balances()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('rp13@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  y int := extract(year from tests.jv_today())::int; v jsonb; v_box uuid; v_acc uuid; v_code text; j jsonb; v_row jsonb;
  v_w text := jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31))::text;
begin
  perform public.exchange_rate_set(c, 'USD', 2500);
  v := public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', b, 'currency', 'USD', 'name', 'خزينة الدولار'));
  v_box := (v ->> 'id')::uuid; v_acc := (v ->> 'account_id')::uuid;
  select code into v_code from public.accounts where id = v_acc;
  perform public.voucher_post(c, (public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box,
    'counter_account_id', tests.rp_acc(c, '4213'), 'amount', 100, 'note', 'استلام')) ->> 'id')::uuid);
  perform public.exchange_rate_set(c, 'USD', 2600);
  perform public.voucher_post(c, (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', v_box,
    'counter_account_id', tests.rp_acc(c, '5222'), 'amount', 40, 'note', 'دفع')) ->> 'id')::uuid);

  j := public.report_cash_movement(c, v_w::jsonb);
  select x into v_row from jsonb_array_elements(j -> 'rows') x where x ->> 'code' = v_code;
  return next is(v_row ->> 'currency', 'USD', 'USD box');
  return next is(v_row ->> 'base_currency', 'SDG', 'base figures are labelled SDG');
  return next is((v_row ->> 'in')::numeric, 250000::numeric, 'base in: 100 x 2500');
  return next is((v_row ->> 'out')::numeric, 104000::numeric, 'base out: 40 x 2600 (the posted rate)');
  return next is((v_row ->> 'closing')::numeric, 146000::numeric, 'base closing 146000');
  return next is((v_row -> 'currency_amounts' ->> 'in')::numeric, 100::numeric, 'currency in 100');
  return next is((v_row -> 'currency_amounts' ->> 'out')::numeric, 40::numeric, 'currency out 40');
  return next is((v_row -> 'currency_amounts' ->> 'opening')::numeric, 0::numeric, 'currency opening 0');
  return next is((v_row -> 'currency_amounts' ->> 'closing')::numeric, 60::numeric, 'currency closing 60');
  return next is(v_row -> 'currency_amounts' ->> 'currency', 'USD', 'currency_amounts names the currency');
  return next is((select x -> 'currency_amounts' from jsonb_array_elements(j -> 'rows') x where x ->> 'code' = '1111'), null::jsonb, 'an SDG box has no currency_amounts');
  return next is(tests.rp_t(j, 'closing'), 146000::numeric, 'totals stay in SDG');
  -- the opening of a later window, in currency
  j := public.report_cash_movement(c, jsonb_build_object('from', tests.rp_d(y, 12, 31), 'to', tests.rp_d(y, 12, 31)));
  select x into v_row from jsonb_array_elements(j -> 'rows') x where x ->> 'code' = v_code;
  return next ok((v_row -> 'currency_amounts' ->> 'opening')::numeric in (0, 60), 'currency opening is computed before `from`');

  j := public.report_general_ledger(c, jsonb_build_object('account_id', v_acc, 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(j ->> 'currency', 'USD', 'ledger of a USD account names the currency');
  return next is(array(select (x ->> 'amount_currency')::numeric from jsonb_array_elements(j -> 'rows') x), array[100, 40]::numeric[], 'rows carry amount_currency');
  return next is(array(select (x ->> 'balance_currency')::numeric from jsonb_array_elements(j -> 'rows') x), array[100, 60]::numeric[], 'running balance in currency');
  return next is(array(select (x ->> 'balance')::numeric from jsonb_array_elements(j -> 'rows') x), array[250000, 146000]::numeric[], 'running balance in SDG at the posted rates');
  return next is((j ->> 'opening_balance_currency')::numeric, 0::numeric, 'page opening in currency');
  return next is((j ->> 'closing_balance_currency')::numeric, 60::numeric, 'page closing in currency');
  return next is((j -> 'totals' ->> 'closing_currency')::numeric, 60::numeric, 'totals.closing_currency');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', v_acc, 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'limit', 1));
  return next is((j ->> 'closing_balance_currency')::numeric, 100::numeric, 'page 1 closing in currency');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', v_acc, 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31), 'limit', 1,
                                                          'after', j -> 'next'));
  return next is((j ->> 'opening_balance_currency')::numeric, 100::numeric, 'page 2 opens at page 1''s currency closing');
  return next is((j ->> 'opening_balance')::numeric, 250000::numeric, 'page 2 opens at page 1''s SDG closing');
  return next is((j ->> 'closing_balance_currency')::numeric, 60::numeric, 'page 2 closing in currency');
  j := public.report_general_ledger(c, jsonb_build_object('account_id', tests.rp_acc(c, '1111'), 'from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)));
  return next is(j ? 'currency', false, 'an SDG account has no currency block');
end $$;

-- ------------------------------------------------------------------ grants and declaration
create or replace function tests.test_reports_11_grants()
returns setof text language plpgsql as $$
declare v_n text;
begin
  foreach v_n in array array['report_trial_balance', 'report_general_ledger', 'report_income_statement', 'report_balance_sheet',
                             'report_cash_movement', 'report_tax', 'report_fx_differences', 'report_interbranch'] loop
    return next ok(has_function_privilege('authenticated', format('public.%I(uuid, jsonb)', v_n), 'execute')
                   and not has_function_privilege('anon', format('public.%I(uuid, jsonb)', v_n), 'execute'), v_n || ': authenticated only');
    return next is((select p.provolatile::text from pg_proc p where p.oid = to_regprocedure(format('public.%I(uuid, jsonb)', v_n))), 'v',
      v_n || ' is volatile (rate-limited rpc:report_*, invariant 13)');
    return next ok((select p.prosecdef and position('search_path=""' in array_to_string(p.proconfig, ',')) > 0
                      from pg_proc p where p.oid = to_regprocedure(format('public.%I(uuid, jsonb)', v_n))), v_n || ' security definer, search_path pinned');
    return next ok((select 'statement_timeout=15s' = any (p.proconfig) from pg_proc p where p.oid = to_regprocedure(format('public.%I(uuid, jsonb)', v_n))),
      v_n || ': statement_timeout = 15s in the function SET clause');
  end loop;
  return next ok(not has_function_privilege('authenticated', 'private.report_statement(uuid, text, uuid[], date, date, int, boolean)', 'execute')
                 and not has_function_privilege('authenticated', 'private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean)', 'execute')
                 and not has_function_privilege('authenticated', 'private.report_args(uuid, uuid, jsonb, text)', 'execute'), 'private helpers are not executable');
end $$;
