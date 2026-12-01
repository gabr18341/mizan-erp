-- T002 Task 2: fiscal years and periods.
-- Uses tests.acc_new_company / tests.acc_id from accounts.test.sql (functions are created before any test runs).
-- fiscal_year_close and the on-demand year rollover (Task 4) are tested in journals.test.sql.

create or replace function tests.fp_year(p_company uuid)
returns int language sql stable as
$$ select extract(year from min(start_date))::int from public.fiscal_years where company_id = p_company $$;

create or replace function tests.fp_period(p_company uuid, p_month int)
returns uuid language sql stable as
$$ select p.id from public.fiscal_periods p
    where p.company_id = p_company and extract(month from p.start_date) = p_month $$;

-- ------------------------------------------------------------------ onboarding: one year, 12 contiguous open months
create or replace function tests.test_periods_01_onboarding_year_and_periods()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per1@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_year int := extract(year from (now() at time zone 'Africa/Khartoum'))::int;
  v_fy public.fiscal_years; v_req uuid; v_u uuid; v_r1 jsonb; v_r2 jsonb;
begin
  select * into v_fy from public.fiscal_years where company_id = v_c;
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c), 1, 'one fiscal year');
  return next is(v_fy.start_date, make_date(v_year, 1, 1), 'year starts on 1 January of the current year (Africa/Khartoum)');
  return next is(v_fy.end_date, make_date(v_year, 12, 31), 'year ends on 31 December');
  return next is(v_fy.status, 'open', 'year is open');
  return next is((select count(*)::int from public.fiscal_periods where company_id = v_c and fiscal_year_id = v_fy.id), 12, '12 periods');
  return next is((select count(*)::int from public.fiscal_periods where company_id = v_c), 12, 'no periods outside the year');
  return next is((select count(*)::int from public.fiscal_periods where company_id = v_c and status = 'open'), 12, 'all periods open');
  return next is((select min(start_date) from public.fiscal_periods where company_id = v_c), v_fy.start_date, 'first period starts with the year');
  return next is((select max(end_date) from public.fiscal_periods where company_id = v_c), v_fy.end_date, 'last period ends with the year');
  -- contiguous: each period starts the day after the previous one ends (no gaps, no overlaps)
  return next is(
    (select count(*)::int from (
       select p.start_date, lag(p.end_date) over (order by p.start_date) as prev_end
         from public.fiscal_periods p where p.company_id = v_c) x
      where x.prev_end is not null and x.start_date <> x.prev_end + 1), 0,
    'periods are contiguous: no gaps and no overlaps');
  return next is(
    (select count(*)::int from public.fiscal_periods p
      where p.company_id = v_c
        and (p.start_date <> date_trunc('month', p.start_date)::date
             or p.end_date <> (date_trunc('month', p.start_date) + interval '1 month - 1 day')::date)), 0,
    'every period is exactly one calendar month');

  -- a replay with the same request_id returns the original company and creates no second year
  v_req := gen_random_uuid();
  v_u := tests.create_user('per1b@x.test');
  perform tests.set_claims(v_u);
  v_r1 := public.onboarding_create_company(jsonb_build_object('request_id', v_req, 'name', 'x', 'branch_name', 'y'));
  v_r2 := public.onboarding_create_company(jsonb_build_object('request_id', v_req, 'name', 'x', 'branch_name', 'y'));
  return next is(v_r2 ->> 'company_id', v_r1 ->> 'company_id', 'replay returns the same company');
  return next is((select count(*)::int from public.fiscal_years where company_id = (v_r1 ->> 'company_id')::uuid), 1,
    'replay creates no second year');
  return next is((select count(*)::int from public.fiscal_periods where company_id = (v_r1 ->> 'company_id')::uuid), 12,
    'replay creates no extra periods');
end $$;

