-- T002 follow-up C: opening import across the fiscal-year start (migration 20261216000003).
-- Uses tests.ob_row / ob_errs / ob_validate / ob_apply / ob_jan1 (taxes_opening.test.sql), tests.obb / obb_rows / obb_tb
-- (opening_batches.test.sql), tests.acc_new_company / acc_id / acc_err (accounts.test.sql), tests.jv_bal
-- (journals.test.sql) and tests.fp_period (periods.test.sql).
--
-- The cross-year state is built the way the engine itself leaves it: the previous calendar year is added as a fiscal
-- year with 12 open months (as onboarding / fiscal_year_close create years), and batch 1 of an import is posted in it
-- through the same private functions opening_balances_apply uses (opening_rows + post_journal on 1 January of that year,
-- source 'opening', source_id md5(import:1)) with its opening_import_batches row -- exactly what apply wrote on the last
-- day of that year before the import stopped. now() cannot be moved inside a test.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the previous calendar year as a fiscal year (12 open months); returns its id
create or replace function tests.obc_prev_year(p_company uuid, p_back int default 1)
returns uuid language plpgsql as $$
declare
  v_y int := extract(year from tests.ob_jan1(p_company))::int - p_back; v_fy uuid;
begin
  select f.id into v_fy from public.fiscal_years f where f.company_id = p_company and f.start_date = make_date(v_y, 1, 1);
  if v_fy is null then
    insert into public.fiscal_years (company_id, start_date, end_date) values (p_company, make_date(v_y, 1, 1), make_date(v_y, 12, 31))
    returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select p_company, v_fy, (make_date(v_y, 1, 1) + make_interval(months => m.n))::date,
           ((make_date(v_y, 1, 1) + make_interval(months => m.n + 1))::date - 1)
      from generate_series(0, 11) as m(n);
  end if;
  return v_fy;
end $$;

-- batch 1 of an import of p_batch_count batches, posted in the previous fiscal year by p_user; returns the import id
create or replace function tests.obc_old_import(p_company uuid, p_user uuid, p_rows jsonb, p_batch_count int, p_back int default 1)
returns uuid language plpgsql as $$
declare
  v_imp uuid := gen_random_uuid(); v_fy uuid := tests.obc_prev_year(p_company, p_back); v_date date; v_res jsonb; v_entry uuid;
begin
  select f.start_date into v_date from public.fiscal_years f where f.id = v_fy;
  perform tests.set_claims(p_user);
  v_res := private.opening_rows(p_company, p_rows);
  v_entry := private.post_journal(p_company, (v_res -> 'lines' -> 0 ->> 'branch_id')::uuid, v_date, 'opening',
                                  md5(v_imp::text || ':1')::uuid, 'الأرصدة الافتتاحية — الدفعة 1 من ' || p_batch_count, v_res -> 'lines');
  insert into public.opening_import_batches (company_id, fiscal_year_id, import_id, batch_no, batch_count, row_count, rows_md5,
                                             entry_id, result, created_by)
  values (p_company, v_fy, v_imp, 1, p_batch_count, jsonb_array_length(p_rows), md5(p_rows::text), v_entry,
          jsonb_build_object('entry_id', v_entry, 'entry_date', v_date,
                             'number', (select e.number from public.journal_entries e where e.id = v_entry),
                             'lines', jsonb_array_length(v_res -> 'lines'), 'difference', (v_res ->> 'net')::numeric,
                             'warnings', '[]'::jsonb,
                             'import', jsonb_build_object('import_id', v_imp, 'batch_no', 1, 'batch_count', p_batch_count,
                                                          'complete', p_batch_count = 1)),
          p_user);
  return v_imp;
end $$;

-- the trial balance of the previous fiscal year (rows with a closing balance)
create or replace function tests.obc_tb_prev(p_company uuid)
returns text language plpgsql as $$
declare v_y int := extract(year from tests.ob_jan1(p_company))::int - 1;
begin
  return (select coalesce(string_agg((r ->> 'code') || ':' || trim_scale((r ->> 'closing_debit')::numeric) || ':'
                                     || trim_scale((r ->> 'closing_credit')::numeric), ',' order by r ->> 'code' collate "C"), '')
            from jsonb_array_elements(public.report_trial_balance(p_company, jsonb_build_object(
                   'from', make_date(v_y, 1, 1)::text, 'to', make_date(v_y, 12, 31)::text)) -> 'rows') r
           where (r ->> 'closing_debit')::numeric <> 0 or (r ->> 'closing_credit')::numeric <> 0);
