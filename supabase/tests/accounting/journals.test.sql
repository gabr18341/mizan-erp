-- T002 Task 4: the double-entry journal engine (post_journal / reverse_journal, the manual journal RPCs,
-- fiscal_year_close and the on-demand year rollover).
-- Uses tests.acc_new_company / tests.acc_id / tests.acc_err (accounts.test.sql) and tests.fp_year / tests.fp_period
-- (periods.test.sql); all helper functions are created before any test runs.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.jv_today()
returns date language sql stable as $$ select (now() at time zone 'Africa/Khartoum')::date $$;

create or replace function tests.jv_main(p_company uuid)
returns uuid language sql stable as
$$ select b.id from public.branches b where b.company_id = p_company order by (b.code <> 'MAIN'), b.created_at, b.id limit 1 $$;

-- one line: p_side 'debit' | 'credit'; p_extra adds currency, exchange_rate, branch_id, party, memo ...
create or replace function tests.jv_line(p_account uuid, p_side text, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as
$$ select jsonb_build_object('account_id', p_account, p_side, p_amount) || coalesce(p_extra, '{}'::jsonb) $$;

-- posts through the engine on the company's first branch; source 'test' with a fresh id unless given
create or replace function tests.jv_post(p_company uuid, p_lines jsonb, p_date date default null,
                                         p_source_type text default 'test', p_source_id uuid default null)
returns uuid language sql as
$$ select private.post_journal(p_company, tests.jv_main(p_company), coalesce(p_date, tests.jv_today()),
                               p_source_type, coalesce(p_source_id, gen_random_uuid()), 'اختبار', p_lines) $$;

-- debit-minus-credit of an account (optionally one branch) over all journal lines
create or replace function tests.jv_bal(p_company uuid, p_account uuid, p_branch uuid default null)
returns numeric language sql stable as
$$ select coalesce(sum(l.debit) - sum(l.credit), 0) from public.journal_lines l
    where l.company_id = p_company and l.account_id = p_account and (p_branch is null or l.branch_id = p_branch) $$;

-- adds an active branch to a company (as postgres) and returns its id
create or replace function tests.jv_branch(p_company uuid, p_code text, p_active boolean default true)
returns uuid language plpgsql as $$
declare v_id uuid := gen_random_uuid();
begin
  insert into public.branches (id, company_id, code, name_ar, is_active) values (v_id, p_company, p_code, 'فرع ' || p_code, p_active);
  return v_id;
end $$;

-- ------------------------------------------------------------------ a balanced SDG entry
create or replace function tests.test_journals_01_post_balanced()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_e uuid; v_e2 uuid; v_je public.journal_entries;
begin
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 100),
           tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 100, '{"memo":"بيع"}')));
  select * into v_je from public.journal_entries where id = v_e;
  return next is(v_je.status, 'posted', 'entry is posted');
  return next is(v_je.company_id, v_c, 'entry company');
  return next is(v_je.branch_id, v_b, 'entry branch');
  return next is(v_je.entry_date, tests.jv_today(), 'entry date');
  return next is(v_je.number, 'JV-MAIN-000001', 'first JV number from the T001 sequence');
  return next is(v_je.source_type, 'test', 'source type kept');
  return next ok(v_je.posted_at is not null, 'posted_at set');
  return next is(v_je.reversal_of, null, 'not a reversal');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e), 2, 'two lines');
  return next is((select array_agg(line_no order by line_no) from public.journal_lines where entry_id = v_e), array[1, 2],
    'line numbers 1..n in input order');
  return next is((select debit from public.journal_lines where entry_id = v_e and line_no = 1), 100.0000::numeric, 'debit in SDG');
  return next is((select credit from public.journal_lines where entry_id = v_e and line_no = 1), 0::numeric, 'debit line has no credit');
  return next is((select credit from public.journal_lines where entry_id = v_e and line_no = 2), 100.0000::numeric, 'credit in SDG');
  return next is((select count(*)::int from public.journal_lines
                   where entry_id = v_e and company_id = v_c and branch_id = v_b and entry_date = tests.jv_today()
                     and currency = 'SDG' and exchange_rate = 1 and amount_currency = 100), 2,
    'lines carry company, branch, date, currency SDG, rate 1 and the amount');
  return next is((select memo from public.journal_lines where entry_id = v_e and line_no = 2), 'بيع', 'memo kept');
  return next is((select count(*)::int from audit.log
                   where company_id = v_c and action = 'post' and table_name = 'journal_entries' and record_id = v_e
                     and document_number = 'JV-MAIN-000001'), 1, 'semantic audit event post');

  v_e2 := tests.jv_post(v_c, jsonb_build_array(
            tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 1),
            tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 1)));
  return next is((select number from public.journal_entries where id = v_e2), 'JV-MAIN-000002', 'numbers are sequential');
end $$;

-- ------------------------------------------------------------------ unbalanced entries
create or replace function tests.test_journals_02_unbalanced()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv2@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_cash uuid := tests.acc_id(v_c, 'cash'); v_sales uuid := tests.acc_id(v_c, 'sales'); v_detail text;
begin
  begin
    perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 100), tests.jv_line(v_sales, 'credit', 99)));
    return next fail('100 / 99 must be rejected');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'UNBALANCED_ENTRY', '100 debit / 99 credit => UNBALANCED_ENTRY (no rounding for an SDG-only entry)');
    return next is((v_detail::jsonb ->> 'difference')::numeric, 1::numeric, 'detail carries the difference');
  end;
  return next throws_ok(format($q$select tests.jv_post(%L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(v_cash, 'debit', 105), tests.jv_line(v_sales, 'credit', 100))),
    'P0001', 'UNBALANCED_ENTRY', 'difference of 5 => UNBALANCED_ENTRY');
  return next throws_ok(format($q$select tests.jv_post(%L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(v_cash, 'debit', 100.01), tests.jv_line(v_sales, 'credit', 100))),
    'P0001', 'UNBALANCED_ENTRY', 'difference of 0.01 in an SDG-only entry => UNBALANCED_ENTRY');

  perform public.exchange_rate_set(v_c, 'USD', 2650);
  -- USD 10 x 2650 = 26500 against 26495: difference 5 > 1
  return next throws_ok(format($q$select tests.jv_post(%L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cogs'), 'debit', 10, '{"currency":"USD"}'),
                        tests.jv_line(v_cash, 'credit', 26495))),
    'P0001', 'UNBALANCED_ENTRY', 'two currencies with a difference of 5 => UNBALANCED_ENTRY');
  -- 26500 against 26498.99: difference 1.01 > 1
  return next throws_ok(format($q$select tests.jv_post(%L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cogs'), 'debit', 10, '{"currency":"USD"}'),
                        tests.jv_line(v_cash, 'credit', 26498.99))),
    'P0001', 'UNBALANCED_ENTRY', 'two currencies with a difference of 1.01 => UNBALANCED_ENTRY');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing was written');
  return next is((select count(*)::int from public.journal_lines where company_id = v_c), 0, 'no lines were written');
end $$;

-- ------------------------------------------------------------------ two currencies, rounding (Review Focus 1)
create or replace function tests.test_journals_03_rounding_line()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_rent uuid; v_cash uuid := tests.acc_id(v_c, 'cash'); v_round uuid := tests.acc_id(v_c, 'rounding');
  v_e uuid; v_e2 uuid; v_e3 uuid;
