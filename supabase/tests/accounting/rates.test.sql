-- T002 Task 3: exchange rates and the money rounding library.
-- Uses tests.acc_new_company from accounts.test.sql. The 20 vectors below are a verbatim copy of
-- src/lib/money/vectors.json (a Vitest test asserts the two are identical).

-- ------------------------------------------------------------------ shared vectors (SQL side)
create or replace function tests.test_rates_01_vectors()
returns setof text language plpgsql as $t$
declare
  v_vectors constant jsonb := $vec$
[
  { "in": "2.005", "scale": 2, "out": "2.01" },
  { "in": "-2.005", "scale": 2, "out": "-2.01" },
  { "in": "2.004", "scale": 2, "out": "2.00" },
  { "in": "2.015", "scale": 2, "out": "2.02" },
  { "in": "0.005", "scale": 2, "out": "0.01" },
  { "in": "-0.005", "scale": 2, "out": "-0.01" },
  { "in": "1.995", "scale": 2, "out": "2.00" },
  { "in": "100", "scale": 2, "out": "100.00" },
  { "in": "0", "scale": 2, "out": "0.00" },
  { "in": "1234567.895", "scale": 2, "out": "1234567.90" },
  { "in": "2.5", "scale": 0, "out": "3" },
  { "in": "-2.5", "scale": 0, "out": "-3" },
  { "in": "2.345", "scale": 3, "out": "2.345" },
  { "in": "0.12345678", "scale": 4, "out": "0.1235" },
  { "in": "13249.5", "step": "50", "out": "13250" },
  { "in": "13224.99", "step": "50", "out": "13200" },
  { "in": "13225", "step": "50", "out": "13250" },
  { "in": "-13225", "step": "50", "out": "-13250" },
  { "in": "2.675", "step": "0.05", "out": "2.70" },
  { "in": "7", "step": "0", "out": "7.00" }
]
$vec$::jsonb;
  v jsonb;
  v_got numeric;
begin
  return next is(jsonb_array_length(v_vectors), 20, '20 shared vectors');
  for v in select e from jsonb_array_elements(v_vectors) e loop
    if v ? 'step' then
      v_got := private.round_to_step((v ->> 'in')::numeric, (v ->> 'step')::numeric);
      return next is(v_got, (v ->> 'out')::numeric, format('round_to_step(%s, %s) = %s', v ->> 'in', v ->> 'step', v ->> 'out'));
    else
      v_got := private.round_money((v ->> 'in')::numeric, (v ->> 'scale')::int);
      return next is(v_got, (v ->> 'out')::numeric, format('round_money(%s, %s) = %s', v ->> 'in', v ->> 'scale', v ->> 'out'));
    end if;
  end loop;
end $t$;

-- ------------------------------------------------------------------ round_money / round_to_step details
create or replace function tests.test_rates_02_rounding_details()
returns setof text language plpgsql as $t$
begin
  return next is(private.round_money(2.005), 2.01::numeric, 'default scale is 2');
  return next is(private.round_money(-2.005), -2.01::numeric, 'ties go away from zero for negatives');
  return next is(private.round_money(null), null::numeric, 'null in, null out');
  return next is(scale(private.round_money(2.1)), 2, 'result carries the requested scale');
  return next is(private.round_to_step(7, null), 7.00::numeric, 'null step => round_money');
  return next is(private.round_to_step(2.005, 0), 2.01::numeric, 'zero step => round_money');
  return next is(private.round_to_step(13249.5, -50), 13250::numeric, 'negative step uses its absolute value');
  return next is(private.round_to_step(null, 50), null::numeric, 'null value => null');
  return next ok(
    (select p.provolatile = 'i' from pg_proc p where p.oid = 'private.round_money(numeric, integer)'::regprocedure),
    'round_money is immutable');
  return next ok(
    (select p.provolatile = 'i' from pg_proc p where p.oid = 'private.round_to_step(numeric, numeric)'::regprocedure),
    'round_to_step is immutable');
  return next ok(not has_function_privilege('authenticated', 'private.round_money(numeric, integer)', 'execute')
                 and not has_function_privilege('anon', 'private.round_money(numeric, integer)', 'execute')
                 and not has_function_privilege('authenticated', 'private.round_to_step(numeric, numeric)', 'execute'),
    'rounding functions are not executable by API roles');
end $t$;