end $$;

create or replace function tests.obc_err(p_company uuid)
returns jsonb language plpgsql stable as $$
begin
  return jsonb_build_object('field', 'opening', 'code', 'incomplete_previous_year',
                            'fiscal_year', (tests.ob_jan1(p_company) - interval '1 year')::date, 'applied', 1, 'batch_count', 2);
end $$;

-- ------------------------------------------------------------------ a new opening is refused, both forms
create or replace function tests.test_opening_cross_year_01_refused()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_n bigint; v_res jsonb;
begin
  perform tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 2);
  select count(*) into v_n from public.journal_entries where company_id = v_c;
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1) || tests.obb_rows(3)))),
    jsonb_build_array(tests.obc_err(v_c)), 'apply (batch form, a new import) => incomplete_previous_year with year, applied, batch_count');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb_rows(1))),
    jsonb_build_array(tests.obc_err(v_c)), 'apply (array form) => the same');
  v_res := tests.ob_validate(v_c, tests.obb_rows(1));
  return next is(v_res -> 'valid', 'false'::jsonb, 'validate (array): not valid');
  return next ok(v_res -> 'errors' @> jsonb_build_array(tests.obc_err(v_c)), 'validate (array) reports it');
  v_res := tests.ob_validate(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1)));
  return next ok(v_res -> 'errors' @> jsonb_build_array(tests.obc_err(v_c)), 'validate (batch, a new import) reports it');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_n, 'nothing written');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c), 1, 'no state row added');
end $$;

-- ------------------------------------------------------------------ the old import: replay yes, continuing no
create or replace function tests.test_opening_cross_year_02_old_import()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_imp uuid; v_res jsonb; v_audit bigint; v_n bigint;
begin
  v_imp := tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 2);
  select count(*) into v_audit from audit.log where company_id = v_c;
  select count(*) into v_n from public.journal_entries where company_id = v_c;
  -- a lost-answer resend of the committed batch 1 still replays
  v_res := tests.ob_apply(v_c, tests.obb(v_imp, 1, 2, tests.obb_rows(1)));
  return next is((v_res ->> 'replayed')::boolean, true, 'resend of the committed old batch 1 => replayed');
  return next is(v_res - 'replayed', (select result from public.opening_import_batches where import_id = v_imp), 'the stored result');
  return next is((select count(*) from audit.log where company_id = v_c), v_audit, 'no audit row');
  v_res := tests.ob_validate(v_c, tests.obb(v_imp, 1, 2, tests.obb_rows(1)));
  return next is(v_res -> 'import' ->> 'state', 'replay', 'validate: the old batch 1 is a replay');
  return next is(v_res -> 'errors', '[]'::jsonb, 'validate: no error for the replay (neither the year conflict nor this code)');
  -- continuing in the new year is refused
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_imp, 2, 2, tests.obb_rows(2)))),
    jsonb_build_array(tests.obc_err(v_c)), 'apply batch 2 of the old import in the new year => incomplete_previous_year');
  v_res := tests.ob_validate(v_c, tests.obb(v_imp, 2, 2, tests.obb_rows(2)));
  return next is(v_res -> 'errors', jsonb_build_array(tests.obc_err(v_c)), 'validate batch 2: only this code (no import_id conflict)');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_n, 'nothing written');
end $$;

-- ------------------------------------------------------------------ undo: owner only
create or replace function tests.test_opening_cross_year_03_undo_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('obc3a@x.test');
begin
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 2);
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'خطأ')$q$, v_c), 'P0001', 'INSUFFICIENT_PERMISSION',
    'an accountant cannot undo the previous-year import');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and status = 'reversed'), 0, 'nothing reversed');
end $$;

