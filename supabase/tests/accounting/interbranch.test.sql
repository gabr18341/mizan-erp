-- T002 Task 7b: the inter-branch current account (1155, system key interbranch).
-- The engine (private.post_journal) adds balancing lines on 1155 so that every branch nets to zero inside every entry;
-- journal_lines.counterparty_branch_id names the other branch; reports present 1155 per branch / consolidated and
-- report_interbranch reconciles the pairs.
-- Uses tests.acc_* (accounts.test.sql), tests.jv_* (journals.test.sql), tests.vc_* (vouchers.test.sql), tests.rp_*
-- (reports.test.sql), tests.ob_* (taxes_opening.test.sql) and tests.fp_* (periods.test.sql); all helper functions are
-- created before any test runs. Helpers here are plpgsql so the file loads before the column exists (RED run).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the lines of an entry, "code:D|C:amount:branch[>counterparty]" in line order; p_only_ib = only the 1155 lines
create or replace function tests.ib_lines(p_entry uuid, p_only_ib boolean default false)
returns text language plpgsql as $$
begin
  return (select coalesce(string_agg(a.code || ':' || case when l.debit > 0 then 'D' else 'C' end || ':'
                  || trim(trailing '.' from trim(trailing '0' from (l.debit + l.credit)::text)) || ':' || b.code
                  || coalesce('>' || cb.code, ''), ' ' order by l.line_no), '')
            from public.journal_lines l
            join public.accounts a on a.id = l.account_id
            join public.branches b on b.id = l.branch_id
            left join public.branches cb on cb.id = l.counterparty_branch_id
           where l.entry_id = p_entry and (not p_only_ib or a.system_key = 'interbranch'));
end $$;

-- the same, as a sorted set (for checks that do not depend on the order of random branch ids)
create or replace function tests.ib_set(p_entry uuid)
returns text[] language plpgsql as $$
begin
  return array(select x from unnest(string_to_array(tests.ib_lines(p_entry, true), ' ')) x order by x collate "C");
end $$;

-- how many branches of an entry do not net to zero (must always be 0)
create or replace function tests.ib_unbalanced(p_entry uuid)
returns int language plpgsql as $$
begin
  return (select count(*)::int from (select l.branch_id from public.journal_lines l where l.entry_id = p_entry
                                      group by l.branch_id having sum(l.debit) <> sum(l.credit)) x);
end $$;

create or replace function tests.ib_count(p_entry uuid)
returns int language plpgsql as $$
begin
  return (select count(*)::int from public.journal_lines l where l.entry_id = p_entry);
end $$;

-- a branch with a chosen id (as postgres)
create or replace function tests.ib_branch(p_company uuid, p_code text, p_id uuid)
returns uuid language plpgsql as $$
begin
  insert into public.branches (id, company_id, code, name_ar) values (p_id, p_company, p_code, 'فرع ' || p_code);
  return p_id;
end $$;

-- company with branches MAIN (a), B and C (branch_upsert: each gets its cash box); claims = the owner.
-- {user, company, a, b, c, boxa, boxb, ib (1155 id)}
create or replace function tests.ib_fixture(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company(p_email); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  a uuid := (r ->> 'branch')::uuid; b uuid; bc uuid;
begin
  perform tests.set_claims(u);
  b := (public.branch_upsert(c, '{"code":"B","name_ar":"فرع ب"}'::jsonb) ->> 'id')::uuid;
  bc := (public.branch_upsert(c, '{"code":"C","name_ar":"فرع ج"}'::jsonb) ->> 'id')::uuid;
  return jsonb_build_object('user', u, 'company', c, 'a', a, 'b', b, 'c', bc,
    'boxa', (select id from public.cash_accounts where company_id = c and branch_id = a),
    'boxb', (select id from public.cash_accounts where company_id = c and branch_id = b),
    'ib', tests.acc_id(c, 'interbranch'));
end $$;

-- ------------------------------------------------------------------ the account itself
create or replace function tests.test_interbranch_01_account_and_schema()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib1@x.test'); c uuid := (f ->> 'company')::uuid; v_acc public.accounts;
begin
  select * into v_acc from public.accounts where company_id = c and system_key = 'interbranch';
  return next is(v_acc.code, '1155', 'interbranch is 1155');
  return next is((select code from public.accounts where id = v_acc.parent_id), '115', 'under 115');
  return next is(v_acc.type || ':' || v_acc.normal_balance || ':' || v_acc.is_group::text, 'asset:debit:false', 'asset, debit, leaf');
  return next is((select count(*)::int from public.account_mappings where company_id = c and key = 'interbranch' and branch_id is null
                   and account_id = v_acc.id), 1, 'default company mapping interbranch -> 1155');
  return next is((select count(*)::int from pg_attribute where attrelid = 'public.journal_lines'::regclass
                   and attname = 'counterparty_branch_id' and not attisdropped), 1, 'journal_lines.counterparty_branch_id exists');
  return next is((select count(*)::int from pg_indexes where schemaname = 'public' and tablename = 'journal_lines'
                   and indexdef like '%(company_id, counterparty_branch_id%'), 1, 'index (company_id, counterparty_branch_id)');
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.journal_lines'::regclass and contype = 'f'
                   and pg_get_constraintdef(oid) like '%(company_id, counterparty_branch_id)%branches%'), 1,
    'FK (company_id, counterparty_branch_id) -> branches');