begin
  select id into v_rent from public.accounts where company_id = v_c and code = '5221';
  perform public.exchange_rate_set(v_c, 'USD', 2650);

  -- USD 33.335 x 2650 = 88337.75 against SDG 88338: 0.25 to rounding (debit)
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(v_rent, 'debit', 33.335, '{"currency":"USD"}'),
           tests.jv_line(v_cash, 'credit', 88338)));
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e), 3, 'a third (rounding) line is added');
  return next is((select debit from public.journal_lines where entry_id = v_e and line_no = 1), 88337.75::numeric,
    'USD line in SDG = round_money(33.335 x 2650)');
  return next is((select amount_currency from public.journal_lines where entry_id = v_e and line_no = 1), 33.335::numeric,
    'USD line keeps its amount in USD');
  return next is((select exchange_rate from public.journal_lines where entry_id = v_e and line_no = 1), 2650::numeric,
    'USD line keeps the current rate');
  return next is((select currency from public.journal_lines where entry_id = v_e and line_no = 1), 'USD', 'USD line currency');
  return next is((select account_id from public.journal_lines where entry_id = v_e and line_no = 3), v_round,
    'rounding line on the rounding account (5515)');
  return next is((select debit from public.journal_lines where entry_id = v_e and line_no = 3), 0.25::numeric,
    'rounding line debits the 0.25 difference');
  return next is((select branch_id from public.journal_lines where entry_id = v_e and line_no = 3), v_b,
    'rounding line takes the entry branch');
  return next is((select sum(debit) - sum(credit) from public.journal_lines where entry_id = v_e), 0::numeric,
    'entry balances exactly in SDG');

  -- explicit rate on the line: 10.005 x 2650.5 = 26518.2525 -> 26518.25 against 26518: 0.25 to rounding (credit)
  v_e2 := tests.jv_post(v_c, jsonb_build_array(
            tests.jv_line(v_rent, 'debit', 10.005, '{"currency":"USD","exchange_rate":2650.5}'),
            tests.jv_line(v_cash, 'credit', 26518)));
  return next is((select debit from public.journal_lines where entry_id = v_e2 and line_no = 1), 26518.25::numeric,
    'explicit line rate is used (half-up per line)');
  return next is((select exchange_rate from public.journal_lines where entry_id = v_e2 and line_no = 1), 2650.5::numeric,
    'explicit rate stored');
  return next is((select credit from public.journal_lines where entry_id = v_e2 and line_no = 3), 0.25::numeric,
    'rounding line credits the 0.25 difference');

  -- a difference of exactly 1 is still rounding
  v_e3 := tests.jv_post(v_c, jsonb_build_array(
            tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD"}'),
            tests.jv_line(v_cash, 'credit', 2649)));
  return next is((select credit from public.journal_lines where entry_id = v_e3 and account_id = v_round), 1::numeric,
    'difference of exactly 1 goes to rounding');

  -- one rate per currency per document: a newer rate entered later does not change a posted entry,
  -- and two USD lines of one document use the same rate
  perform public.exchange_rate_set(v_c, 'USD', 2700);
  v_e3 := tests.jv_post(v_c, jsonb_build_array(
            tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD"}'),
            tests.jv_line(v_rent, 'debit', 2, '{"currency":"USD"}'),
            tests.jv_line(v_cash, 'credit', 8100)));
  return next is((select count(distinct exchange_rate)::int from public.journal_lines where entry_id = v_e3 and currency = 'USD'), 1,
    'one rate for every USD line of the document');
  return next is((select max(exchange_rate) from public.journal_lines where entry_id = v_e3), 2700::numeric, 'the rate in force');
  return next is((select exchange_rate from public.journal_lines where entry_id = v_e and line_no = 1), 2650::numeric,
    'earlier entry keeps its rate');

  -- no rate at all for the company: VALIDATION_FAILED from current_rate
  return next throws_ok(format($q$select tests.jv_post(%L, %L)$q$,
      (tests.acc_new_company('jv3b@x.test') ->> 'company')::uuid,
      jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'debit', 1, 'currency', 'USD'),
                        jsonb_build_object('account_key', 'cash', 'credit', 2650))),
    'P0001', 'VALIDATION_FAILED', 'USD line without any rate => VALIDATION_FAILED');
end $$;

-- ------------------------------------------------------------------ closed period (Review Focus 2)
create or replace function tests.test_journals_04_period_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_y int;
begin
  v_y := tests.fp_year(v_c);
  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, 3));
  return next throws_ok(format($q$select tests.jv_post(%L, %L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10)),
      make_date(v_y, 3, 20)),
    'P0001', 'PERIOD_CLOSED', 'posting on a date in a closed period => PERIOD_CLOSED');
  return next lives_ok(format($q$select tests.jv_post(%L, %L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10)),
      make_date(v_y, 4, 1)),
    'the next open period accepts the entry');
  return next throws_ok(format($q$select tests.jv_post(%L, %L, %L)$q$, v_c,
      jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10)),
      make_date(v_y - 1, 6, 1)),
    'P0001', 'VALIDATION_FAILED', 'a date before every fiscal year => VALIDATION_FAILED (no_fiscal_period)');
end $$;

-- ------------------------------------------------------------------ idempotency
create or replace function tests.test_journals_05_duplicate_source()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_src uuid := gen_random_uuid();
  v_lines jsonb; v_detail text; v_e uuid;
begin
  v_lines := jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10));
  v_e := tests.jv_post(v_c, v_lines, null, 'sales_invoice', v_src);
  begin
    perform tests.jv_post(v_c, v_lines, null, 'sales_invoice', v_src);
    return next fail('second post of the same source must fail');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'DUPLICATE', 'same source posted twice => DUPLICATE');
    return next is(v_detail::jsonb ->> 'field', 'source_id', 'detail.field source_id');
  end;
  return next lives_ok(format($q$select tests.jv_post(%L, %L, null, 'purchase_invoice', %L)$q$, v_c, v_lines, v_src),
    'same id under another source type is a different source');
  -- the database itself refuses a second posted entry for the source
  return next throws_ok(format($q$insert into public.journal_entries (company_id, branch_id, entry_date, number, status, source_type,
                                    source_id, posted_at) values (%L, %L, %L, 'X-1', 'posted', 'sales_invoice', %L, now())$q$,
                               v_c, tests.jv_main(v_c), tests.jv_today(), v_src),
    '23505', null, 'unique (company_id, source_type, source_id) where posted');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and source_type = 'sales_invoice'), 1,
    'one entry for the source');
end $$;

-- ------------------------------------------------------------------ reversal (Review Focus 4)
create or replace function tests.test_journals_06_reverse()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv6@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_b2 uuid; v_d jsonb; v_id uuid; v_rev jsonb; v_rid uuid; v_detail text;
  v_cash uuid := tests.acc_id(v_c, 'cash'); v_sales uuid := tests.acc_id(v_c, 'sales'); v_rent uuid;