-- ------------------------------------------------------------------ assert_period_open
create or replace function tests.test_periods_02_assert_period_open()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per2@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_y int; v_detail text;
begin
  v_y := tests.fp_year(v_c);
  return next lives_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(v_y, 3, 15)),
    'open period: no error');

  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, 3));
  return next throws_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(v_y, 3, 15)),
    'P0001', 'PERIOD_CLOSED', 'closed period => PERIOD_CLOSED');
  return next throws_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(v_y, 3, 1)),
    'P0001', 'PERIOD_CLOSED', 'first day of the closed period => PERIOD_CLOSED');
  return next throws_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(v_y, 3, 31)),
    'P0001', 'PERIOD_CLOSED', 'last day of the closed period => PERIOD_CLOSED');
  return next lives_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(v_y, 4, 1)),
    'neighbouring open period unaffected');
  return next lives_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(v_y, 2, 28)),
    'previous open period unaffected');

  -- a date outside every period is not postable either; it is a data error, not a closed period
  begin
    perform private.assert_period_open(v_c, make_date(v_y + 5, 1, 1));
    return next fail('a date with no fiscal period must be rejected');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'no fiscal period for the date => VALIDATION_FAILED');
    return next is(v_detail::jsonb -> 'errors' -> 0 ->> 'code', 'no_fiscal_period', 'code no_fiscal_period');
  end;
  return next throws_ok(format($q$select private.assert_period_open(%L, null)$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'null date => VALIDATION_FAILED');

  -- another company's closed period does not affect this one
  return next lives_ok(
    format($q$select private.assert_period_open(%L, %L)$q$,
           (tests.acc_new_company('per2b@x.test') ->> 'company')::uuid, make_date(v_y, 3, 15)),
    'periods are per company');

  return next ok(not has_function_privilege('authenticated', 'private.assert_period_open(uuid, date)', 'execute')
                 and not has_function_privilege('anon', 'private.assert_period_open(uuid, date)', 'execute'),
    'assert_period_open is not executable by API roles');
  return next ok(not has_function_privilege('authenticated', 'private.first_open_date(uuid, date)', 'execute')
                 and not has_function_privilege('anon', 'private.first_open_date(uuid, date)', 'execute'),
    'first_open_date is not executable by API roles');
end $$;

-- ------------------------------------------------------------------ first_open_date
create or replace function tests.test_periods_03_first_open_date()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per3@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_y int; v_m int; v_detail text;
begin
  v_y := tests.fp_year(v_c);
  return next is(private.first_open_date(v_c, make_date(v_y, 3, 15)), make_date(v_y, 3, 15),
    'open period: the date itself');

  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, 3));
  return next is(private.first_open_date(v_c, make_date(v_y, 3, 15)), make_date(v_y, 4, 1),
    'March closed: 15 March => 1 April');
  return next is(private.first_open_date(v_c, make_date(v_y, 3, 1)), make_date(v_y, 4, 1), 'first day of the closed month => 1 April');
  return next is(private.first_open_date(v_c, make_date(v_y, 3, 31)), make_date(v_y, 4, 1), 'last day of the closed month => 1 April');
  return next is(private.first_open_date(v_c, make_date(v_y, 4, 10)), make_date(v_y, 4, 10), 'April still open: the date itself');
  return next is(private.first_open_date(v_c, make_date(v_y, 2, 10)), make_date(v_y, 2, 10), 'earlier open period: the date itself');

  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, 4));
  return next is(private.first_open_date(v_c, make_date(v_y, 3, 15)), make_date(v_y, 5, 1),
    'March and April closed: 15 March => 1 May (skips consecutive closed periods)');

  -- no open period at or after the date: PERIOD_CLOSED (the function never returns a date that cannot be posted to)
  for v_m in 5..12 loop
    perform public.fiscal_period_close(v_c, tests.fp_period(v_c, v_m));
  end loop;
  begin
    perform private.first_open_date(v_c, make_date(v_y, 3, 15));
    return next fail('no open period left: must raise');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'PERIOD_CLOSED', 'no open period on or after the date => PERIOD_CLOSED');
    return next is(v_detail::jsonb ->> 'reason', 'no_open_period', 'detail reason no_open_period');
  end;
  -- January and February are still open and before the date: they do not count as "later"
  return next is(private.first_open_date(v_c, make_date(v_y, 1, 20)), make_date(v_y, 1, 20), 'open January: the date itself');
  begin
    perform private.first_open_date(v_c, make_date(v_y, 12, 31));
    return next fail('31 December with everything closed after January: must raise');
  exception when others then
    return next is(sqlerrm, 'PERIOD_CLOSED', 'only earlier periods open => PERIOD_CLOSED');
  end;