end $$;

-- ------------------------------------------------------------------ an inter-branch transfer voucher (owner condition 2)
create or replace function tests.test_interbranch_02_transfer_voucher()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib2@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid; b uuid := (f ->> 'b')::uuid;
  ib uuid := (f ->> 'ib')::uuid; v uuid; e uuid; rv uuid;
begin
  v := tests.vc_post(c, jsonb_build_object('type', 'transfer', 'cash_account_id', f ->> 'boxa', 'to_cash_account_id', f ->> 'boxb', 'amount', 100));
  select journal_entry_id into e from public.vouchers where id = v;
  return next is(tests.ib_count(e), 4, 'transfer entry: two box lines + two 1155 lines');
  return next is(tests.ib_lines(e, true), '1155:C:100:B>MAIN 1155:D:100:MAIN>B',
    'B (debited box) owes MAIN: Cr 1155 on B toward MAIN; MAIN is owed by B: Dr 1155 on MAIN toward B');
  return next is((select count(*)::int from public.journal_lines where entry_id = e and account_id = ib and memo is null
                   and currency = 'SDG' and exchange_rate = 1 and amount_currency = debit + credit), 2, '1155 lines: SDG, rate 1, no memo');
  return next is((select line_no from public.journal_lines where entry_id = e and account_id = ib order by line_no limit 1), 3,
    'the 1155 lines come after the document lines');
  return next is(tests.ib_unbalanced(e), 0, 'every branch nets to zero inside the entry');
  return next is((select sum(debit) - sum(credit) from public.journal_lines where entry_id = e), 0::numeric, 'the entry balances in total');
  return next is(tests.jv_bal(c, ib), 0::numeric, 'company balance of 1155 is zero');
  return next is(tests.jv_bal(c, ib, a), 100::numeric, 'MAIN: 1155 debit 100');
  return next is(tests.jv_bal(c, ib, b), -100::numeric, 'B: 1155 credit 100');

  perform public.voucher_cancel(c, v, 'تراجع');
  select id into rv from public.journal_entries where reversal_of = e;
  return next is(tests.ib_count(rv), 4, 'the reversal mirrors the four lines, nothing added');
  return next is(tests.ib_lines(rv, true), '1155:D:100:B>MAIN 1155:C:100:MAIN>B', 'the reversal keeps branches and counterparties');
  return next is(tests.ib_unbalanced(rv), 0, 'the reversal nets to zero per branch');
  return next is(tests.jv_bal(c, ib, a), 0::numeric, 'after cancel: MAIN 1155 is zero');
  return next is(tests.jv_bal(c, ib, b), 0::numeric, 'after cancel: B 1155 is zero');
end $$;

-- ------------------------------------------------------------------ manual entries (owner condition 2)
create or replace function tests.test_interbranch_03_manual_entries()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib3@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid; b uuid := (f ->> 'b')::uuid;
  ib uuid := (f ->> 'ib')::uuid; v_cash uuid := tests.rp_acc(c, '1112');  -- not a box: lines on other branches (I4) v_rent uuid := tests.rp_acc(c, '5221');
  v_id uuid; v_x uuid; v_rev jsonb; e uuid;