-- ------------------------------------------------------------------ undo by the owner
create or replace function tests.test_opening_cross_year_04_undo()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_prev date; v_tb text; v_imp uuid; v_res jsonb; v_entry uuid; v_ev audit.log%rowtype; v_fy uuid;
begin
  v_fy := tests.obc_prev_year(v_c);
  v_prev := (tests.ob_jan1(v_c) - interval '1 year')::date;
  v_tb := tests.obc_tb_prev(v_c);
  v_imp := tests.obc_old_import(v_c, v_u, tests.obb_rows(1) || tests.obb_rows(3), 2);
  select entry_id into v_entry from public.opening_import_batches where import_id = v_imp;
  return next isnt(tests.obc_tb_prev(v_c), v_tb, 'the old batch is in the previous year''s books');
  perform tests.set_claims(v_u);
  v_res := public.opening_balances_undo(v_c, 'دفعة ناقصة من السنة الماضية');
  return next is(v_res ->> 'fiscal_year', v_prev::text, 'the result names the previous year');
  return next is((v_res ->> 'reversed')::int, 1, 'its one entry reversed');
  return next is(v_res -> 'entry_ids', jsonb_build_array(v_entry), 'entry_ids = the old batch entry');
  return next is((select status from public.journal_entries where id = v_entry), 'reversed', 'the original is reversed');
  return next is((select entry_date from public.journal_entries where reversal_of = v_entry), v_prev, 'the reversal is dated the old opening date');
  return next is(tests.obc_tb_prev(v_c), v_tb, 'the previous year''s trial balance is back to its pre-import state');
  select * into v_ev from audit.log where company_id = v_c and action = 'opening_undo';
  return next is(v_ev.record_id, v_fy, 'opening_undo on the previous fiscal year');
  return next is(v_ev.new_data ->> 'reason', 'دفعة ناقصة من السنة الماضية', 'with the reason');
  return next is(v_ev.new_data ->> 'fiscal_year', v_prev::text, 'and the year');
  return next is(v_ev.new_data -> 'entry_ids', jsonb_build_array(v_entry), 'and the entry ids');
  return next is((select count(*)::int from public.opening_import_batches where import_id = v_imp and undone_at is not null), 1, 'its batch marked undone');
  -- a new import in the current year now goes through
  v_res := tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1) || tests.obb_rows(3)));
  return next is((v_res -> 'import' ->> 'complete')::boolean, true, 'a new import in the current year succeeds');
  return next is(v_res ->> 'entry_date', tests.ob_jan1(v_c)::text, 'dated this year');
end $$;

-- ------------------------------------------------------------------ both a previous-year partial and a current-year opening
create or replace function tests.test_opening_cross_year_05_both_years()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_res jsonb; v_cur uuid; v_lines jsonb;
begin
  perform tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 2);
  -- the double import that may already exist on a database (posted before this migration): an opening of this year
  v_lines := private.opening_rows(v_c, tests.obb_rows(1)) -> 'lines';
  v_cur := private.post_journal(v_c, (v_lines -> 0 ->> 'branch_id')::uuid, tests.ob_jan1(v_c), 'opening',
             (select f.id from public.fiscal_years f where f.company_id = v_c and f.start_date = tests.ob_jan1(v_c)), 'الأرصدة الافتتاحية', v_lines);
  v_res := public.opening_balances_undo(v_c, 'الأولى');
  return next is(v_res ->> 'fiscal_year', (tests.ob_jan1(v_c) - interval '1 year')::date::text, 'first undo: the previous-year partial import');
  return next is((select status from public.journal_entries where id = v_cur), 'posted', 'the current-year opening is untouched by it');
  v_res := public.opening_balances_undo(v_c, 'الثانية');
  return next is(v_res ->> 'fiscal_year', tests.ob_jan1(v_c)::text, 'second undo: the current year');
  return next is(v_res -> 'entry_ids', jsonb_build_array(v_cur), 'its opening entry');
  return next is(tests.acc_err(format($q$select public.opening_balances_undo(%L, 'x')$q$, v_c)),
    '[{"field":"opening","code":"nothing_to_undo"}]'::jsonb, 'then nothing is left');