begin
  v_b2 := tests.jv_branch(v_c, 'B2');
  select id into v_rent from public.accounts where company_id = v_c and code = '5221';
  perform public.exchange_rate_set(v_c, 'USD', 2650);
  v_d := public.journal_save_draft(v_c, jsonb_build_object(
           'branch_id', v_b, 'entry_date', tests.jv_today(), 'description', 'قيد يدوي',
           'lines', jsonb_build_array(
              tests.jv_line(v_rent, 'debit', 33.335, jsonb_build_object('currency', 'USD', 'branch_id', v_b2)),
              tests.jv_line(v_cash, 'credit', 88338))));
  v_id := (v_d ->> 'id')::uuid;
  perform public.journal_post(v_c, v_id);

  v_rev := public.journal_reverse(v_c, v_id, 'خطأ في الإدخال');
  v_rid := (v_rev ->> 'id')::uuid;
  return next is((select status from public.journal_entries where id = v_id), 'reversed', 'original is reversed');
  return next is((select status from public.journal_entries where id = v_rid), 'posted', 'reversal is posted');
  return next is((select reversal_of from public.journal_entries where id = v_rid), v_id, 'reversal_of links the original');
  return next is((select source_type from public.journal_entries where id = v_rid), 'reversal', 'reversal source type');
  return next is((select source_id from public.journal_entries where id = v_rid), v_id, 'reversal source id = original');
  return next is(v_rev ->> 'reversal_of', v_id::text, 'RPC returns reversal_of');
  return next ok((v_rev ->> 'number') like 'JV-MAIN-%', 'reversal gets its own JV number');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_rid), 5, 'reversal copies every line (rounding and the two inter-branch lines too)');
  return next is(
    (select count(*)::int from public.journal_lines o join public.journal_lines n
        on n.entry_id = v_rid and n.line_no = o.line_no
      where o.entry_id = v_id and n.account_id = o.account_id and n.branch_id = o.branch_id
        and n.debit = o.credit and n.credit = o.debit and n.currency = o.currency
        and n.amount_currency = o.amount_currency and n.exchange_rate = o.exchange_rate
        and n.counterparty_branch_id is not distinct from o.counterparty_branch_id), 5,
    'each reversal line mirrors the original: same account, branch, currency, amount and rate, sides swapped');
  return next is((select branch_id from public.journal_lines where entry_id = v_rid and line_no = 1), v_b2,
    'a reversal copies each line branch');
  return next is(tests.jv_bal(v_c, v_rent), 0::numeric, 'rent nets to zero');
  return next is(tests.jv_bal(v_c, v_cash), 0::numeric, 'cash nets to zero');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'rounding')), 0::numeric, 'rounding nets to zero');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'reverse' and record_id = v_id), 1,
    'semantic audit event reverse on the original');

  begin
    perform public.journal_reverse(v_c, v_id, 'مرة ثانية');
    return next fail('second reversal must fail');
  exception when others then
    return next is(sqlerrm, 'DOCUMENT_NOT_DRAFT', 'reversing a reversed entry => DOCUMENT_NOT_DRAFT');
  end;
  return next throws_ok(format($q$select private.reverse_journal(%L, %L, %L, 'x')$q$, v_c, v_id, tests.jv_today()),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'private reverse_journal refuses a reversed entry too');
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, '  ')$q$, v_c, v_rid),
    'P0001', 'VALIDATION_FAILED', 'a reason is required');
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, v_rid),
    'P0001', 'VALIDATION_FAILED', 'a reversal entry is not reversible through the manual RPC');
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, gen_random_uuid()),
    'P0001', 'NOT_FOUND', 'unknown entry => NOT_FOUND');

  -- opening / automatic entries
  v_id := tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 5), tests.jv_line(tests.acc_id(v_c, 'opening_balance'), 'credit', 5)),
                        null, 'opening');
  return next throws_ok(format($q$select private.reverse_journal(%L, %L, %L, 'x')$q$, v_c, v_id, tests.jv_today()),
    'P0001', 'VALIDATION_FAILED', 'an opening entry cannot be reversed');
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, v_id),
    'P0001', 'VALIDATION_FAILED', 'journal_reverse on an opening entry => VALIDATION_FAILED');
  v_id := tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 5), tests.jv_line(v_sales, 'credit', 5)), null, 'sales_invoice');
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, v_id),
    'P0001', 'VALIDATION_FAILED', 'journal_reverse refuses an automatic entry (cancel its source document instead)');
  return next lives_ok(format($q$select private.reverse_journal(%L, %L, %L, 'إلغاء الفاتورة')$q$, v_c, v_id, tests.jv_today()),
    'the engine reverses an automatic entry for its source module');
end $$;

-- ------------------------------------------------------------------ immutability
create or replace function tests.test_journals_07_immutable()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv7@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_e uuid; v_upd text; v_del text; v_ins text; v_upe text; v_dele text;
begin
  v_e := tests.jv_post(v_c, jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10),
                                             tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10)));
  perform tests.as_user(v_u);
  begin update public.journal_lines set debit = 11 where entry_id = v_e; v_upd := 'allowed';
  exception when others then v_upd := sqlstate; end;
  begin delete from public.journal_lines where entry_id = v_e; v_del := 'allowed';
  exception when others then v_del := sqlstate; end;
  begin insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                          currency, amount_currency, exchange_rate)
        select company_id, entry_id, 9, account_id, branch_id, entry_date, debit, credit, currency, amount_currency, exchange_rate
          from public.journal_lines where entry_id = v_e and line_no = 1;
        v_ins := 'allowed';
  exception when others then v_ins := sqlstate; end;
  begin update public.journal_entries set description = 'x' where id = v_e; v_upe := 'allowed';
  exception when others then v_upe := sqlstate; end;
  begin delete from public.journal_entries where id = v_e; v_dele := 'allowed';
  exception when others then v_dele := sqlstate; end;
  perform tests.as_postgres();
  return next is(v_upd, '42501', 'update journal_lines as an API role => 42501');
  return next is(v_del, '42501', 'delete from journal_lines as an API role => 42501');
  return next is(v_ins, '42501', 'insert into journal_lines as an API role => 42501');
  return next is(v_upe, '42501', 'update journal_entries as an API role => 42501');
  return next is(v_dele, '42501', 'delete from journal_entries as an API role => 42501');

  -- the guard also stops privileged code: posted lines and entries never change (reversal is the only correction)
  return next throws_ok(format($q$update public.journal_lines set memo = 'x' where entry_id = %L$q$, v_e),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'even the owner role cannot update posted lines');
  return next throws_ok(format($q$delete from public.journal_lines where entry_id = %L$q$, v_e),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'even the owner role cannot delete posted lines');
  return next throws_ok(format($q$update public.journal_entries set description = 'x' where id = %L$q$, v_e),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted entry cannot be edited');
  return next throws_ok(format($q$update public.journal_entries set status = 'draft' where id = %L$q$, v_e),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted entry cannot go back to draft');
  return next throws_ok(format($q$delete from public.journal_entries where id = %L$q$, v_e),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted entry cannot be deleted');
  return next is((select debit from public.journal_lines where entry_id = v_e and line_no = 1), 10::numeric, 'line unchanged');
end $$;

-- ------------------------------------------------------------------ the deferred balance trigger itself
-- Each scenario runs in a sub-block that ends with an exception, so its rows and the SET CONSTRAINTS are undone.
create or replace function tests.test_journals_08_deferred_balance_trigger()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv8@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_cash uuid := tests.acc_id(v_c, 'cash'); v_sales uuid := tests.acc_id(v_c, 'sales'); v_e uuid; v_res text;
begin
  return next is((select count(*)::int from pg_trigger t
                   where t.tgrelid = 'public.journal_lines'::regclass and t.tgname = 'journal_lines_balanced'
                     and t.tgdeferrable and t.tginitdeferred and t.tgfoid = 'private.check_entry_balanced'::regproc), 1,
    'journal_lines has a DEFERRABLE INITIALLY DEFERRED constraint trigger calling private.check_entry_balanced');
  return next is((select count(*)::int from pg_trigger t
                   where t.tgrelid = 'public.journal_entries'::regclass and t.tgname = 'journal_entries_balanced'
                     and t.tgdeferrable and t.tginitdeferred and t.tgfoid = 'private.check_entry_balanced'::regproc), 1,
    'journal_entries has the same deferred constraint trigger');

  -- unbalanced lines inserted in ONE statement: refused when the constraint is checked
  begin
    v_e := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
    values (v_e, v_c, v_b, tests.jv_today(), 'T-1', 'posted', 'test', v_e, now());
    insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                      currency, amount_currency, exchange_rate)
    values (v_c, v_e, 1, v_cash, v_b, tests.jv_today(), 100, 0, 'SDG', 100, 1),
           (v_c, v_e, 2, v_sales, v_b, tests.jv_today(), 0, 99, 'SDG', 99, 1);
    set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
    raise exception using message = 'NOT_CHECKED';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'UNBALANCED_ENTRY', 'unbalanced lines inserted in one statement => UNBALANCED_ENTRY at check time');

  -- balanced lines in one statement pass
  begin
    v_e := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
    values (v_e, v_c, v_b, tests.jv_today(), 'T-2', 'posted', 'test', v_e, now());
    insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                      currency, amount_currency, exchange_rate)
    values (v_c, v_e, 1, v_cash, v_b, tests.jv_today(), 100, 0, 'SDG', 100, 1),
           (v_c, v_e, 2, v_sales, v_b, tests.jv_today(), 0, 100, 'SDG', 100, 1);
    set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
    raise exception using message = 'BALANCED_OK';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'BALANCED_OK', 'balanced lines in one statement pass the check');

  -- lines inserted one per statement: still checked per entry, at the end
  begin
    v_e := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
    values (v_e, v_c, v_b, tests.jv_today(), 'T-3', 'posted', 'test', v_e, now());
    insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                      currency, amount_currency, exchange_rate)
    values (v_c, v_e, 1, v_cash, v_b, tests.jv_today(), 50, 0, 'SDG', 50, 1);
    insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                      currency, amount_currency, exchange_rate)
    values (v_c, v_e, 2, v_sales, v_b, tests.jv_today(), 0, 50, 'SDG', 50, 1);
    set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
    raise exception using message = 'BALANCED_OK';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'BALANCED_OK', 'an entry whose lines arrive in separate statements is checked once complete');

  -- a posted entry with a single line (or none) is not a double entry
  begin
    v_e := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
    values (v_e, v_c, v_b, tests.jv_today(), 'T-4', 'posted', 'test', v_e, now());
    set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
    raise exception using message = 'NOT_CHECKED';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'UNBALANCED_ENTRY', 'a posted entry without lines => UNBALANCED_ENTRY');

  -- a draft has no lines
  begin
    v_e := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id)
    values (v_e, v_c, v_b, tests.jv_today(), 'draft', 'manual', v_e);
    insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                      currency, amount_currency, exchange_rate)
    values (v_c, v_e, 1, v_cash, v_b, tests.jv_today(), 10, 0, 'SDG', 10, 1),
           (v_c, v_e, 2, v_sales, v_b, tests.jv_today(), 0, 10, 'SDG', 10, 1);
    set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
    raise exception using message = 'NOT_CHECKED';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'UNBALANCED_ENTRY', 'lines on a draft entry are refused');

  -- an entry posted through the engine passes the check
  begin
    perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 10), tests.jv_line(v_sales, 'credit', 10)));
    set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
    raise exception using message = 'BALANCED_OK';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'BALANCED_OK', 'an engine-posted entry passes the deferred check');

  -- line shape constraints (checked immediately, not deferred)
  v_e := tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 10), tests.jv_line(v_sales, 'credit', 10)));
  return next throws_ok(format($q$insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date,
                                    debit, credit, currency, amount_currency, exchange_rate)
                                  values (%L, %L, 7, %L, %L, %L, 10, 10, 'SDG', 10, 1)$q$, v_c, v_e, v_cash, v_b, tests.jv_today()),
    '23514', null, 'a line is either a debit or a credit, not both');
  return next throws_ok(format($q$insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date,
                                    debit, credit, currency, amount_currency, exchange_rate)
                                  values (%L, %L, 7, %L, %L, %L, 0, 0, 'SDG', 10, 1)$q$, v_c, v_e, v_cash, v_b, tests.jv_today()),
    '23514', null, 'a line is not zero on both sides');
  return next throws_ok(format($q$insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date,
                                    debit, credit, currency, amount_currency, exchange_rate)
                                  values (%L, %L, 7, %L, %L, %L, 20, 0, 'SDG', 10, 2)$q$, v_c, v_e, v_cash, v_b, tests.jv_today()),
    '23514', null, 'an SDG line has rate 1');
  set constraints all deferred;