begin
  -- does not balance per branch: B +100, MAIN -100
  v_id := (public.journal_save_draft(c, jsonb_build_object('branch_id', a, 'entry_date', tests.jv_today(), 'lines', jsonb_build_array(
            tests.jv_line(v_rent, 'debit', 100, jsonb_build_object('branch_id', b)), tests.jv_line(v_cash, 'credit', 100)))) ->> 'id')::uuid;
  perform public.journal_post(c, v_id);
  v_x := v_id;
  return next is(tests.ib_lines(v_id), '5221:D:100:B 1112:C:100:MAIN 1155:C:100:B>MAIN 1155:D:100:MAIN>B',
    'manual entry across branches: 1155 lines added');
  return next is(tests.ib_unbalanced(v_id), 0, 'each branch nets to zero');

  -- already balanced per branch: no 1155 line
  v_id := (public.journal_save_draft(c, jsonb_build_object('branch_id', a, 'entry_date', tests.jv_today(), 'lines', jsonb_build_array(
            tests.jv_line(v_rent, 'debit', 50, jsonb_build_object('branch_id', b)), tests.jv_line(v_cash, 'credit', 50, jsonb_build_object('branch_id', b)),
            tests.jv_line(v_rent, 'debit', 30), tests.jv_line(v_cash, 'credit', 30)))) ->> 'id')::uuid;
  perform public.journal_post(c, v_id);
  return next is(tests.ib_count(v_id), 4, 'two branches, each balanced: no line added');
  return next is(tests.ib_lines(v_id, true), '', 'no 1155 line');

  -- one branch: no 1155 line
  e := tests.jv_post(c, jsonb_build_array(tests.jv_line(v_rent, 'debit', 10), tests.jv_line(v_cash, 'credit', 10)));
  return next is(tests.ib_count(e), 2, 'single-branch entry: two lines');

  -- reversal of the cross-branch manual entry
  v_rev := public.journal_reverse(c, v_x, 'خطأ');
  e := (v_rev ->> 'id')::uuid;
  return next is(tests.ib_lines(e), '5221:C:100:B 1112:D:100:MAIN 1155:D:100:B>MAIN 1155:C:100:MAIN>B',
    'journal_reverse mirrors the 1155 lines with their counterparty and adds none');
  return next is(tests.jv_bal(c, ib, a), 0::numeric, 'MAIN 1155 back to zero');
  return next is(tests.jv_bal(c, ib, b), 0::numeric, 'B 1155 back to zero');

  -- a foreign-currency entry whose rounding line lands on the entry branch
  perform public.exchange_rate_set(c, 'USD', 2650);
  e := tests.jv_post(c, jsonb_build_array(
         tests.jv_line(v_rent, 'debit', 33.335, jsonb_build_object('currency', 'USD', 'branch_id', b)),
         tests.jv_line(v_cash, 'credit', 88338)));
  return next is(tests.ib_lines(e), '5221:D:88337.75:B 1112:C:88338:MAIN 5515:D:0.25:MAIN 1155:C:88337.75:B>MAIN 1155:D:88337.75:MAIN>B',
    'USD: the rounding line is on the entry branch, then 1155 settles each branch');
  return next is(tests.ib_unbalanced(e), 0, 'USD entry: each branch nets to zero');
  return next is((select sum(debit) - sum(credit) from public.journal_lines where entry_id = e), 0::numeric, 'USD entry balances in total');
end $$;

-- ------------------------------------------------------------------ pairing: deterministic greedy settlement
create or replace function tests.test_interbranch_04_pairing()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib4@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid;
  b uuid := (f ->> 'b')::uuid; bc uuid := (f ->> 'c')::uuid;
  v_cash uuid := tests.rp_acc(c, '1112');  -- not a box: lines on other branches (I4) v_rent uuid := tests.rp_acc(c, '5221');
  p1 uuid; p2 uuid; n1 uuid; n2 uuid; e uuid; e2 uuid; v_lines jsonb;