end $$;

-- ------------------------------------------------------------------ fiscal_period_close
create or replace function tests.test_periods_04_close()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('per4acct@x.test'); v_cash uuid := tests.create_user('per4cash@x.test');
  v_out uuid := tests.create_user('per4out@x.test');
  v_other jsonb := tests.acc_new_company('per4b@x.test');
  v_p uuid; v_res jsonb; v_row public.fiscal_periods;
begin
  perform tests.add_member(v_c, v_acct, 'accountant');
  perform tests.add_member(v_c, v_cash, 'cashier');
  v_p := tests.fp_period(v_c, 6);

  -- cashier has no accounting.period.close
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.fiscal_period_close(%L, %L)$q$, v_c, v_p),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier cannot close a period');
  perform tests.set_claims(v_out);
  return next throws_ok(format($q$select public.fiscal_period_close(%L, %L)$q$, v_c, v_p),
    'P0001', 'NOT_A_MEMBER', 'a non-member cannot close a period');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.fiscal_period_close(%L, %L)$q$, v_c, v_p),
    'P0001', 'NOT_AUTHENTICATED', 'anonymous cannot close a period');
  return next is((select status from public.fiscal_periods where id = v_p), 'open', 'still open after the rejected attempts');

  -- accountant closes
  perform tests.set_claims(v_acct);
  v_res := public.fiscal_period_close(v_c, v_p);
  select * into v_row from public.fiscal_periods where id = v_p;
  return next is(v_row.status, 'closed', 'accountant closes the period');
  return next is(v_res ->> 'status', 'closed', 'result reports closed');
  return next is(v_res ->> 'id', v_p::text, 'result carries the period id');
  return next ok(v_row.closed_at is not null, 'closed_at is set');
  return next is(v_row.closed_by, v_acct, 'closed_by is the closer');
  return next is((select count(*)::int from audit.log
                   where company_id = v_c and table_name = 'fiscal_periods' and record_id = v_p and action = 'update'), 1,
    'closing is audited');

  -- closing a closed period is a no-op
  return next lives_ok(format($q$select public.fiscal_period_close(%L, %L)$q$, v_c, v_p), 'closing again is idempotent');
  return next is((select count(*)::int from audit.log
                   where company_id = v_c and table_name = 'fiscal_periods' and record_id = v_p and action = 'update'), 1,
    'idempotent close writes no second audit row');

  -- a period of another company is invisible to this company's accountant
  return next throws_ok(
    format($q$select public.fiscal_period_close(%L, %L)$q$, v_c, tests.fp_period((v_other ->> 'company')::uuid, 6)),
    'P0001', 'NOT_FOUND', 'period of another company => NOT_FOUND');
  return next throws_ok(format($q$select public.fiscal_period_close(%L, %L)$q$, v_c, gen_random_uuid()),
    'P0001', 'NOT_FOUND', 'unknown period => NOT_FOUND');
  return next is((select status from public.fiscal_periods where id = tests.fp_period((v_other ->> 'company')::uuid, 6)),
    'open', 'the other company''s period was not touched');

  -- sequential behaviour of the lock: once closed, posting into the period is refused
  perform tests.set_claims(v_owner);
  return next throws_ok(
    format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(tests.fp_year(v_c), 6, 10)),
    'P0001', 'PERIOD_CLOSED', 'close, then assert_period_open => PERIOD_CLOSED');
end $$;

-- ------------------------------------------------------------------ fiscal_period_reopen
create or replace function tests.test_periods_05_reopen()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('per5acct@x.test');
  v_p uuid; v_res jsonb; v_row public.fiscal_periods; v_log audit.log; v_detail text;