end $$;

-- ------------------------------------------------------------------ line validation (amendments C, G)
create or replace function tests.test_journals_09_line_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv9@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_other uuid := (tests.acc_new_company('jv9b@x.test') ->> 'company')::uuid;
  v_cash uuid; v_sales uuid; v_usd uuid; v_inactive uuid; v_grp uuid; v_cye uuid; v_e uuid; v_err jsonb;
  v_oth_branch uuid; v_dead_branch uuid; v_b2 uuid; v_b2cash uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_cash := tests.acc_id(v_c, 'cash'); v_sales := tests.acc_id(v_c, 'sales'); v_cye := tests.acc_id(v_c, 'current_year_earnings');
  select id into v_grp from public.accounts where company_id = v_c and code = '111';
  v_usd := (public.account_upsert(v_c, jsonb_build_object('code', '1123', 'name_ar', 'حساب دولاري', 'type', 'asset',
              'currency', 'USD', 'parent_id', (select id from public.accounts where company_id = v_c and code = '112'))) ->> 'id')::uuid;
  v_inactive := (public.account_upsert(v_c, jsonb_build_object('code', '1124', 'name_ar', 'موقوف', 'type', 'asset',
              'parent_id', (select id from public.accounts where company_id = v_c and code = '112'))) ->> 'id')::uuid;
  perform public.account_deactivate(v_c, v_inactive);
  perform public.exchange_rate_set(v_c, 'USD', 2650);

  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_grp, 'debit', 10), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"account_id","code":"group"}]', 'group account => account_id/group');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_inactive, 'debit', 10), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"account_id","code":"inactive"}]', 'inactive account => account_id/inactive');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(tests.acc_id(v_other, 'cash'), 'debit', 10), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"account_id","code":"not_found"}]', 'another company''s account => account_id/not_found');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_usd, 'debit', 10, '{"currency":"SDG"}'), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"currency","code":"account_currency"}]', 'SDG line on a USD account => currency/account_currency');
  return next lives_ok(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_usd, 'debit', 10, '{"currency":"USD"}'), tests.jv_line(v_sales, 'credit', 26500))),
    'USD line on a USD account is fine');
  return next is((select currency from public.journal_lines where account_id = v_usd), 'USD', 'USD stored');
  return next lives_ok(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(jsonb_build_object('account_id', v_usd, 'debit', 1), tests.jv_line(v_sales, 'credit', 2650))),
    'a line with no currency takes the account currency');

  -- 3213 takes no line outside the year-close entry
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cye, 'debit', 10), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"account_id","code":"system_only"}]', 'engine: current_year_earnings => system_only');
  v_err := tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
             jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(),
               'lines', jsonb_build_array(tests.jv_line(v_cye, 'debit', 10), tests.jv_line(v_sales, 'credit', 10)))));
  return next ok(v_err @> '[{"field":"account_id","code":"system_only"}]', 'journal_save_draft: 3213 => VALIDATION_FAILED system_only');
  v_err := tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
             jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(),
               'lines', jsonb_build_array(jsonb_build_object('account_key', 'current_year_earnings', 'debit', 10),
                                          tests.jv_line(v_sales, 'credit', 10)))));
  return next ok(v_err @> '[{"field":"account_id","code":"system_only"}]', 'journal_save_draft: 3213 by key => system_only');
  -- a draft that reached the table before the rule (or edited by hand) is still refused at post
  v_e := gen_random_uuid();
  insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id, draft_lines)
  values (v_e, v_c, v_b, tests.jv_today(), 'draft', 'manual', v_e,
          jsonb_build_array(tests.jv_line(v_cye, 'debit', 10), tests.jv_line(v_sales, 'credit', 10)));
  v_err := tests.acc_err(format($q$select public.journal_post(%L, %L)$q$, v_c, v_e));
  return next ok(v_err @> '[{"field":"account_id","code":"system_only"}]', 'journal_post: 3213 => VALIDATION_FAILED system_only');

  -- branches on lines
  v_oth_branch := (select id from public.branches where company_id = v_other limit 1);
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cash, 'debit', 10, jsonb_build_object('branch_id', v_oth_branch)),
                               tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"branch_id","code":"not_found"}]', 'line branch of another company => branch_id/not_found');
  v_dead_branch := tests.jv_branch(v_c, 'DEAD', false);
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cash, 'debit', 10, jsonb_build_object('branch_id', v_dead_branch)),
                               tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"branch_id","code":"inactive"}]', 'inactive line branch => branch_id/inactive');
  return next throws_ok(format($q$select private.post_journal(%L, %L, %L, 'test', gen_random_uuid(), null, %L)$q$, v_c, v_dead_branch,
             tests.jv_today(), jsonb_build_array(tests.jv_line(v_cash, 'debit', 10), tests.jv_line(v_sales, 'credit', 10))),
    'P0001', 'VALIDATION_FAILED', 'inactive entry branch => VALIDATION_FAILED');

  -- account_key resolves through the mappings, branch first
  v_b2 := tests.jv_branch(v_c, 'B2');
  v_b2cash := (public.account_upsert(v_c, jsonb_build_object('code', '1113', 'name_ar', 'صندوق الفرع الثاني', 'type', 'asset',
              'parent_id', (select id from public.accounts where company_id = v_c and code = '111'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'cash', v_b2cash, v_b2);
  v_e := tests.jv_post(v_c, jsonb_build_array(
           jsonb_build_object('account_key', 'cash', 'debit', 7, 'branch_id', v_b2),
           jsonb_build_object('account_key', 'cash', 'debit', 3),
           jsonb_build_object('account_key', 'sales', 'credit', 10)));
  return next is((select account_id from public.journal_lines where entry_id = v_e and line_no = 1), v_b2cash,
    'account_key uses the line branch mapping first');
  return next is((select account_id from public.journal_lines where entry_id = v_e and line_no = 2), v_cash,
    'account_key falls back to the company mapping');

  -- amounts and shapes
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', 10, 'credit', 10), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"amount","code":"both_sides"}]', 'debit and credit on one line => amount/both_sides');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', 0), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"amount","code":"required"}]', 'zero amount => amount/required');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', -10), tests.jv_line(v_sales, 'credit', -10))));
  return next ok(v_err @> '[{"field":"debit","code":"invalid"}]', 'negative amount => debit/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', '10'), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"debit","code":"invalid"}]', 'amount as a string => debit/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cash, 'debit', 10.005), tests.jv_line(v_sales, 'credit', 10.005))));
  return next ok(v_err @> '[{"field":"amount","code":"invalid"}]', 'SDG amount with more than 2 decimals => amount/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cash, 'debit', 10, '{"exchange_rate":2}'), tests.jv_line(v_sales, 'credit', 20))));
  return next ok(v_err @> '[{"field":"exchange_rate","code":"invalid"}]', 'SDG line with a rate other than 1 => exchange_rate/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cash, 'debit', 10, '{"currency":"EUR"}'), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"currency","code":"invalid"}]', 'unknown currency => currency/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(tests.jv_line(v_cash, 'debit', 10, '{"party_type":"customer"}'), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"party","code":"invalid"}]', 'party_type without party_id => party/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 10))));
  return next ok(v_err @> '[{"field":"lines","code":"invalid"}]', 'a single line => lines/invalid');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c,
             jsonb_build_array(jsonb_build_object('debit', 10), tests.jv_line(v_sales, 'credit', 10))));
  return next ok(v_err @> '[{"field":"account_id","code":"required"}]', 'no account => account_id/required');
  perform tests.party(v_c, 'customer', v_c);   -- T005-3: the party must exist (a customer whose id is the company's, as the line below)
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(v_cash, 'debit', 10, jsonb_build_object('party_type', 'customer', 'party_id', v_c)),
           tests.jv_line(v_sales, 'credit', 10)));
  return next is((select party_type || ':' || party_id from public.journal_lines where entry_id = v_e and line_no = 1),
    'customer:' || v_c, 'party kept on the line');