-- ------------------------------------------------------------------ exchange_rate_set: validation
create or replace function tests.test_rates_03_set_validation()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('rt3@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_detail text; v_res jsonb;
begin
  -- rate <= 0 / null / too many decimals / too large
  begin
    perform public.exchange_rate_set(v_c, 'USD', 0);
    return next fail('rate 0 must be rejected');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'rate 0 => VALIDATION_FAILED');
    return next is(v_detail::jsonb -> 'errors' -> 0 ->> 'field', 'rate', 'field is rate');
  end;
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', -5)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'negative rate => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'null rate => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', 2650.123456789)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'more than 8 decimals => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', 1000000000000)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'rate >= 1e12 => VALIDATION_FAILED');
  -- currency
  begin
    perform public.exchange_rate_set(v_c, 'SDG', 1);
    return next fail('SDG must be rejected');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'SDG rate cannot be set');
    return next is(v_detail::jsonb -> 'errors' -> 0 ->> 'field', 'currency', 'field is currency');
  end;
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'EUR', 3000)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'only USD is supported');
  return next throws_ok(format($q$select public.exchange_rate_set(%L, null, 3000)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'null currency => VALIDATION_FAILED');
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c), 0, 'nothing was written by the rejected calls');

  -- a valid call
  v_res := public.exchange_rate_set(v_c, 'USD', 2650.5);
  return next is(v_res ->> 'currency', 'USD', 'result currency');
  return next is((v_res ->> 'rate')::numeric, 2650.5::numeric, 'result rate');
  return next ok(v_res ->> 'id' is not null and v_res ->> 'effective_at' is not null, 'result carries id and effective_at');
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c), 1, 'one row written');
  return next is((select entered_by from public.exchange_rates where company_id = v_c), (r ->> 'user')::uuid, 'entered_by is the caller');
  return next is((select count(*)::int from audit.log where company_id = v_c and table_name = 'exchange_rates' and action = 'insert'), 1,
    'the insert is audited');
end $t$;

-- ------------------------------------------------------------------ exchange_rate_set: authorization
create or replace function tests.test_rates_04_set_authorization()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('rt4@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_acct uuid := tests.create_user('rt4acct@x.test'); v_cash uuid := tests.create_user('rt4cash@x.test');
  v_out uuid := tests.create_user('rt4out@x.test');
begin
  perform tests.add_member(v_c, v_acct, 'accountant');
  perform tests.add_member(v_c, v_cash, 'cashier');

  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', 2650)$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier lacks rates.manage');
  perform tests.set_claims(v_out);
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', 2650)$q$, v_c),
    'P0001', 'NOT_A_MEMBER', 'a non-member cannot set a rate');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.exchange_rate_set(%L, 'USD', 2650)$q$, v_c),
    'P0001', 'NOT_AUTHENTICATED', 'anonymous cannot set a rate');
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c), 0, 'rejected calls wrote nothing');

  perform tests.set_claims(v_acct);
  return next lives_ok(format($q$select public.exchange_rate_set(%L, 'USD', 2650)$q$, v_c), 'accountant sets a rate');
  return next is((select entered_by from public.exchange_rates where company_id = v_c), v_acct, 'entered_by is the accountant');
  perform tests.set_claims((r ->> 'user')::uuid);
  return next lives_ok(format($q$select public.exchange_rate_set(%L, 'USD', 2700)$q$, v_c), 'owner sets a rate');

  -- the signature is stable and the RPC is granted to authenticated only
  return next ok(has_function_privilege('authenticated', 'public.exchange_rate_set(uuid, text, numeric)', 'execute')
                 and not has_function_privilege('anon', 'public.exchange_rate_set(uuid, text, numeric)', 'execute'),
    'exchange_rate_set: authenticated yes, anon no');
end $t$;

-- ------------------------------------------------------------------ rate limit
create or replace function tests.test_rates_05_rate_limit()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('rt5@x.test'); v_c uuid := (r ->> 'company')::uuid;
  i int; v_ok boolean := true; v_state text; v_msg text;
begin
  begin
    for i in 1..60 loop
      perform public.exchange_rate_set(v_c, 'USD', 2000 + i);
    end loop;
  exception when others then v_ok := false;
  end;
  return next ok(v_ok, '60 calls within the hour pass');
  begin
    perform public.exchange_rate_set(v_c, 'USD', 3000);
    return next fail('the 61st call must be limited');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    v_msg := sqlerrm;
    return next is(v_state, 'PT429', '61st call => PT429');
    return next is(v_msg, 'RATE_LIMITED', 'message RATE_LIMITED');
  end;
  -- the limit is per company: another company is unaffected
  return next lives_ok(
    format($q$select public.exchange_rate_set(%L, 'USD', 2650)$q$,
           (tests.acc_new_company('rt5b@x.test') ->> 'company')::uuid),
    'another company is not limited');