begin
  -- MAIN +100, B -60, C -40
  e := tests.jv_post(c, jsonb_build_array(tests.jv_line(v_rent, 'debit', 100),
         tests.jv_line(v_cash, 'credit', 60, jsonb_build_object('branch_id', b)),
         tests.jv_line(v_cash, 'credit', 40, jsonb_build_object('branch_id', bc))));
  return next is(tests.ib_count(e), 7, 'three lines + two pairs');
  return next is(tests.ib_set(e), array['1155:C:40:MAIN>C', '1155:C:60:MAIN>B', '1155:D:40:C>MAIN', '1155:D:60:B>MAIN'],
    'pairs MAIN-B 60 and MAIN-C 40');
  return next is(tests.ib_unbalanced(e), 0, 'every branch nets to zero');

  -- two creditors and two debtors with known ids: P1 +70, P2 +30, N1 -50, N2 -50
  p1 := tests.ib_branch(c, 'P1', '00000000-0000-4000-8000-0000000000a1');
  p2 := tests.ib_branch(c, 'P2', '00000000-0000-4000-8000-0000000000a2');
  n1 := tests.ib_branch(c, 'N1', '00000000-0000-4000-8000-0000000000a3');
  n2 := tests.ib_branch(c, 'N2', '00000000-0000-4000-8000-0000000000a4');
  v_lines := jsonb_build_array(
    tests.jv_line(v_rent, 'debit', 70, jsonb_build_object('branch_id', p1)), tests.jv_line(v_rent, 'debit', 30, jsonb_build_object('branch_id', p2)),
    tests.jv_line(v_cash, 'credit', 50, jsonb_build_object('branch_id', n1)), tests.jv_line(v_cash, 'credit', 50, jsonb_build_object('branch_id', n2)));
  e := tests.jv_post(c, v_lines);
  return next is(tests.ib_lines(e, true),
    '1155:C:50:P1>N1 1155:D:50:N1>P1 1155:C:20:P1>N2 1155:D:20:N2>P1 1155:C:30:P2>N2 1155:D:30:N2>P2',
    'greedy settlement by branch id: P1-N1 50, P1-N2 20, P2-N2 30');
  e2 := tests.jv_post(c, (select jsonb_agg(x order by n desc) from jsonb_array_elements(v_lines) with ordinality t(x, n)));
  return next is(tests.ib_lines(e2, true), tests.ib_lines(e, true), 'the same pairs whatever the order of the input lines');
  return next is(tests.ib_unbalanced(e), 0, 'four branches: each nets to zero');
end $$;

-- ------------------------------------------------------------------ the added lines count toward the 1000-line cap
create or replace function tests.test_interbranch_05_line_cap()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib5@x.test'); c uuid := (f ->> 'company')::uuid; b uuid := (f ->> 'b')::uuid;
  v_cash uuid := tests.rp_acc(c, '1112');  -- not a box: lines on other branches (I4) v_sales uuid := tests.acc_id(c, 'sales'); e uuid; v_l998 jsonb; v_l999 jsonb;
begin
  v_l998 := jsonb_build_array(tests.jv_line(v_cash, 'debit', 997, jsonb_build_object('branch_id', b)))
            || (select jsonb_agg(tests.jv_line(v_sales, 'credit', 1)) from generate_series(1, 997));
  v_l999 := jsonb_build_array(tests.jv_line(v_cash, 'debit', 998, jsonb_build_object('branch_id', b)))
            || (select jsonb_agg(tests.jv_line(v_sales, 'credit', 1)) from generate_series(1, 998));
  e := tests.jv_post(c, v_l998);
  return next is(tests.ib_count(e), 1000, '998 lines + 2 inter-branch lines = 1000: posted');
  return next ok(tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, c, v_l999)) @> '[{"field":"lines","code":"too_many_lines","max":1000}]',
    '999 lines + 2 inter-branch lines > 1000 => VALIDATION_FAILED lines/too_many_lines');
end $$;

-- ------------------------------------------------------------------ system account: no manual line (owner condition 1)
create or replace function tests.test_interbranch_06_system_only()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib6@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid; b uuid := (f ->> 'b')::uuid;
  ib uuid := (f ->> 'ib')::uuid; v_cash uuid := tests.acc_id(c, 'cash'); v_sales uuid := tests.acc_id(c, 'sales');
  v_id uuid; e uuid;