end $$;

-- ------------------------------------------------------------------ branch dimension (amendment B)
create or replace function tests.test_journals_10_branch_dimension()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv10@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_b2 uuid; v_e uuid;
begin
  v_b2 := tests.jv_branch(v_c, 'B2');
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line((select id from public.accounts where company_id = v_c and code = '1112'), 'debit', 60),
           tests.jv_line((select id from public.accounts where company_id = v_c and code = '1112'), 'debit', 40, jsonb_build_object('branch_id', v_b2)),
           tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 100)));
  return next is((select branch_id from public.journal_lines where entry_id = v_e and line_no = 1), v_b, 'no branch => entry branch');
  return next is((select branch_id from public.journal_lines where entry_id = v_e and line_no = 2), v_b2, 'line keeps its own branch');
  return next is((select branch_id from public.journal_lines where entry_id = v_e and line_no = 3), v_b, 'third line entry branch');
  return next is(tests.jv_bal(v_c, (select id from public.accounts where company_id = v_c and code = '1112'), v_b2), 40::numeric, 'branch 2 cash balance');
  return next is((select count(*)::int from pg_attribute where attrelid = 'public.journal_lines'::regclass
                   and attname in ('branch_id', 'company_id') and attnotnull), 2, 'journal_lines.branch_id and company_id are not null');
  return next is((select count(*)::int from pg_indexes where schemaname = 'public' and tablename = 'journal_lines'
                   and indexdef like '%(company_id, branch_id, entry_date%'), 1, 'index (company_id, branch_id, entry_date) on journal_lines');
  return next is((select count(*)::int from pg_indexes where schemaname = 'public' and tablename = 'journal_lines'
                   and indexdef like '%(company_id, account_id, entry_date%'), 1, 'index (company_id, account_id, entry_date) on journal_lines');
  return next is((select count(*)::int from pg_index i where i.indrelid = 'public.journal_lines'::regclass
                   and i.indkey[0] <> (select attnum from pg_attribute where attrelid = 'public.journal_lines'::regclass and attname = 'company_id')
                   and not i.indisprimary), 0, 'every journal_lines index (but the primary key) leads with company_id');
end $$;

-- ------------------------------------------------------------------ manual RPCs, permissions and branch scope (B)
create or replace function tests.test_journals_11_manual_rpcs_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv11@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_acct uuid := tests.create_user('jv11acct@x.test'); v_cashier uuid := tests.create_user('jv11cash@x.test');
  v_b2 uuid; v_d jsonb; v_id uuid; v_p jsonb; v_id2 uuid; v_cash uuid := (select id from public.accounts where company_id = v_c and code = '1112');  v_sales uuid := tests.acc_id(v_c, 'sales');
  v_lines jsonb; v_lines_b2 jsonb;
begin
  v_b2 := tests.jv_branch(v_c, 'B2');
  perform tests.add_member(v_c, v_acct, 'accountant', array['MAIN']);
  perform tests.add_member(v_c, v_cashier, 'cashier');
  v_lines := jsonb_build_array(tests.jv_line(v_cash, 'debit', 25), tests.jv_line(v_sales, 'credit', 25));
  v_lines_b2 := jsonb_build_array(tests.jv_line(v_cash, 'debit', 25, jsonb_build_object('branch_id', v_b2)), tests.jv_line(v_sales, 'credit', 25));

  -- owner: draft, then post
  perform tests.set_claims(v_owner);
  v_d := public.journal_save_draft(v_c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(),
                                                           'description', 'مسودة', 'lines', v_lines_b2));
  v_id := (v_d ->> 'id')::uuid;
  return next is(v_d ->> 'status', 'draft', 'save_draft returns status draft');
  return next is((select status || ':' || source_type || ':' || source_id::text from public.journal_entries where id = v_id),
    'draft:manual:' || v_id, 'draft row: manual source pointing at itself');
  return next is((select number from public.journal_entries where id = v_id), null, 'a draft has no number');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_id), 0, 'a draft writes no journal lines');
  -- edit the draft (unbalanced is fine for a draft)
  v_d := public.journal_save_draft(v_c, jsonb_build_object('id', v_id, 'branch_id', v_b, 'entry_date', tests.jv_today(),
                                                           'description', 'مسودة ٢',
                                                           'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 30))));
  return next is((select description from public.journal_entries where id = v_id), 'مسودة ٢', 'draft updated in place');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id),
    'P0001', 'VALIDATION_FAILED', 'an incomplete draft cannot be posted');
  perform public.journal_save_draft(v_c, jsonb_build_object('id', v_id, 'branch_id', v_b, 'entry_date', tests.jv_today(),
                                                            'description', 'مسودة ٣', 'lines', v_lines_b2));

  -- accountant limited to MAIN
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(), 'lines', v_lines_b2)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'save_draft with a line on an out-of-scope branch => BRANCH_OUT_OF_SCOPE');
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('branch_id', v_b2, 'entry_date', tests.jv_today(), 'lines', v_lines)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'save_draft on an out-of-scope entry branch => BRANCH_OUT_OF_SCOPE');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'journal_post of a draft with an out-of-scope line branch => BRANCH_OUT_OF_SCOPE');
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('id', v_id, 'branch_id', v_b, 'entry_date', tests.jv_today(), 'lines', v_lines)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'editing a draft that has an out-of-scope line => BRANCH_OUT_OF_SCOPE');
  v_id2 := (public.journal_save_draft(v_c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(), 'lines', v_lines)) ->> 'id')::uuid;
  v_p := public.journal_post(v_c, v_id2);
  return next is(v_p ->> 'status', 'posted', 'accountant posts an in-scope entry');
  return next is(v_p -> 'warnings', '[]'::jsonb, 'no warnings for an SDG entry');

  -- cashier has no accounting.journal.post
  perform tests.set_claims(v_cashier);
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(), 'lines', v_lines)),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier cannot save a journal draft');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier cannot post');

  -- owner posts the two-branch draft
  perform tests.set_claims(v_owner);
  v_p := public.journal_post(v_c, v_id);
  return next is(v_p ->> 'status', 'posted', 'journal_post returns posted');
  return next is((select status from public.journal_entries where id = v_id), 'posted', 'the draft row itself is posted');
  return next ok((select number from public.journal_entries where id = v_id) like 'JV-MAIN-%', 'numbered at post');
  return next is((select draft_lines from public.journal_entries where id = v_id), null, 'draft lines cleared at post');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_id), 4, 'lines written at post (two + the inter-branch pair, Task 7b)');
  return next is((select branch_id from public.journal_lines where entry_id = v_id and line_no = 1), v_b2, 'draft line branch kept');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, v_id),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'posting a posted entry => DOCUMENT_NOT_DRAFT');
  return next throws_ok(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('id', v_id, 'branch_id', v_b, 'entry_date', tests.jv_today(), 'lines', v_lines)),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'editing a posted entry => DOCUMENT_NOT_DRAFT');
  return next throws_ok(format($q$select public.journal_post(%L, %L)$q$, v_c, gen_random_uuid()),
    'P0001', 'NOT_FOUND', 'unknown draft => NOT_FOUND');

  -- the accountant cannot reverse it either (line on B2)
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, v_id),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'journal_reverse of an entry with an out-of-scope line => BRANCH_OUT_OF_SCOPE');
  return next lives_ok(format($q$select public.journal_reverse(%L, %L, 'تصحيح')$q$, v_c, v_id2),
    'accountant reverses an in-scope entry');

  -- input shape
  perform tests.set_claims(v_owner);
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('branch_id', v_b, 'entry_date', '2026-02-30', 'lines', v_lines))) @> '[{"field":"entry_date","code":"invalid"}]',
    'invalid date => entry_date/invalid');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('entry_date', tests.jv_today(), 'lines', v_lines))) @> '[{"field":"branch_id","code":"invalid"}]',
    'missing branch => branch_id/invalid');
  return next ok(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(), 'lines', '{}'::jsonb))) @> '[{"field":"lines","code":"invalid"}]',
    'lines not an array => lines/invalid');