end $$;

-- ------------------------------------------------------------------ closed period / closed year of the previous year
create or replace function tests.test_opening_cross_year_06_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc6@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  r2 jsonb := tests.acc_new_company('obc6b@x.test'); v_c2 uuid := (r2 ->> 'company')::uuid; v_u2 uuid := (r2 ->> 'user')::uuid;
  v_fy uuid; v_p record; v_err text;
begin
  -- January of the previous year closed => the engine's PERIOD_CLOSED
  perform tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 2);
  perform tests.set_claims(v_u);
  perform public.fiscal_period_close(v_c, (select p.id from public.fiscal_periods p where p.company_id = v_c
                                            and p.start_date = (tests.ob_jan1(v_c) - interval '1 year')::date));
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'x')$q$, v_c), 'P0001', 'PERIOD_CLOSED',
    'the old opening date in a closed period => PERIOD_CLOSED');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c and undone_at is null), 1, 'still active');
  -- the whole previous year closed => PERIOD_CLOSED {reason: year_closed}; nothing is reopened. fiscal_year_close now
  -- refuses such a year (test 09), so the state is the one a database may hold from before this migration: the year is
  -- marked closed directly.
  v_fy := tests.obc_prev_year(v_c2);
  perform tests.obc_old_import(v_c2, v_u2, tests.obb_rows(1), 2);
  perform tests.set_claims(v_u2);
  for v_p in select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy loop
    perform public.fiscal_period_close(v_c2, v_p.id);
  end loop;
  return next is(tests.acc_err(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c2, v_fy)),
    '[{"field":"opening","code":"incomplete_import","applied":1,"batch_count":2}]'::jsonb, 'closing that year is refused (the guard)');
  update public.fiscal_years set status = 'closed' where id = v_fy;
  return next is((select status from public.fiscal_years where id = v_fy), 'closed', 'the previous year is closed (pre-guard state)');
  begin
    perform public.opening_balances_undo(v_c2, 'x');
    v_err := 'no error';
  exception when others then
    get stacked diagnostics v_err = pg_exception_detail;
    v_err := sqlerrm || ' ' || v_err;
  end;
  return next ok(v_err like 'PERIOD_CLOSED %year_closed%',
    'a closed previous year => PERIOD_CLOSED with reason year_closed');
  return next is((select status from public.fiscal_years where id = v_fy), 'closed', 'the year stays closed');
  return next is((select count(*)::int from public.fiscal_periods where fiscal_year_id = v_fy and status = 'open'), 0, 'no period reopened');
end $$;

-- ------------------------------------------------------------------ a COMPLETE previous-year import neither blocks nor is undone
create or replace function tests.test_opening_cross_year_07_complete_previous()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc7@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_imp uuid; v_old uuid; v_res jsonb;
begin
  v_imp := tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 1);   -- 1 of 1: complete
  select entry_id into v_old from public.opening_import_batches where import_id = v_imp;
  return next is(tests.ob_validate(v_c, tests.obb_rows(2)) -> 'valid', 'true'::jsonb, 'validate: not blocked');
  v_res := tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(2)));
  return next is((v_res -> 'import' ->> 'complete')::boolean, true, 'a new import this year succeeds');
  v_res := public.opening_balances_undo(v_c, 'هذه السنة');
  return next is(v_res ->> 'fiscal_year', tests.ob_jan1(v_c)::text, 'undo targets the current year');
  return next is((select status from public.journal_entries where id = v_old), 'posted', 'the complete previous-year import is not touched');
  return next is((select count(*)::int from public.opening_import_batches where import_id = v_imp and undone_at is null), 1, 'its state row stays active');
end $$;