begin
  perform tests.add_member(v_c, v_acct, 'accountant');
  v_p := tests.fp_period(v_c, 5);
  perform public.fiscal_period_close(v_c, v_p);

  -- the accountant may close but not reopen
  perform tests.set_claims(v_acct);
  begin
    perform public.fiscal_period_reopen(v_c, v_p, 'تصحيح');
    return next fail('accountant must not reopen');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'INSUFFICIENT_PERMISSION', 'reopen by an accountant => INSUFFICIENT_PERMISSION');
    return next is(v_detail::jsonb ->> 'permission', 'owner', 'detail names the owner requirement');
  end;
  return next is((select status from public.fiscal_periods where id = v_p), 'closed', 'still closed');

  -- owner: the reason is mandatory
  perform tests.set_claims(v_owner);
  return next throws_ok(format($q$select public.fiscal_period_reopen(%L, %L, null)$q$, v_c, v_p),
    'P0001', 'VALIDATION_FAILED', 'null reason => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.fiscal_period_reopen(%L, %L, %L)$q$, v_c, v_p, '   '),
    'P0001', 'VALIDATION_FAILED', 'blank reason => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.fiscal_period_reopen(%L, %L, %L)$q$, v_c, v_p, repeat('x', 501)),
    'P0001', 'VALIDATION_FAILED', 'reason longer than 500 characters => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.fiscal_period_reopen(%L, %L, %L)$q$, v_c, gen_random_uuid(), 'سبب'),
    'P0001', 'NOT_FOUND', 'unknown period => NOT_FOUND');
  return next is((select status from public.fiscal_periods where id = v_p), 'closed', 'still closed after invalid attempts');

  v_res := public.fiscal_period_reopen(v_c, v_p, '  تصحيح قيد مفقود  ');
  select * into v_row from public.fiscal_periods where id = v_p;
  return next is(v_row.status, 'open', 'owner reopens the period');
  return next is(v_res ->> 'status', 'open', 'result reports open');
  return next ok(v_row.closed_at is null and v_row.closed_by is null, 'closed_at and closed_by are cleared');
  return next lives_ok(format($q$select private.assert_period_open(%L, %L)$q$, v_c, make_date(tests.fp_year(v_c), 5, 20)),
    'after reopening, posting is allowed again');

  -- the reason is in the audit log, with who did it
  select * into v_log from audit.log
   where company_id = v_c and table_name = 'fiscal_periods' and record_id = v_p and action = 'period_reopen';
  return next ok(v_log.id is not null, 'a period_reopen audit event exists');
  return next is(v_log.new_data ->> 'reason', 'تصحيح قيد مفقود', 'the (trimmed) reason is recorded');
  return next is(v_log.user_id, v_owner, 'audit event carries the owner');
  return next ok(v_log.member_id is not null, 'audit event carries the member');

  -- reopening an open period: no-op, no second event
  return next lives_ok(format($q$select public.fiscal_period_reopen(%L, %L, %L)$q$, v_c, v_p, 'مرة أخرى'),
    'reopening an open period is idempotent');
  return next is((select count(*)::int from audit.log
                   where company_id = v_c and record_id = v_p and action = 'period_reopen'), 1,
    'idempotent reopen writes no second event');

  -- a closed year freezes its periods
  update public.fiscal_years set status = 'closed' where company_id = v_c;
  update public.fiscal_periods set status = 'closed', closed_at = now() where id = v_p;
  return next throws_ok(format($q$select public.fiscal_period_reopen(%L, %L, %L)$q$, v_c, v_p, 'سبب'),
    'P0001', 'VALIDATION_FAILED', 'a period of a closed year cannot be reopened');
end $$;

-- ------------------------------------------------------------------ constraints
create or replace function tests.test_periods_06_constraints()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per6@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_other uuid := (tests.acc_new_company('per6b@x.test') ->> 'company')::uuid;
  v_fy uuid; v_y int;