begin
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, c, jsonb_build_object('branch_id', a,
      'entry_date', tests.jv_today(), 'lines', jsonb_build_array(tests.jv_line(ib, 'debit', 5), tests.jv_line(v_sales, 'credit', 5)))))
    @> '[{"field":"account_id","code":"system_only","line":1}]', 'save_draft: a line on 1155 => system_only');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, c, jsonb_build_object('branch_id', a,
      'entry_date', tests.jv_today(), 'lines', jsonb_build_array(jsonb_build_object('account_key', 'interbranch', 'debit', 5), tests.jv_line(v_sales, 'credit', 5)))))
    @> '[{"field":"account_id","code":"system_only","line":1}]', 'save_draft: account_key interbranch => system_only');
  -- a draft that holds such a line anyway (written behind the RPC) is refused at post by the engine
  v_id := (public.journal_save_draft(c, jsonb_build_object('branch_id', a, 'entry_date', tests.jv_today(),
            'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 5), tests.jv_line(v_sales, 'credit', 5)))) ->> 'id')::uuid;
  update public.journal_entries set draft_lines = jsonb_build_array(tests.jv_line(ib, 'debit', 5), tests.jv_line(v_sales, 'credit', 5)) where id = v_id;
  return next ok(tests.acc_err(format($q$select public.journal_post(%L, %L)$q$, c, v_id)) @> '[{"field":"account_id","code":"system_only","line":1}]',
    'journal_post: a line on 1155 => system_only');
  return next ok(tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, c,
      jsonb_build_array(tests.jv_line(ib, 'debit', 5, jsonb_build_object('branch_id', b)), tests.jv_line(v_sales, 'credit', 5))))
    @> '[{"field":"account_id","code":"system_only","line":1}]', 'the engine refuses a module line on 1155');
  return next ok(tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, c,
      jsonb_build_array(tests.jv_line(v_cash, 'debit', 5, jsonb_build_object('counterparty_branch_id', b)), tests.jv_line(v_sales, 'credit', 5))))
    @> '[{"field":"counterparty_branch_id","code":"not_allowed","line":1}]', 'only the engine sets counterparty_branch_id');

  -- opening balances: a row on 1155 is a row error
  return next is(tests.ob_errs(tests.ob_validate(c, jsonb_build_array(tests.ob_row('1155', 'debit', 5), tests.ob_row('3111', 'credit', 5)))),
    '1:account:not_allowed', 'opening row on 1155 => row error');

  -- mappings: interbranch stays on 1155 and 1155 serves no other key
  return next ok(tests.acc_err(format($q$select public.account_mapping_set(%L, 'interbranch', %L)$q$, c, tests.rp_acc(c, '1152')))
    @> '[{"field":"account_id","code":"system_only"}]', 'interbranch cannot be remapped to another account');
  return next ok(tests.acc_err(format($q$select public.account_mapping_set(%L, 'cash', %L, %L)$q$, c, ib, b))
    @> '[{"field":"account_id","code":"system_only"}]', '1155 cannot be mapped to another key');

  -- the table itself: counterparty exactly on the interbranch account, never the line's own branch
  e := gen_random_uuid();
  insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
  values (e, c, a, tests.jv_today(), 'T-IB6', 'posted', 'test', e, now());
  return next throws_ok(format($q$insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date,
      debit, credit, currency, amount_currency, exchange_rate) values (%L, %L, 1, %L, %L, %L, 5, 0, 'SDG', 5, 1)$q$, c, e, ib, a, tests.jv_today()),
    'P0001', 'VALIDATION_FAILED', 'a 1155 line without counterparty is refused by the table');
  return next throws_ok(format($q$insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date,
      debit, credit, currency, amount_currency, exchange_rate, counterparty_branch_id) values (%L, %L, 1, %L, %L, %L, 5, 0, 'SDG', 5, 1, %L)$q$,
      c, e, v_cash, a, tests.jv_today(), b),
    'P0001', 'VALIDATION_FAILED', 'a counterparty on another account is refused by the table');
  return next throws_ok(format($q$insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date,
      debit, credit, currency, amount_currency, exchange_rate, counterparty_branch_id) values (%L, %L, 1, %L, %L, %L, 5, 0, 'SDG', 5, 1, %L)$q$,
      c, e, ib, a, tests.jv_today(), a),
    '23514', null, 'the counterparty is never the line''s own branch');
end $$;

-- ------------------------------------------------------------------ year close and opening entries gain no 1155 line
create or replace function tests.test_interbranch_07_year_close_and_opening()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib7@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid; b uuid := (f ->> 'b')::uuid;
  v_cash uuid := tests.acc_id(c, 'cash'); v_rent uuid := tests.rp_acc(c, '5221'); v_sales uuid := tests.acc_id(c, 'sales');
  v_y int; v_fy uuid; v_m int; v_res jsonb; e uuid;