-- ------------------------------------------------------------------ no previous-year import: unchanged (Task B assertions)
create or replace function tests.test_opening_cross_year_08_unchanged()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc8@x.test'); v_c uuid := (r ->> 'company')::uuid; v_res jsonb; v_n bigint;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  return next is(tests.ob_validate(v_c, tests.obb_rows(1)) -> 'valid', 'true'::jsonb, 'validate: valid');
  v_res := tests.ob_apply(v_c, tests.obb_rows(1));
  return next is((select source_id from public.journal_entries where id = (v_res ->> 'entry_id')::uuid),
    (select f.id from public.fiscal_years f where f.company_id = v_c and f.start_date = tests.ob_jan1(v_c)), 'legacy apply as before');
  select count(*) into v_n from public.journal_entries where company_id = v_c;
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb_rows(2)),
    'P0001', 'DUPLICATE', 'a second array apply => DUPLICATE, as before');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_n, 'nothing more written');
  v_res := public.opening_balances_undo(v_c, 'x');
  return next is((v_res ->> 'reversed')::int, 1, 'undo of the current year as before');
  return next is(v_res ->> 'fiscal_year', tests.ob_jan1(v_c)::text, 'and names the current year');
end $$;

-- ------------------------------------------------------------------ 1 January: the current fiscal year not created yet
create or replace function tests.test_opening_cross_year_09_new_year_pending()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc9@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_res jsonb;
begin
  -- the company's only year becomes LAST year (as taxes_opening test 12 does): today belongs to no year yet
  update public.fiscal_periods set start_date = (start_date - interval '1 year')::date,
         end_date = ((start_date - interval '1 year') + interval '1 month' - interval '1 day')::date where company_id = v_c;
  update public.fiscal_years set start_date = (start_date - interval '1 year')::date, end_date = (end_date - interval '1 year')::date
   where company_id = v_c;
  perform tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 2);     -- batch 1 of 2 posted on 1 January of last year
  v_res := tests.ob_validate(v_c, tests.obb_rows(2));
  return next is(v_res -> 'fiscal_year_pending', 'true'::jsonb, 'validate: the current year is pending');
  return next ok(v_res -> 'errors' @> jsonb_build_array(tests.obc_err(v_c)), 'validate: incomplete_previous_year reported');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(2)))),
    jsonb_build_array(tests.obc_err(v_c)), 'apply refused before the year is created');
  return next is((select count(*)::int from public.fiscal_years where company_id = v_c), 1, 'no fiscal year created by the refused apply');
  v_res := public.opening_balances_undo(v_c, 'سنة جديدة');
  return next is(v_res ->> 'fiscal_year', (tests.ob_jan1(v_c) - interval '1 year')::date::text, 'undo works without the current year');
end $$;

-- ------------------------------------------------------------------ two incomplete earlier imports; changed rows / another user
create or replace function tests.test_opening_cross_year_10_two_imports_conflicts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc10@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('obc10a@x.test'); v_old2 uuid; v_old1 uuid; v_res jsonb;
begin
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  v_old2 := tests.obc_old_import(v_c, v_u, tests.obb_rows(1), 3, 2);   -- two years ago, 1 of 3
  v_old1 := tests.obc_old_import(v_c, v_u, tests.obb_rows(2), 2, 1);   -- last year, 1 of 2
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb_rows(3))),
    jsonb_build_array(tests.obc_err(v_c)), 'the latest earlier year is reported first');
  -- the old batch 1 with changed rows, or by another user: conflicts, as in Task B (no replay)
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_old1, 1, 2, tests.obb_rows(3)))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'old batch 1 with changed rows => import_id/conflict');
  v_res := tests.ob_validate(v_c, tests.obb(v_old1, 1, 2, tests.obb_rows(3)));
  return next ok(v_res -> 'errors' @> '[{"field":"import_id","code":"conflict"}]'::jsonb, 'validate: the same conflict');
  perform tests.set_claims(v_acct);
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_old1, 1, 2, tests.obb_rows(2)))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'old batch 1 resent by another user => import_id/conflict');
  perform tests.set_claims(v_u);
  v_res := public.opening_balances_undo(v_c, 'الأحدث');
  return next is(v_res ->> 'fiscal_year', (tests.ob_jan1(v_c) - interval '1 year')::date::text, 'first undo: last year');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb_rows(3))) -> 0 ->> 'fiscal_year',
    (tests.ob_jan1(v_c) - interval '2 years')::date::text, 'then the older incomplete import blocks');
  v_res := public.opening_balances_undo(v_c, 'الأقدم');
  return next is(v_res ->> 'fiscal_year', (tests.ob_jan1(v_c) - interval '2 years')::date::text, 'second undo: two years ago');
  return next lives_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb_rows(3)), 'then a new opening goes through');