begin
  select id into v_fy from public.fiscal_years where company_id = v_c;
  v_y := tests.fp_year(v_c);
  return next throws_ok(format($q$insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
                                  values (%L, %L, %L, %L)$q$, v_c, v_fy, make_date(v_y, 1, 1), make_date(v_y, 1, 31)),
    '23505', null, 'a period start date is unique per company');
  return next throws_ok(format($q$insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
                                  values (%L, %L, %L, %L)$q$, v_other, v_fy, make_date(v_y + 1, 1, 1), make_date(v_y + 1, 1, 31)),
    '23503', null, 'a period cannot point at another company''s year');
  return next throws_ok(format($q$insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
                                  values (%L, %L, %L, %L)$q$, v_c, v_fy, make_date(v_y + 1, 2, 10), make_date(v_y + 1, 2, 1)),
    '23514', null, 'end date before start date is rejected');
  return next throws_ok(format($q$insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, status)
                                  values (%L, %L, %L, %L, 'weird')$q$, v_c, v_fy, make_date(v_y + 1, 2, 1), make_date(v_y + 1, 2, 28)),
    '23514', null, 'status must be open or closed');
  return next throws_ok(format($q$insert into public.fiscal_years (company_id, start_date, end_date, status)
                                  values (%L, %L, %L, 'weird')$q$, v_c, make_date(v_y + 1, 1, 1), make_date(v_y + 1, 12, 31)),
    '23514', null, 'year status must be open or closed');
  return next throws_ok(format($q$insert into public.fiscal_years (company_id, start_date, end_date)
                                  values (%L, %L, %L)$q$, v_c, make_date(v_y, 1, 1), make_date(v_y, 12, 31)),
    '23505', null, 'a year start date is unique per company');
  return next throws_ok(format($q$insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, status, closed_at)
                                  values (%L, %L, %L, %L, 'open', now())$q$, v_c, v_fy, make_date(v_y + 1, 3, 1), make_date(v_y + 1, 3, 31)),
    '23514', null, 'an open period has no closed_at');
end $$;

-- ------------------------------------------------------------------ RLS, grants, audit, signatures
create or replace function tests.test_periods_07_rls_grants_signatures()
returns setof text language plpgsql as $$
declare
  ra jsonb := tests.acc_new_company('per7a@x.test'); v_ca uuid := (ra ->> 'company')::uuid; v_ua uuid := (ra ->> 'user')::uuid;
  v_cb uuid := (tests.acc_new_company('per7b@x.test') ->> 'company')::uuid;
  v_own_fy bigint; v_other_fy bigint; v_own_p bigint; v_other_p bigint; v_anon bigint;
  v_ins text; v_upd text; v_del text; v_insy text;
begin
  perform tests.as_user(v_ua);
  select count(*) into v_own_fy from public.fiscal_years where company_id = v_ca;
  select count(*) into v_other_fy from public.fiscal_years where company_id = v_cb;
  select count(*) into v_own_p from public.fiscal_periods where company_id = v_ca;
  select count(*) into v_other_p from public.fiscal_periods where company_id = v_cb;
  begin
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    values (v_ca, gen_random_uuid(), '2090-01-01', '2090-01-31');
    v_ins := 'allowed';
  exception when others then v_ins := sqlstate; end;
  begin
    update public.fiscal_periods set status = 'closed' where company_id = v_ca;
    v_upd := 'allowed';
  exception when others then v_upd := sqlstate; end;
  begin
    delete from public.fiscal_periods where company_id = v_ca;
    v_del := 'allowed';
  exception when others then v_del := sqlstate; end;
  begin
    insert into public.fiscal_years (company_id, start_date, end_date) values (v_ca, '2090-01-01', '2090-12-31');
    v_insy := 'allowed';
  exception when others then v_insy := sqlstate; end;
  perform tests.as_anon();
  begin
    select count(*) into v_anon from public.fiscal_periods;
  exception when others then v_anon := -2; end;
  perform tests.as_postgres();

  return next is(v_own_fy, 1::bigint, 'member sees own fiscal year');
  return next is(v_other_fy, 0::bigint, 'member sees no fiscal year of another company');
  return next is(v_own_p, 12::bigint, 'member sees own 12 periods');
  return next is(v_other_p, 0::bigint, 'member sees no periods of another company');
  return next is(v_ins, '42501', 'direct insert into fiscal_periods is denied');
  return next is(v_upd, '42501', 'direct update of fiscal_periods is denied');
  return next is(v_del, '42501', 'direct delete from fiscal_periods is denied');
  return next is(v_insy, '42501', 'direct insert into fiscal_years is denied');
  return next is(v_anon, -2::bigint, 'anon cannot read fiscal_periods');

  return next ok(has_function_privilege('authenticated', 'public.fiscal_period_close(uuid, uuid)', 'execute')
                 and has_function_privilege('authenticated', 'public.fiscal_period_reopen(uuid, uuid, text)', 'execute'),
    'authenticated can execute the period RPCs');
  return next ok(not has_function_privilege('anon', 'public.fiscal_period_close(uuid, uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.fiscal_period_reopen(uuid, uuid, text)', 'execute'),
    'anon cannot execute the period RPCs');
  return next ok(has_function_privilege('authenticated', 'public.fiscal_year_close(uuid, uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.fiscal_year_close(uuid, uuid)', 'execute'),
    'fiscal_year_close (Task 4) is executable by authenticated only');
  return next is((select count(*)::int from pg_trigger t
                   where t.tgrelid in ('public.fiscal_years'::regclass, 'public.fiscal_periods'::regclass)
                     and not t.tgisinternal and t.tgfoid = 'private.audit_trigger'::regproc), 2,
    'both tables have the audit trigger');