begin
  v_res := tests.ob_apply(c, jsonb_build_array(tests.ob_row('1112', 'debit', 1000, '{"branch":"B"}'), tests.ob_row('3111', 'credit', 700)));
  e := (v_res ->> 'entry_id')::uuid;
  return next is(tests.ib_lines(e, true), '', 'opening entry across branches: no 1155 line (3214 balances each branch)');
  return next is(tests.ib_unbalanced(e), 0, 'opening entry: each branch nets to zero');

  v_y := tests.fp_year(c);
  select id into v_fy from public.fiscal_years where company_id = c and start_date = make_date(v_y, 1, 1);
  perform tests.jv_post(c, jsonb_build_array(tests.jv_line(v_rent, 'debit', 300, jsonb_build_object('branch_id', b)),
                                             tests.jv_line(v_cash, 'credit', 300)), make_date(v_y, 6, 15));
  perform tests.jv_post(c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 900),
                                             tests.jv_line(v_sales, 'credit', 900, jsonb_build_object('branch_id', b))), make_date(v_y, 6, 16));
  for v_m in 1..12 loop
    perform public.fiscal_period_close(c, tests.fp_period(c, v_m));
  end loop;
  v_res := public.fiscal_year_close(c, v_fy);
  e := (v_res ->> 'entry_id')::uuid;
  return next ok(e is not null, 'the year closes with an entry');
  return next is(tests.ib_lines(e, true), '', 'closing entry: no 1155 line');
  return next is(tests.ib_unbalanced(e), 0, 'closing entry: each branch nets to zero');
end $$;

-- ------------------------------------------------------------------ reports (owner conditions 3 and 4)
create or replace function tests.test_interbranch_08_reports()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib8@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid; b uuid := (f ->> 'b')::uuid;
  ib uuid := (f ->> 'ib')::uuid; v_acct uuid := tests.create_user('ib8a@x.test'); j jsonb; v_row jsonb; v_pos21 int; v_pos1155 int; v_pos3 int;