end $$;

-- ------------------------------------------------------------------ RATE_STALE warning
create or replace function tests.test_journals_12_rate_stale_warning()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv12@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_id uuid; v_p jsonb;
begin
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (v_c, 'USD', 2600, now() - interval '2 days');
  v_id := (public.journal_save_draft(v_c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today(),
            'lines', jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'debit', 1, 'currency', 'USD'),
                                       jsonb_build_object('account_key', 'cash', 'credit', 2600)))) ->> 'id')::uuid;
  v_p := public.journal_post(v_c, v_id);
  return next is(v_p ->> 'status', 'posted', 'a stale rate does not block posting');
  return next ok(v_p -> 'warnings' @> '[{"code":"RATE_STALE"}]', 'RATE_STALE warning returned');
  return next is((v_p -> 'warnings' -> 0 -> 'detail' ->> 'currency'), 'USD', 'warning names the currency');
end $$;

-- ------------------------------------------------------------------ year rollover on demand (amendment E)
create or replace function tests.test_journals_13_year_rollover()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv13@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_c2 uuid := (tests.acc_new_company('jv13b@x.test') ->> 'company')::uuid;
  v_y int; v_e uuid; v_err jsonb; v_lines jsonb;
begin
  v_y := tests.fp_year(v_c);
  v_lines := jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10));
  v_e := tests.jv_post(v_c, v_lines, make_date(v_y + 1, 1, 1));
  return next is((select status from public.journal_entries where id = v_e), 'posted', 'posting on 1 January of next year works');
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c and start_date = make_date(v_y + 1, 1, 1)
                     and end_date = make_date(v_y + 1, 12, 31) and status = 'open'), 1, 'next fiscal year created, January-December, open');
  return next is((select count(*)::int from public.fiscal_periods p join public.fiscal_years f on f.id = p.fiscal_year_id
                   where p.company_id = v_c and f.start_date = make_date(v_y + 1, 1, 1) and p.status = 'open'), 12,
    'with 12 open periods');
  return next is((select count(*)::int from public.fiscal_periods p
                   where p.company_id = v_c and p.start_date >= make_date(v_y + 1, 1, 1)
                     and (p.start_date <> date_trunc('month', p.start_date)::date
                          or p.end_date <> (date_trunc('month', p.start_date) + interval '1 month - 1 day')::date)), 0,
    'every new period is one calendar month');
  return next is((select status from public.fiscal_years where company_id = v_c and start_date = make_date(v_y, 1, 1)), 'open',
    'the previous year did not have to be closed');
  return next lives_ok(format($q$select tests.jv_post(%L, %L, %L)$q$, v_c, v_lines, make_date(v_y + 1, 7, 9)),
    'another date in the new year posts into the existing year');
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c), 2, 'no third year');
  return next ok(tests.acc_err(format($q$select tests.jv_post(%L, %L, %L)$q$, v_c, v_lines, make_date(v_y + 3, 1, 1)))
                   @> '[{"field":"date","code":"no_fiscal_period"}]', 'two years after the latest year => no_fiscal_period');

  -- a company that only has the current year: a date two years ahead is refused and creates nothing
  v_lines := jsonb_build_array(tests.jv_line(tests.acc_id(v_c2, 'cash'), 'debit', 10), tests.jv_line(tests.acc_id(v_c2, 'sales'), 'credit', 10));
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L, %L)$q$, v_c2, v_lines, make_date(v_y + 2, 1, 1)));
  return next ok(v_err @> '[{"field":"date","code":"no_fiscal_period"}]', 'a date two years ahead => VALIDATION_FAILED no_fiscal_period');
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c2), 1, 'no year was created for it');
  return next ok(tests.acc_err(format($q$select private.assert_period_open(%L, %L)$q$, v_c2, make_date(v_y - 1, 12, 31)))
                   @> '[{"field":"date","code":"no_fiscal_period"}]', 'the year before the first one is not created either');
end $$;

-- ------------------------------------------------------------------ fiscal_year_close (amendment D)
create or replace function tests.test_journals_14_fiscal_year_close()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv14@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_b2 uuid; v_y int; v_fy uuid; v_res jsonb; v_entry uuid; v_m int; v_err jsonb; v_rent uuid; v_d date;
  v_cash uuid := (select id from public.accounts where company_id = v_c and code = '1112');  v_sales uuid := tests.acc_id(v_c, 'sales');
  v_cye uuid := tests.acc_id(v_c, 'current_year_earnings'); v_re uuid := tests.acc_id(v_c, 'retained_earnings');