end $t$;

-- ------------------------------------------------------------------ current_rate / rate_age_minutes
create or replace function tests.test_rates_06_current_rate()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('rt6@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_o jsonb := tests.acc_new_company('rt6b@x.test'); v_c2 uuid := (v_o ->> 'company')::uuid;
  v_t0 timestamptz := now() - interval '3 hours';
  v_detail text;
begin
  perform tests.set_claims((r ->> 'user')::uuid);

  -- SDG is always 1, with or without rows; age 0
  return next is(private.current_rate(v_c, 'SDG', clock_timestamp()), 1::numeric, 'SDG => 1');
  return next throws_ok(format($q$select private.current_rate(%L, 'USD', null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'null instant => VALIDATION_FAILED');
  return next is(private.rate_age_minutes(v_c, 'SDG', clock_timestamp()), 0, 'SDG age is 0');

  -- no USD rate yet
  begin
    perform private.current_rate(v_c, 'USD', clock_timestamp());
    return next fail('no rate must raise');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'no rate => VALIDATION_FAILED');
    return next is(v_detail::jsonb -> 'errors' -> 0 ->> 'field', 'exchange_rate', 'field is exchange_rate');
  end;
  return next is(private.rate_age_minutes(v_c, 'USD', clock_timestamp()), null::int, 'no rate => age null');
  return next throws_ok(format($q$select private.current_rate(%L, 'EUR', clock_timestamp())$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'unsupported currency => VALIDATION_FAILED');
  return next throws_ok(format($q$select private.current_rate(%L, null, clock_timestamp())$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'null currency => VALIDATION_FAILED');

  -- two rates on the same day: the latest wins; asking earlier returns the first
  insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
  values (v_c, 'USD', 2600, v_t0, (r ->> 'user')::uuid),
         (v_c, 'USD', 2650, v_t0 + interval '2 hours', (r ->> 'user')::uuid),
         (v_c2, 'USD', 9999, v_t0 + interval '2 hours 30 minutes', (v_o ->> 'user')::uuid);
  return next is(private.current_rate(v_c, 'USD', clock_timestamp()), 2650::numeric, 'now => the latest rate');
  return next is(private.current_rate(v_c, 'USD', v_t0 + interval '1 hour'), 2600::numeric, 'earlier than the second => the first');
  return next is(private.current_rate(v_c, 'USD', v_t0 + interval '2 hours'), 2650::numeric, 'at the exact instant of a rate => that rate');
  return next is(private.current_rate(v_c, 'USD', v_t0), 2600::numeric, 'at the exact instant of the first rate');
  return next throws_ok(format($q$select private.current_rate(%L, 'USD', %L)$q$, v_c, v_t0 - interval '1 minute'),
    'P0001', 'VALIDATION_FAILED', 'before the first rate => VALIDATION_FAILED');
  return next is(private.current_rate(v_c2, 'USD', clock_timestamp()), 9999::numeric, 'rates are per company');
  return next is(private.current_rate(v_c, 'USD', clock_timestamp()), 2650::numeric, 'another company''s rate does not leak');

  -- age in whole minutes since the rate in force
  -- final fix wave: measured at v_t0 + 3 h (= now(), the transaction start), not at clock_timestamp(): in the one-transaction suite the clock
  -- is minutes past now(), so the age grew with the suite's elapsed time (failed once in 5 local runs at 62 minutes)
  return next is(private.rate_age_minutes(v_c, 'USD', v_t0 + interval '3 hours'), 60, 'age is 60 minutes');
  return next ok(private.rate_age_minutes(v_c, 'USD', v_t0 + interval '2 hours 30 minutes') = 30, 'age at a given instant');
  return next is(private.rate_age_minutes(v_c, 'USD', v_t0 + interval '1 hour'), 60, 'age relative to p_at uses the rate in force then');

  -- the stale threshold of the PRD is 24 hours = 1440 minutes; RATE_STALE itself is raised by the journal engine
  return next is(private.rate_age_minutes(v_c, 'USD', v_t0 + interval '2 hours' + interval '26 hours'), 26 * 60,
    'a rate 26 hours old reports 1560 minutes (> 1440 = RATE_STALE for the engine)');

  return next ok(
    (select bool_and(p.provolatile = 's' and p.pronargs = 3 and p.pronargdefaults = 0) from pg_proc p
      where p.oid in ('private.current_rate(uuid, text, timestamptz)'::regprocedure,
                      'private.rate_age_minutes(uuid, text, timestamptz)'::regprocedure)),
    'both helpers are STABLE with a required p_at (no default instant)');
  return next ok(not has_function_privilege('authenticated', 'private.current_rate(uuid, text, timestamptz)', 'execute')
                 and not has_function_privilege('anon', 'private.current_rate(uuid, text, timestamptz)', 'execute')
                 and not has_function_privilege('authenticated', 'private.rate_age_minutes(uuid, text, timestamptz)', 'execute'),
    'rate helpers are not executable by API roles');
end $t$;

-- ------------------------------------------------------------------ append-only history, RLS, table shape
create or replace function tests.test_rates_07_history_rls_shape()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('rt7@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_o jsonb := tests.acc_new_company('rt7b@x.test'); v_c2 uuid := (v_o ->> 'company')::uuid;
  v_id uuid; v_n int; v_state text;
begin
  perform tests.set_claims(v_u);
  perform public.exchange_rate_set(v_c, 'USD', 2600);
  perform public.exchange_rate_set(v_c, 'USD', 2650);
  insert into public.exchange_rates (company_id, currency, rate, entered_by) values (v_c2, 'USD', 5000, (v_o ->> 'user')::uuid);
  perform tests.set_claims(v_u);
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c), 2, 'a new rate is a new row (history kept)');
  select id into v_id from public.exchange_rates where company_id = v_c order by effective_at limit 1;

  -- the same-transaction pair is ordered by clock time: the second call is the later rate
  return next is(private.current_rate(v_c, 'USD', clock_timestamp()), 2650::numeric, 'two rates in one transaction: the later call wins');

  -- RLS: members read their own company only; nobody writes through the API
  perform tests.as_user(v_u);
  select count(*) into v_n from public.exchange_rates;
  return next is(v_n, 2, 'a member sees only their own company''s rates');
  begin
    insert into public.exchange_rates (company_id, currency, rate, entered_by) values (v_c, 'USD', 1, v_u);
    return next fail('direct insert must be denied');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    return next is(v_state, '42501', 'direct insert denied');
  end;
  begin
    update public.exchange_rates set rate = 1 where id = v_id;
    return next fail('direct update must be denied');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    return next is(v_state, '42501', 'direct update denied');
  end;
  begin
    delete from public.exchange_rates where id = v_id;
    return next fail('direct delete must be denied');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    return next is(v_state, '42501', 'direct delete denied');
  end;
  perform tests.as_postgres();
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c), 2, 'history intact');

  perform tests.as_anon();
  begin
    perform 1 from public.exchange_rates limit 1;
    return next fail('anon must not read rates');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    return next is(v_state, '42501', 'anon cannot read exchange_rates');
  end;
  perform tests.as_postgres();

  -- constraints (as owner of the table)
  return next throws_ok(format($q$insert into public.exchange_rates (company_id, currency, rate) values (%L, 'USD', 0)$q$, v_c),
    '23514', null, 'check: rate > 0');
  return next throws_ok(format($q$insert into public.exchange_rates (company_id, currency, rate) values (%L, 'SDG', 1)$q$, v_c),
    '23514', null, 'check: currency = USD');
  return next throws_ok(format($q$insert into public.exchange_rates (company_id, currency, rate) values (%L, 'USD', 1)$q$, gen_random_uuid()),
    '23503', null, 'FK: company must exist');
  return next is((select format_type(a.atttypid, a.atttypmod) from pg_attribute a
                   where a.attrelid = 'public.exchange_rates'::regclass and a.attname = 'rate'),
    'numeric(20,8)', 'rate is numeric(20,8)');
  return next ok(exists (select 1 from pg_class c where c.oid = 'public.exchange_rates'::regclass and c.relrowsecurity and c.relforcerowsecurity),
    'RLS enabled and forced');
  return next ok(exists (select 1 from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
                          where i.indrelid = 'public.exchange_rates'::regclass and a.attname = 'company_id'),
    'an index leads with company_id');
end $t$;