begin
  perform tests.rp_e(c, a, tests.jv_today(), '1111', '3111', 1000);
  perform tests.vc_post(c, jsonb_build_object('type', 'transfer', 'cash_account_id', f ->> 'boxa', 'to_cash_account_id', f ->> 'boxb', 'amount', 100));

  -- MAIN's balance sheet: 1155 is a debit, under assets
  j := public.report_balance_sheet(c, jsonb_build_object('branch_ids', jsonb_build_array(a)));
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'MAIN balance sheet balances on its own');
  return next is(tests.rp_r(j, '1155', 'balance'), 100::numeric, 'MAIN: 1155 = 100 under assets');
  return next is((select r ->> 'type' from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '1155'), 'asset', 'MAIN: 1155 is an asset row');
  return next is(tests.rp_r(j, '115', 'balance'), 100::numeric, 'MAIN: inside its group 115');
  return next is(tests.rp_t(j, 'assets'), 1000::numeric, 'MAIN: assets 900 box + 100 due from B');

  -- B's balance sheet: 1155 is a credit, shown positive under current liabilities
  j := public.report_balance_sheet(c, jsonb_build_object('branch_ids', jsonb_build_array(b)));
  select r into v_row from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '1155';
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'B balance sheet balances on its own');
  return next is((v_row ->> 'reclassified')::boolean, true, 'B: the 1155 row is reclassified');
  return next is((v_row ->> 'balance')::numeric, 100::numeric, 'B: shown as a positive 100');
  return next is(v_row ->> 'name_ar', 'جاري الفروع', 'B: name_ar');
  return next is(v_row ->> 'name_en', 'Inter-branch Current Account', 'B: name_en');
  return next is(v_row ->> 'type', 'liability', 'B: presented as a liability');
  return next is(tests.rp_t(j, 'liabilities'), 100::numeric, 'B: liabilities include it');
  return next is(tests.rp_r(j, '21', 'balance'), 100::numeric, 'B: group 21 includes it');
  return next is(tests.rp_r(j, '115', 'balance'), null::numeric, 'B: nothing left under 115');
  return next is((select count(*)::int from jsonb_array_elements(j -> 'rows') r where r ->> 'type' = 'asset' and (r ->> 'balance')::numeric < 0), 0,
    'B: no negative figure under assets');
  select ord into v_pos21 from jsonb_array_elements(j -> 'rows') with ordinality t(r, ord) where r ->> 'code' = '21';
  select ord into v_pos1155 from jsonb_array_elements(j -> 'rows') with ordinality t(r, ord) where r ->> 'code' = '1155';
  select min(ord) into v_pos3 from jsonb_array_elements(j -> 'rows') with ordinality t(r, ord) where not starts_with(r ->> 'code', '1') and not starts_with(r ->> 'code', '2');
  return next ok(v_pos1155 > v_pos21 and (v_pos3 is null or v_pos1155 < v_pos3), 'B: the row closes current liabilities (after group 21, before equity)');

  -- consolidated (all branches): no 1155 row, no warning; by_branch blocks follow the per-branch rule
  j := public.report_balance_sheet(c, '{"by_branch":true}'::jsonb);
  return next is(tests.rp_r(j, '1155', 'balance'), null::numeric, 'consolidated balance sheet: no 1155 row');
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'consolidated balance sheet balances');
  return next is(j -> 'warnings', '[]'::jsonb, 'consolidated: no INTERBRANCH_NOT_ZERO');
  return next is(tests.rp_r(tests.rp_br(j, a), '1155', 'balance'), 100::numeric, 'by_branch MAIN: 1155 under assets');
  return next is((select (r ->> 'reclassified')::boolean from jsonb_array_elements(tests.rp_br(j, b) -> 'rows') r where r ->> 'code' = '1155'), true,
    'by_branch B: reclassified');
  return next is((tests.rp_br(j, b) -> 'totals' ->> 'balanced')::boolean, true, 'by_branch B balances');

  j := public.report_trial_balance(c, '{"by_branch":true}'::jsonb);
  return next is(tests.rp_r(j, '1155', 'debit'), null::numeric, 'consolidated trial balance: no 1155 row');
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'consolidated trial balance balances');
  return next is(j -> 'warnings', '[]'::jsonb, 'consolidated trial balance: no warning');
  return next is(tests.rp_r(tests.rp_br(j, b), '1155', 'credit'), 100::numeric, 'trial balance B: natural credit column');
  return next is(tests.rp_r(tests.rp_br(j, b), '1155', 'balance'), -100::numeric, 'trial balance B: no reclassification');
  return next is((tests.rp_br(j, b) -> 'totals' ->> 'balanced')::boolean, true, 'trial balance B balances');

  -- general ledger of 1155: each row names the other branch
  j := public.report_general_ledger(c, jsonb_build_object('account_id', ib));
  return next is(jsonb_array_length(j -> 'rows'), 2, 'ledger of 1155: two rows');
  return next is((select count(*)::int from jsonb_array_elements(j -> 'rows') r
                   where (r ->> 'counterparty_branch_id')::uuid = case when (r ->> 'branch_id')::uuid = a then b else a end), 2,
    'ledger rows carry counterparty_branch_id');

  -- report_interbranch
  j := public.report_interbranch(c, '{}'::jsonb);
  return next is(jsonb_array_length(j -> 'rows'), 2, 'interbranch: two rows');
  select r into v_row from jsonb_array_elements(j -> 'rows') r where (r ->> 'branch_id')::uuid = a;
  return next is((v_row ->> 'counterparty_branch_id')::uuid, b, 'MAIN toward B');
  return next is((v_row ->> 'balance')::numeric, 100::numeric, 'MAIN is owed 100 by B: balance +100 ...');
  return next is(v_row ->> 'side', 'debit', '... side debit');
  return next is(v_row ->> 'counterparty_name', 'فرع ب', 'counterparty name');
  return next ok(v_row ->> 'branch_name' is not null, 'branch name');
  select r into v_row from jsonb_array_elements(j -> 'rows') r where (r ->> 'branch_id')::uuid = b;
  return next is((v_row ->> 'balance')::numeric, -100::numeric, 'B owes 100 to MAIN: balance -100 ...');
  return next is(v_row ->> 'side', 'credit', '... side credit');
  return next is(jsonb_array_length(j -> 'pairs'), 1, 'one pair');
  return next is((j -> 'pairs' -> 0 ->> 'matched')::boolean, true, 'the pair is matched');
  return next is((j -> 'pairs' -> 0 ->> 'a_toward_b')::numeric + (j -> 'pairs' -> 0 ->> 'b_toward_a')::numeric, 0::numeric, 'a_toward_b + b_toward_a = 0');
  return next ok(array[(j -> 'pairs' -> 0 ->> 'branch_a')::uuid, (j -> 'pairs' -> 0 ->> 'branch_b')::uuid] @> array[a, b], 'the pair is MAIN-B');
  return next is((j -> 'totals' ->> 'company_balance')::numeric, 0::numeric, 'company balance 0');
  return next is(j -> 'warnings', '[]'::jsonb, 'no warning');
  j := public.report_interbranch(c, jsonb_build_object('as_of', (tests.jv_today() - 1)::text));
  return next is(jsonb_array_length(j -> 'rows'), 0, 'as_of before the transfer: no rows');

  -- a caller limited to B
  perform tests.add_member(c, v_acct, 'accountant', array['B']);
  perform tests.set_claims(v_acct);
  j := public.report_interbranch(c, '{}'::jsonb);
  return next is(jsonb_array_length(j -> 'rows'), 1, 'B-only caller: one row');
  return next is((j -> 'rows' -> 0 ->> 'branch_id')::uuid, b, 'B-only caller: B''s row');
  return next is(j -> 'pairs', '[]'::jsonb, 'B-only caller: no pair (MAIN out of scope)');
  j := public.report_interbranch(c, jsonb_build_object('branch_ids', jsonb_build_array(a)));
  return next is(j -> 'rows', '[]'::jsonb, 'B-only caller asking for MAIN: nothing');
  j := public.report_balance_sheet(c, '{}'::jsonb);
  return next is((select (r ->> 'reclassified')::boolean from jsonb_array_elements(j -> 'rows') r where r ->> 'code' = '1155'), true,
    'B-only caller: not the whole company, so 1155 is presented per branch');
  return next is((j -> 'totals' ->> 'balanced')::boolean, true, 'B-only caller: balanced');
  perform tests.set_claims(tests.create_user('ib8z@x.test'));
  return next throws_ok(format($q$select public.report_interbranch(%L, '{}'::jsonb)$q$, c), 'P0001', 'NOT_A_MEMBER', 'non-member refused');