end $$;

-- ------------------------------------------------------------------ locking
-- One session cannot show a second session blocking, so the locking is proven as far as one session allows:
--  (a) the function sources take the row lock before they read/modify the status, and
--  (b) when the pgrowlocks extension is available, assert_period_open leaves a real FOR SHARE lock on the period row
--      (and none before it ran).
-- Not proven here: that a second session's close actually waits for / is refused by the first's share lock.
-- (fiscal_period_close's FOR UPDATE is replaced by the UPDATE's own tuple version, so only (a) applies to it.)
create or replace function tests.test_periods_08_locking()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('per8@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_p uuid; v_y int; v_have boolean := true;
  v_src_open text := pg_get_functiondef('private.assert_period_open(uuid, date)'::regprocedure);
  v_src_close text := pg_get_functiondef('public.fiscal_period_close(uuid, uuid)'::regprocedure);
  v_src_reopen text := pg_get_functiondef('public.fiscal_period_reopen(uuid, uuid, text)'::regprocedure);
  v_before int; v_after int; v_modes text;
begin
  v_y := tests.fp_year(v_c);
  v_p := tests.fp_period(v_c, 8);

  return next matches(v_src_open, 'for share', 'assert_period_open selects the period row FOR SHARE');
  return next ok(v_src_open !~* 'for update', 'assert_period_open does not take FOR UPDATE');
  return next matches(v_src_close, 'for update', 'fiscal_period_close selects the period row FOR UPDATE');
  return next matches(v_src_reopen, 'for update', 'fiscal_period_reopen selects the period row FOR UPDATE');
  return next ok(position('for update' in lower(v_src_close)) < position('update public.fiscal_periods' in lower(v_src_close)),
    'fiscal_period_close locks before it updates');

  begin
    create extension if not exists pgrowlocks with schema extensions;
  exception when others then
    v_have := false;
  end;
  if not v_have then
    return next skip('pgrowlocks is not available: only the source-level lock checks ran', 3);
    return;
  end if;

  select count(*)::int into v_before from extensions.pgrowlocks('public.fiscal_periods') l
   where l.locked_row = (select p.ctid from public.fiscal_periods p where p.id = v_p);
  return next is(v_before, 0, 'no row lock on the period before assert_period_open');

  perform private.assert_period_open(v_c, make_date(v_y, 8, 15));

  select count(*)::int, string_agg(l.modes::text, ' ') into v_after, v_modes
    from extensions.pgrowlocks('public.fiscal_periods') l
   where l.locked_row = (select p.ctid from public.fiscal_periods p where p.id = v_p);
  return next is(v_after, 1, 'assert_period_open locks the period row');
  return next ok(v_modes ilike '%share%' and v_modes not ilike '%key share%' and v_modes not ilike '%update%',
    'the lock is a row-level FOR SHARE (modes: ' || coalesce(v_modes, 'none') || ')');
  return next is((select count(*)::int from extensions.pgrowlocks('public.fiscal_periods') l
                   where l.locked_row = (select p.ctid from public.fiscal_periods p where p.id = tests.fp_period(v_c, 9))), 0,
    'other periods are not locked');
end $$;