begin
  v_b2 := tests.jv_branch(v_c, 'B2');
  v_y := tests.fp_year(v_c);
  v_d := make_date(v_y, 6, 15);
  select id into v_fy from public.fiscal_years where company_id = v_c and start_date = make_date(v_y, 1, 1);
  select id into v_rent from public.accounts where company_id = v_c and code = '5221';
  -- MAIN: sales 1000, rent 300 => profit 700; B2: sales 500, rent 700 => loss 200
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 1000), tests.jv_line(v_sales, 'credit', 1000)), v_d);
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_rent, 'debit', 300), tests.jv_line(v_cash, 'credit', 300)), v_d);
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 500, jsonb_build_object('branch_id', v_b2)),
                                               tests.jv_line(v_sales, 'credit', 500, jsonb_build_object('branch_id', v_b2))), v_d);
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_rent, 'debit', 700, jsonb_build_object('branch_id', v_b2)),
                                               tests.jv_line(v_cash, 'credit', 700, jsonb_build_object('branch_id', v_b2))), v_d);
  -- next year activity must not be closed into this year
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 9), tests.jv_line(v_sales, 'credit', 9)), make_date(v_y + 1, 2, 1));

  v_err := tests.acc_err(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, v_fy));
  return next ok(v_err @> '[{"field":"period","code":"open"}]', 'open periods => VALIDATION_FAILED period/open');
  return next is((select status from public.fiscal_years where id = v_fy), 'open', 'year still open');

  for v_m in 1..12 loop
    perform public.fiscal_period_close(v_c, (select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy
                                                and extract(month from p.start_date) = v_m));
  end loop;
  v_res := public.fiscal_year_close(v_c, v_fy);
  v_entry := (v_res ->> 'entry_id')::uuid;
  return next is(v_res ->> 'status', 'closed', 'returns status closed');
  return next is((select status from public.fiscal_years where id = v_fy), 'closed', 'year is closed');
  return next is((select source_type || ':' || source_id::text from public.journal_entries where id = v_entry),
    'year_close:' || v_fy, 'closing entry: source year_close, source_id = the year');
  return next is((select entry_date from public.journal_entries where id = v_entry), make_date(v_y, 12, 31),
    'closing entry dated the last day of the year');
  return next is((select count(*)::int from (
                    select l.account_id, l.branch_id from public.journal_lines l join public.accounts a on a.id = l.account_id
                     where l.company_id = v_c and l.entry_date <= make_date(v_y, 12, 31) and a.type in ('revenue', 'expense')
                     group by l.account_id, l.branch_id having sum(l.debit) - sum(l.credit) <> 0) x), 0,
    'all revenue and expense balances of the year are zero, per branch');
  return next is(tests.jv_bal(v_c, v_rent, v_b), 0::numeric, 'MAIN rent closed');
  return next is(tests.jv_bal(v_c, v_sales, v_b), -9::numeric, 'MAIN sales: only next year''s 9 remain');
  return next is(tests.jv_bal(v_c, v_sales, v_b2), 0::numeric, 'B2 sales closed');
  return next is(tests.jv_bal(v_c, v_rent, v_b2), 0::numeric, 'B2 rent closed');
  return next is(tests.jv_bal(v_c, v_cye), 0::numeric, '3213 is zero');
  return next is(tests.jv_bal(v_c, v_cye, v_b), 0::numeric, '3213 is zero for MAIN');
  return next is(tests.jv_bal(v_c, v_cye, v_b2), 0::numeric, '3213 is zero for B2');
  return next is(tests.jv_bal(v_c, v_re, v_b), -700::numeric, '3212 for MAIN moved by its net income (credit 700)');
  return next is(tests.jv_bal(v_c, v_re, v_b2), 200::numeric, '3212 for B2 moved by its net loss (debit 200)');
  return next ok(exists (select 1 from public.journal_lines where entry_id = v_entry and account_id = v_cye and debit > 0)
                 and exists (select 1 from public.journal_lines where entry_id = v_entry and account_id = v_cye and credit > 0),
    'two steps: P&L -> 3213, then 3213 -> 3212');
  return next is(tests.jv_bal(v_c, v_sales) , -9::numeric, 'next year sales untouched');
  return next is((select count(*)::int from public.fiscal_periods p join public.fiscal_years f on f.id = p.fiscal_year_id
                   where f.company_id = v_c and f.start_date = make_date(v_y + 1, 1, 1)), 12, 'next year exists with 12 periods');

  return next throws_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, v_fy),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'second close => DOCUMENT_NOT_DRAFT');
  return next ok(tests.acc_err(format($q$select public.fiscal_period_reopen(%L, %L, 'x')$q$, v_c,
                   (select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy and extract(month from p.start_date) = 12)))
                 @> '[{"field":"period","code":"year_closed"}]', 'reopen of a period of the closed year is still refused');
  return next ok(tests.acc_err(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, v_entry)) is not null,
    'journal_reverse on the year_close entry => VALIDATION_FAILED');
  return next throws_ok(format($q$select private.reverse_journal(%L, %L, %L, 'x')$q$, v_c, v_entry, make_date(v_y + 1, 3, 1)),
    'P0001', 'VALIDATION_FAILED', 'the engine never reverses a year_close entry');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'year_close' and record_id = v_fy), 1,
    'semantic audit event year_close');
  return next throws_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, gen_random_uuid()),
    'P0001', 'NOT_FOUND', 'unknown year => NOT_FOUND');
end $$;

create or replace function tests.test_journals_15_fiscal_year_close_empty_and_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv15@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_cashier uuid := tests.create_user('jv15c@x.test'); v_fy uuid; v_res jsonb; v_y int; v_m int;
begin
  perform tests.add_member(v_c, v_cashier, 'cashier');
  v_y := tests.fp_year(v_c);
  select id into v_fy from public.fiscal_years where company_id = v_c;
  for v_m in 1..12 loop
    perform public.fiscal_period_close(v_c, tests.fp_period(v_c, v_m));
  end loop;
  perform tests.set_claims(v_cashier);
  return next throws_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, v_fy),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier cannot close a year');
  perform tests.set_claims(v_owner);
  v_res := public.fiscal_year_close(v_c, v_fy);
  return next is((select status from public.fiscal_years where id = v_fy), 'closed', 'a year with no activity closes');
  return next is(v_res ->> 'entry_id', null, 'with no closing entry');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'no entry written');
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c and start_date = make_date(v_y + 1, 1, 1)), 1,
    'the next year is made sure to exist');
end $$;

-- ------------------------------------------------------------------ RLS, grants, signatures
create or replace function tests.test_journals_16_rls_grants()
returns setof text language plpgsql as $$
declare
  ra jsonb := tests.acc_new_company('jv16a@x.test'); v_ca uuid := (ra ->> 'company')::uuid; v_ua uuid := (ra ->> 'user')::uuid;
  v_cb uuid := (tests.acc_new_company('jv16b@x.test') ->> 'company')::uuid; v_scoped uuid := tests.create_user('jv16s@x.test');
  v_b2 uuid; v_own bigint; v_other bigint; v_lines_own bigint; v_lines_other bigint; v_anon bigint; v_sc_e bigint; v_sc_l bigint;
  v_fn text;
begin
  v_b2 := tests.jv_branch(v_ca, 'B2');
  perform tests.add_member(v_ca, v_scoped, 'accountant', array['B2']);
  perform tests.jv_post(v_ca, jsonb_build_array(tests.jv_line(tests.acc_id(v_ca, 'cash'), 'debit', 10),
                                                tests.jv_line(tests.acc_id(v_ca, 'sales'), 'credit', 10)));
  perform tests.jv_post(v_cb, jsonb_build_array(tests.jv_line(tests.acc_id(v_cb, 'cash'), 'debit', 10),
                                                tests.jv_line(tests.acc_id(v_cb, 'sales'), 'credit', 10)));
  perform tests.as_user(v_ua);
  select count(*) into v_own from public.journal_entries where company_id = v_ca;
  select count(*) into v_other from public.journal_entries where company_id = v_cb;
  select count(*) into v_lines_own from public.journal_lines where company_id = v_ca;
  select count(*) into v_lines_other from public.journal_lines where company_id = v_cb;
  perform tests.as_user(v_scoped);
  select count(*) into v_sc_e from public.journal_entries where company_id = v_ca;
  select count(*) into v_sc_l from public.journal_lines where company_id = v_ca;
  perform tests.as_anon();
  begin select count(*) into v_anon from public.journal_lines; exception when others then v_anon := -2; end;
  perform tests.as_postgres();
  return next is(v_own, 1::bigint, 'member sees own entries');
  return next is(v_other, 0::bigint, 'no entries of another company');
  return next is(v_lines_own, 2::bigint, 'member sees own lines');
  return next is(v_lines_other, 0::bigint, 'no lines of another company');
  return next is(v_sc_e, 0::bigint, 'a branch-scoped member does not see entries of other branches');
  return next is(v_sc_l, 0::bigint, 'nor their lines');
  return next is(v_anon, -2::bigint, 'anon cannot read journal_lines');

  foreach v_fn in array array['public.journal_save_draft(uuid, jsonb)', 'public.journal_post(uuid, uuid)',
                              'public.journal_reverse(uuid, uuid, text)', 'public.fiscal_year_close(uuid, uuid)'] loop
    return next ok(has_function_privilege('authenticated', v_fn, 'execute'), v_fn || ' executable by authenticated');
    return next ok(not has_function_privilege('anon', v_fn, 'execute'), v_fn || ' not executable by anon');
  end loop;
  foreach v_fn in array array['private.post_journal(uuid, uuid, date, text, uuid, text, jsonb)',
                              'private.reverse_journal(uuid, uuid, date, text, boolean)', 'private.ensure_fiscal_year(uuid, date)'] loop
    return next ok(not has_function_privilege('authenticated', v_fn, 'execute') and not has_function_privilege('anon', v_fn, 'execute'),
      v_fn || ' not executable by API roles');
  end loop;
  return next is((select count(*)::int from pg_trigger t
                   where t.tgrelid in ('public.journal_entries'::regclass, 'public.journal_lines'::regclass)
                     and not t.tgisinternal and t.tgfoid = 'private.audit_trigger'::regproc), 2,
    'both tables have the audit trigger');