end $$;

-- ------------------------------------------------------------------ fiscal_year_close refuses a year with an incomplete import
create or replace function tests.test_opening_cross_year_11_year_close_guard()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obc11@x.test'); v_c uuid := (r ->> 'company')::uuid; v_u uuid := (r ->> 'user')::uuid;
  r2 jsonb := tests.acc_new_company('obc11b@x.test'); v_c2 uuid := (r2 ->> 'company')::uuid; v_u2 uuid := (r2 ->> 'user')::uuid;
  r3 jsonb := tests.acc_new_company('obc11c@x.test'); v_c3 uuid := (r3 ->> 'company')::uuid; v_u3 uuid := (r3 ->> 'user')::uuid;
  r4 jsonb := tests.acc_new_company('obc11d@x.test'); v_c4 uuid := (r4 ->> 'company')::uuid; v_u4 uuid := (r4 ->> 'user')::uuid;
  v_imp uuid := gen_random_uuid(); v_fy uuid; v_p record;
begin
  -- this year: batch 1 of 2 applied through the RPC
  perform tests.set_claims(v_u);
  perform tests.ob_apply(v_c, tests.obb(v_imp, 1, 2, tests.obb_rows(1)));
  v_fy := (select f.id from public.fiscal_years f where f.company_id = v_c and f.start_date = tests.ob_jan1(v_c));
  return next is(tests.acc_err(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, v_fy)),
    '[{"field":"opening","code":"incomplete_import","applied":1,"batch_count":2}]'::jsonb, 'close refused while the import is incomplete');
  return next is((select status from public.fiscal_years where id = v_fy), 'open', 'the year stays open');
  -- the import completes: the guard no longer applies (then the usual rule: every period closed)
  perform tests.ob_apply(v_c, tests.obb(v_imp, 2, 2, tests.obb_rows(2)));
  return next is(tests.acc_err(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, v_fy)) -> 0 ->> 'code', 'open',
    'after completion only the open-periods rule speaks');
  for v_p in select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy loop perform public.fiscal_period_close(v_c, v_p.id); end loop;
  return next lives_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c, v_fy), 'a year with a complete import closes');
  -- the owner undoes the incomplete import: the year closes
  perform tests.set_claims(v_u2);
  perform tests.ob_apply(v_c2, tests.obb(gen_random_uuid(), 1, 2, tests.obb_rows(1)));
  perform public.opening_balances_undo(v_c2, 'ناقص');
  v_fy := (select f.id from public.fiscal_years f where f.company_id = v_c2 and f.start_date = tests.ob_jan1(v_c2));
  for v_p in select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy loop perform public.fiscal_period_close(v_c2, v_p.id); end loop;
  return next lives_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c2, v_fy), 'after the owner''s undo the year closes');
  -- no import at all, and a complete single-batch import: unaffected
  perform tests.set_claims(v_u3);
  v_fy := (select f.id from public.fiscal_years f where f.company_id = v_c3);
  for v_p in select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy loop perform public.fiscal_period_close(v_c3, v_p.id); end loop;
  return next lives_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c3, v_fy), 'no import: closes as before');
  perform tests.set_claims(v_u4);
  perform tests.ob_apply(v_c4, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1)));
  v_fy := (select f.id from public.fiscal_years f where f.company_id = v_c4 and f.start_date = tests.ob_jan1(v_c4));
  for v_p in select p.id from public.fiscal_periods p where p.fiscal_year_id = v_fy loop perform public.fiscal_period_close(v_c4, v_p.id); end loop;
  return next lives_ok(format($q$select public.fiscal_year_close(%L, %L)$q$, v_c4, v_fy), 'a complete single-batch import: closes');
  return next ok(has_function_privilege('authenticated', 'public.fiscal_year_close(uuid, uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.fiscal_year_close(uuid, uuid)', 'execute'), 'grants unchanged');
end $$;