end $$;

-- ------------------------------------------------------------------ zero check (owner condition 4)
-- The engine cannot produce a non-zero company balance of 1155 (every pair is one debit and one equal credit), so the
-- fixture writes a posted entry directly as postgres: Dr 1155 50 on MAIN toward B / Cr 3111 50 on MAIN.
create or replace function tests.test_interbranch_09_not_zero_warning()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.ib_fixture('ib9@x.test'); c uuid := (f ->> 'company')::uuid; a uuid := (f ->> 'a')::uuid; b uuid := (f ->> 'b')::uuid;
  ib uuid := (f ->> 'ib')::uuid; e uuid := gen_random_uuid(); j jsonb;
begin
  perform tests.rp_e(c, a, tests.jv_today(), '1111', '3111', 1000);
  insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
  values (e, c, a, tests.jv_today(), 'T-IB9', 'posted', 'test', e, now());
  insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                    currency, amount_currency, exchange_rate, counterparty_branch_id)
  values (c, e, 1, ib, a, tests.jv_today(), 50, 0, 'SDG', 50, 1, b),
         (c, e, 2, tests.rp_acc(c, '3111'), a, tests.jv_today(), 0, 50, 'SDG', 50, 1, null);

  j := public.report_trial_balance(c, '{}'::jsonb);
  return next ok(j -> 'warnings' @> '[{"code":"INTERBRANCH_NOT_ZERO","balance":50,"side":"debit"}]', 'trial balance: INTERBRANCH_NOT_ZERO');
  return next is((j -> 'totals' ->> 'balanced')::boolean, false, 'trial balance: balanced reported as it stands (false)');
  return next is(tests.rp_r(j, '1155', 'debit'), null::numeric, 'trial balance: 1155 still excluded');
  j := public.report_balance_sheet(c, '{}'::jsonb);
  return next ok(j -> 'warnings' @> '[{"code":"INTERBRANCH_NOT_ZERO","balance":50,"side":"debit"}]', 'balance sheet: INTERBRANCH_NOT_ZERO');
  return next is((j -> 'totals' ->> 'balanced')::boolean, false, 'balance sheet: not balanced, not hidden');
  j := public.report_balance_sheet(c, jsonb_build_object('branch_ids', jsonb_build_array(a)));
  return next ok(not (j -> 'warnings' @> '[{"code":"INTERBRANCH_NOT_ZERO"}]'), 'one branch: no company-level warning');
  j := public.report_interbranch(c, '{}'::jsonb);
  return next is((j -> 'pairs' -> 0 ->> 'matched')::boolean, false, 'report_interbranch: the pair does not match');
  return next is((j -> 'pairs' -> 0 ->> 'a_toward_b')::numeric + (j -> 'pairs' -> 0 ->> 'b_toward_a')::numeric, 50::numeric, 'the pair is off by 50');
  return next is((j -> 'totals' ->> 'company_balance')::numeric, 50::numeric, 'company balance 50');
  return next ok(j -> 'warnings' @> '[{"code":"INTERBRANCH_NOT_ZERO","balance":50,"side":"debit"}]', 'report_interbranch: warning');
end $$;