end $$;

-- ------------------------------------------------------------------ one rate per currency per document (F, review I1)
create or replace function tests.test_journals_17_one_rate_per_currency()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv17@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_rent uuid; v_cash uuid := tests.acc_id(v_c, 'cash'); v_err jsonb; v_e uuid;
begin
  select id into v_rent from public.accounts where company_id = v_c and code = '5221';
  perform public.exchange_rate_set(v_c, 'USD', 2650);

  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c, jsonb_build_array(
             tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD","exchange_rate":2650}'),
             tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD","exchange_rate":2700}'),
             tests.jv_line(v_cash, 'credit', 5350))));
  return next ok(v_err @> '[{"field":"exchange_rate","code":"conflict","line":2}]',
    'two explicit USD rates (2650, 2700) in one document => exchange_rate/conflict');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c, jsonb_build_array(
             tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD","exchange_rate":2700}'),
             tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD"}'),
             tests.jv_line(v_cash, 'credit', 5350))));
  return next ok(v_err @> '[{"field":"exchange_rate","code":"conflict","line":2}]',
    'explicit 2700 then a looked-up line (current 2650) => conflict');
  v_err := tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, v_c, jsonb_build_array(
             tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD"}'),
             tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD","exchange_rate":2700}'),
             tests.jv_line(v_cash, 'credit', 5350))));
  return next ok(v_err @> '[{"field":"exchange_rate","code":"conflict","line":2}]',
    'a looked-up line (2650) then explicit 2700 => conflict');

  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD","exchange_rate":2650}'),
           tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD"}'),
           tests.jv_line(v_cash, 'credit', 5300)));
  return next is((select count(distinct exchange_rate)::int from public.journal_lines where entry_id = v_e and currency = 'USD'), 1,
    'an explicit rate equal to the current one is the same rate: posts');
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(v_rent, 'debit', 1, '{"currency":"USD","exchange_rate":2700}'),
           tests.jv_line(v_rent, 'debit', 2, '{"currency":"USD","exchange_rate":2700}'),
           tests.jv_line(v_cash, 'credit', 8100)));
  return next is((select max(exchange_rate) from public.journal_lines where entry_id = v_e), 2700::numeric,
    'one explicit rate on every USD line (even if not the current one) posts');
end $$;

-- ------------------------------------------------------------------ the deferred check is role-independent (review I2)
-- The bundle is one rolled-back transaction, so the commit-time check is forced with SET CONSTRAINTS ALL IMMEDIATE while
-- the session role is the branch-scoped member (as when that member's transaction commits).
create or replace function tests.test_journals_18_balance_check_as_scoped_member()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv18@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_acct uuid := tests.create_user('jv18a@x.test');
  v_b2 uuid; v_b3 uuid; v_id uuid; v_e uuid; v_res text; v_seen bigint;
  v_cash uuid := (select id from public.accounts where company_id = v_c and code = '1112');  v_sales uuid := tests.acc_id(v_c, 'sales');
begin
  return next ok((select p.prosecdef and coalesce(p.proconfig, '{}') @> array['search_path=""']
                    from pg_proc p where p.oid = 'private.check_entry_balanced'::regproc),
    'check_entry_balanced is SECURITY DEFINER with search_path = ''''');
  return next ok(not has_function_privilege('authenticated', 'private.check_entry_balanced()', 'execute')
                 and not has_function_privilege('anon', 'private.check_entry_balanced()', 'execute')
                 and not exists (select 1 from pg_proc p, aclexplode(p.proacl) a
                                  where p.oid = 'private.check_entry_balanced'::regproc and a.grantee = 0),
    'check_entry_balanced: no EXECUTE for public, anon or authenticated');

  v_b2 := tests.jv_branch(v_c, 'B2');
  v_b3 := tests.jv_branch(v_c, 'B3');
  perform tests.add_member(v_c, v_acct, 'accountant', array['B2', 'B3']);

  -- the scoped member posts through the RPCs, lines in two branches
  perform tests.set_claims(v_acct);
  v_id := (public.journal_save_draft(v_c, jsonb_build_object('branch_id', v_b2, 'entry_date', tests.jv_today(),
            'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 40, jsonb_build_object('branch_id', v_b3)),
                                       tests.jv_line(v_sales, 'credit', 40)))) ->> 'id')::uuid;
  perform public.journal_post(v_c, v_id);
  -- the owner posts an entry whose header (B2) the member sees but one of whose lines (MAIN) it does not,
  -- and one entirely on MAIN (header hidden from the member)
  perform tests.set_claims(v_owner);
  v_id := (public.journal_save_draft(v_c, jsonb_build_object('branch_id', v_b2, 'entry_date', tests.jv_today(),
            'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 15), tests.jv_line(v_sales, 'credit', 15,
                                       jsonb_build_object('branch_id', v_main))))) ->> 'id')::uuid;
  perform public.journal_post(v_c, v_id);
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(v_cash, 'debit', 5), tests.jv_line(v_sales, 'credit', 5)));

  perform tests.as_user(v_acct);
  select count(*) into v_seen from public.journal_lines where company_id = v_c;
  perform tests.as_postgres();
  return next is(v_seen, 6::bigint, 'precondition: the member sees only the 6 lines of its branches (of 10, inter-branch pairs included)');

  -- valid entries pass the check evaluated as the scoped member
  begin
    perform tests.as_user(v_acct);
    set constraints all immediate;
    raise exception using message = 'BALANCED_OK';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'BALANCED_OK', 'valid entries (some lines/headers invisible to the member) pass when checked as that member');

  perform tests.as_postgres();
  set constraints all deferred;
end $$;

-- separate test (own savepoint): the only pending check is the hidden unbalanced entry, so nothing else can raise
create or replace function tests.test_journals_19_hidden_unbalanced_caught_as_scoped_member()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('jv19@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_acct uuid := tests.create_user('jv19a@x.test'); v_e uuid; v_res text; v_seen bigint;
  v_cash uuid := tests.acc_id(v_c, 'cash'); v_sales uuid := tests.acc_id(v_c, 'sales');
begin
  perform tests.jv_branch(v_c, 'B2');
  perform tests.add_member(v_c, v_acct, 'accountant', array['B2']);
  -- an unbalanced entry whose header and lines the member cannot see is still caught as that member
  v_e := gen_random_uuid();
  insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id, posted_at)
  values (v_e, v_c, v_main, tests.jv_today(), 'T-18', 'posted', 'test', v_e, now());
  insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                    currency, amount_currency, exchange_rate)
  values (v_c, v_e, 1, v_cash, v_main, tests.jv_today(), 100, 0, 'SDG', 100, 1),
         (v_c, v_e, 2, v_sales, v_main, tests.jv_today(), 0, 99, 'SDG', 99, 1);
  perform tests.as_user(v_acct);
  select count(*) into v_seen from public.journal_entries where id = v_e;
  perform tests.as_postgres();
  return next is(v_seen, 0::bigint, 'precondition: the member cannot see the entry header');
  begin
    perform tests.as_user(v_acct);
    set constraints all immediate;
    raise exception using message = 'NOT_CHECKED';
  exception when others then v_res := sqlerrm; end;
  return next is(v_res, 'UNBALANCED_ENTRY', 'an unbalanced hidden entry is caught when checked as the scoped member');
  perform tests.as_postgres();
  set constraints all deferred;
end $$;
