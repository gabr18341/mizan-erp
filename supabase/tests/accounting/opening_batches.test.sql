-- T002 follow-up B: opening balances in batches + owner undo (migration 20261216000002).
-- Uses tests.ob_row / ob_errs / ob_validate / ob_apply / ob_jan1 (taxes_opening.test.sql), tests.acc_new_company / acc_id /
-- acc_err (accounts.test.sql), tests.jv_* (journals.test.sql) and tests.fp_period (periods.test.sql).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the batch-form payload
create or replace function tests.obb(p_import uuid, p_no int, p_count int, p_rows jsonb)
returns jsonb language sql immutable as
$$ select jsonb_build_object('import_id', p_import, 'batch_no', p_no, 'batch_count', p_count, 'rows', p_rows) $$;

-- "code:closing_debit:closing_credit,..." of the trial balance over the current year (rows with a closing balance)
create or replace function tests.obb_tb(p_company uuid)
returns text language plpgsql as $$
begin
  return (select coalesce(string_agg((r ->> 'code') || ':' || trim_scale((r ->> 'closing_debit')::numeric) || ':' || trim_scale((r ->> 'closing_credit')::numeric), ','
                                     order by r ->> 'code' collate "C"), '')
            from jsonb_array_elements(public.report_trial_balance(p_company, jsonb_build_object(
                   'from', tests.ob_jan1(p_company)::text,
                   'to', (tests.ob_jan1(p_company) + interval '1 year - 1 day')::date::text)) -> 'rows') r
           where (r ->> 'closing_debit')::numeric <> 0 or (r ->> 'closing_credit')::numeric <> 0);
end $$;

-- the three batches used by several tests: 1111 Dr 1000 | 1132 Dr 500 | 2112 Cr 300
-- T005 Task 3: the 1132 row no longer names the fixed customer 00000000-…-c1. A journal line's party must now exist IN the company, and these
-- rows are applied by many companies (one customer id cannot belong to all of them); no test here asserts the party. The party of an opening
-- row is covered by taxes_opening.test.sql (test_opening_02 / 07, real customers and suppliers).
create or replace function tests.obb_rows(p_batch int)
returns jsonb language plpgsql immutable as $$
begin
  return case p_batch
    when 1 then jsonb_build_array(tests.ob_row('1111', 'debit', 1000))
    when 2 then jsonb_build_array(tests.ob_row('1132', 'debit', 500))
    else jsonb_build_array(tests.ob_row('2112', 'credit', 300)) end;
end $$;

-- ------------------------------------------------------------------ a 3-batch import
create or replace function tests.test_opening_batches_01_three_batches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  r2 jsonb := tests.acc_new_company('obb1b@x.test'); v_c2 uuid := (r2 ->> 'company')::uuid;
  v_imp uuid := gen_random_uuid(); v_open uuid := tests.acc_id(v_c, 'opening_balance');
  a1 jsonb; a2 jsonb; a3 jsonb; v_legacy jsonb; v_fy uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  select f.id into v_fy from public.fiscal_years f where f.company_id = v_c and f.start_date = tests.ob_jan1(v_c);
  a1 := tests.ob_apply(v_c, tests.obb(v_imp, 1, 3, tests.obb_rows(1)));
  return next is(a1 -> 'import', jsonb_build_object('import_id', v_imp, 'batch_no', 1, 'batch_count', 3, 'complete', false),
    'batch 1: the import block, not complete');
  return next is(a1 -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'OPENING_INCOMPLETE', 'applied', 1, 'batch_count', 3)),
    'batch 1: OPENING_INCOMPLETE instead of OPENING_NOT_ZERO');
  return next ok(a1 ? 'entry_id' and a1 ? 'number' and a1 ? 'entry_date' and a1 ? 'lines' and a1 ? 'difference',
    'batch 1: today''s result keys are there');
  return next ok(not (a1 ? 'replayed'), 'a fresh batch has no replayed key');
  a2 := tests.ob_apply(v_c, tests.obb(v_imp, 2, 3, tests.obb_rows(2)));
  return next is(a2 -> 'warnings' -> 0 ->> 'applied', '2', 'batch 2: applied 2 of 3');
  a3 := tests.ob_apply(v_c, tests.obb(v_imp, 3, 3, tests.obb_rows(3)));
  return next is((a3 -> 'import' ->> 'complete')::boolean, true, 'batch 3: complete');
  return next is(a3 -> 'warnings' -> 0 ->> 'code', 'OPENING_NOT_ZERO', 'the last batch reports OPENING_NOT_ZERO');
  return next is((a3 -> 'warnings' -> 0 ->> 'balance')::numeric, -1200::numeric, 'on the whole balance of 3214 (all batches)');

  return next is((select count(*)::int from public.journal_entries where company_id = v_c and source_type = 'opening' and status = 'posted'),
    3, 'three posted opening entries');
  return next is((select count(*)::int from public.journal_entries e where e.company_id = v_c and e.source_type = 'opening'
                     and e.entry_date = tests.ob_jan1(v_c)), 3, 'all dated the first day of the year');
  return next is((select count(*)::int from (select l.entry_id from public.journal_lines l
                     join public.journal_entries e on e.id = l.entry_id
                    where e.company_id = v_c and e.source_type = 'opening'
                    group by l.entry_id, l.branch_id having sum(l.debit) <> sum(l.credit)) x), 0,
    'every batch entry balances per branch');
  return next is((select credit from public.journal_lines where entry_id = (a1 ->> 'entry_id')::uuid and account_id = v_open), 1000::numeric,
    'batch 1 has its own 3214 line');
  return next is((select debit from public.journal_lines where entry_id = (a3 ->> 'entry_id')::uuid and account_id = v_open), 300::numeric,
    'batch 3 too (debited)');
  return next is((select string_agg(batch_no || ':' || batch_count || ':' || row_count || ':' || (entry_id = case batch_no
                     when 1 then (a1 ->> 'entry_id')::uuid when 2 then (a2 ->> 'entry_id')::uuid else (a3 ->> 'entry_id')::uuid end)
                     || ':' || (fiscal_year_id = v_fy) || ':' || (rows_md5 = md5(tests.obb_rows(batch_no)::text)), ',' order by batch_no)
                    from public.opening_import_batches where company_id = v_c and import_id = v_imp),
    '1:3:1:true:true:true,2:3:1:true:true:true,3:3:1:true:true:true', 'one state row per batch (counts, md5, entry, year)');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'opening_apply'), 3, 'one opening_apply event per batch');

  -- the same rows as ONE legacy entry in another company end with the same 3214 balance
  perform tests.set_claims((r2 ->> 'user')::uuid);
  v_legacy := tests.ob_apply(v_c2, tests.obb_rows(1) || tests.obb_rows(2) || tests.obb_rows(3));
  return next is(tests.jv_bal(v_c, v_open), tests.jv_bal(v_c2, tests.acc_id(v_c2, 'opening_balance')),
    'total 3214 across the batches = the single-entry result');
  return next is(a3 -> 'warnings' -> 0, v_legacy -> 'warnings' -> 0, 'the final warning equals the single-entry warning');
  return next is((select array_agg(k order by k collate "C") from jsonb_object_keys(v_legacy) k),
    array['difference', 'entry_date', 'entry_id', 'lines', 'number', 'warnings'],
    'the legacy array apply result keeps exactly today''s keys (no import block)');
  return next is((select array_agg(k order by k collate "C") from jsonb_object_keys(tests.ob_validate(v_c2, tests.obb_rows(1))) k),
    array['already_applied', 'difference', 'entry_date', 'errors', 'fiscal_year_pending', 'rows', 'valid', 'warnings'],
    'the legacy array validate result keeps exactly today''s keys (no import block, no opening_balance)');
  return next ok(position('opening_balance' in tests.ob_validate(v_c2, tests.obb_rows(1))::text) = 0,
    'no opening_balance anywhere in the array validate result');
  return next is((select source_id from public.journal_entries where id = (v_legacy ->> 'entry_id')::uuid),
    (select f.id from public.fiscal_years f where f.company_id = v_c2 and f.start_date = tests.ob_jan1(v_c2)), 'legacy: source_id = the fiscal year (unchanged)');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash'), v_b), 1000::numeric, 'cash 1000 on the main branch');
end $$;

-- ------------------------------------------------------------------ replay, conflicts, order
create or replace function tests.test_opening_batches_02_replay_conflict_order()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('obb2a@x.test');
  v_imp uuid := gen_random_uuid(); a jsonb; b jsonb; v_audit bigint; v_entries bigint; v_state bigint; v_err jsonb;
begin
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.set_claims(v_owner);
  a := tests.ob_apply(v_c, tests.obb(v_imp, 1, 3, tests.obb_rows(1)));
  select count(*) into v_audit from audit.log where company_id = v_c;
  select count(*) into v_entries from public.journal_entries where company_id = v_c;
  select count(*) into v_state from public.opening_import_batches where company_id = v_c;

  b := tests.ob_apply(v_c, tests.obb(v_imp, 1, 3, tests.obb_rows(1)));
  return next is((b ->> 'replayed')::boolean, true, 'the same batch again => replayed');
  return next is(b - 'replayed', a, 'the original result, unchanged');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_entries, 'replay: no entry');
  return next is((select count(*) from public.opening_import_batches where company_id = v_c), v_state, 'replay: no state row');
  return next is((select count(*) from audit.log where company_id = v_c), v_audit, 'replay: no audit row');
  -- the same rows in another key order are the same jsonb, hence the same batch
  b := tests.ob_apply(v_c, tests.obb(v_imp, 1, 3, jsonb_build_array(jsonb_build_object('debit', 1000, 'account_code', '1111'))));
  return next is((b ->> 'replayed')::boolean, true, 'key order does not matter (canonical jsonb text)');

  -- a different payload under an applied batch number
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 1, 3, jsonb_build_array(tests.ob_row('1111', 'debit', 1001))))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'changed rows => import_id/conflict');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 1, 3, tests.obb_rows(1) || tests.obb_rows(1)))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'more rows => import_id/conflict');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 1, 4, tests.obb_rows(1)))),
    '[{"field":"batch_count","code":"conflict"}]'::jsonb, 'replay with another batch_count => batch_count/conflict');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 2, 4, tests.obb_rows(2)))),
    '[{"field":"batch_count","code":"conflict"}]'::jsonb, 'the next batch with another batch_count => batch_count/conflict');

  -- out of order
  v_err := tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_imp, 3, 3, tests.obb_rows(3))));
  return next is(v_err, '[{"field":"batch_no","code":"out_of_order","expected":2}]'::jsonb, 'batch 3 before 2 => out_of_order, expected 2');
  v_err := tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
                                tests.obb(gen_random_uuid(), 2, 3, tests.obb_rows(2))));
  return next ok(v_err is not null, 'a new import cannot start at batch 2');

  -- another member of the company cannot replay or continue someone else's import
  perform tests.set_claims(v_acct);
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_imp, 1, 3, tests.obb_rows(1)))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'another user replaying => import_id/conflict');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_imp, 2, 3, tests.obb_rows(2)))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'another user continuing => import_id/conflict');
  perform tests.set_claims(v_owner);
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_entries, 'conflicts and order errors write nothing');

  -- in order it goes on
  b := tests.ob_apply(v_c, tests.obb(v_imp, 2, 3, tests.obb_rows(2)));
  return next is(b -> 'import' ->> 'batch_no', '2', 'batch 2 applies after batch 1');
end $$;

-- ------------------------------------------------------------------ the shape of the batch form
create or replace function tests.test_opening_batches_03_shape()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_imp uuid := gen_random_uuid();
  v_rows jsonb := tests.obb_rows(1); f text;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  foreach f in array array['opening_balances_apply', 'opening_balances_validate'] loop
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        jsonb_build_object('import_id', 'nope', 'batch_no', 1, 'batch_count', 1, 'rows', v_rows))))), '-:import_id:invalid', f || ': import_id not a uuid');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        jsonb_build_object('batch_no', 1, 'batch_count', 1, 'rows', v_rows))))), '-:import_id:invalid', f || ': import_id missing');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        tests.obb(v_imp, 0, 1, v_rows))))), '-:batch_no:invalid', f || ': batch_no 0');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        tests.obb(v_imp, 3, 2, v_rows))))), '-:batch_no:invalid', f || ': batch_no above batch_count');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        jsonb_build_object('import_id', v_imp, 'batch_no', 1.5, 'batch_count', 2, 'rows', v_rows))))), '-:batch_no:invalid', f || ': batch_no not an integer');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        jsonb_build_object('import_id', v_imp, 'batch_no', '1', 'batch_count', 1, 'rows', v_rows))))), '-:batch_no:invalid', f || ': batch_no a string');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        tests.obb(v_imp, 1, 51, v_rows))))), '-:batch_count:invalid', f || ': batch_count above 50');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        tests.obb(v_imp, 1, 0, v_rows))))), '-:batch_count:invalid', f || ': batch_count 0');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        tests.obb(v_imp, 1, 1, '[]'::jsonb))))), '-:rows:invalid', f || ': empty rows');
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, %L::jsonb)$q$, f, v_c,
        jsonb_build_object('import_id', v_imp, 'batch_no', 1, 'batch_count', 1, 'rows', '{}'::jsonb))))), '-:rows:invalid', f || ': rows not an array');
    -- an object without any batch key is today's "not an array"
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.%s(%L, '{}'::jsonb)$q$, f, v_c)))),
      '-:rows:invalid', f || ': {} stays rows/invalid');
  end loop;
  -- row errors keep their 1-based number inside the batch
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 1, 1, jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('9999999', 'debit', 5))))))),
    '2:account:not_found', 'row errors are numbered within the batch');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing written');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c), 0, 'no state row');
end $$;

-- ------------------------------------------------------------------ one opening import per year
create or replace function tests.test_opening_batches_04_one_import_per_year()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb4@x.test'); v_c uuid := (r ->> 'company')::uuid;
  r2 jsonb := tests.acc_new_company('obb4b@x.test'); v_c2 uuid := (r2 ->> 'company')::uuid;
  v_imp uuid := gen_random_uuid(); v_res jsonb; v_n bigint;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.ob_apply(v_c, tests.obb(v_imp, 1, 2, tests.obb_rows(1)));
  select count(*) into v_n from public.journal_entries where company_id = v_c;
  -- validate reports the state of the import
  v_res := tests.ob_validate(v_c, tests.obb(v_imp, 2, 2, tests.obb_rows(2)));
  return next is(v_res -> 'valid', 'true'::jsonb, 'validate: the next batch is valid');
  return next is(v_res -> 'already_applied', 'false'::jsonb, 'validate: the import''s own entry does not count as already applied');
  return next is(v_res -> 'import', jsonb_build_object('import_id', v_imp, 'batch_no', 2, 'batch_count', 2, 'applied', 1, 'expected', 2, 'state', 'next',
                                                      'opening_balance', -1000),
    'validate: resumable, this is the next batch; the current 3214 balance (batch 1 credited 1000)');
  return next is(tests.ob_validate(v_c, tests.obb(v_imp, 1, 2, tests.obb_rows(1))) -> 'import' ->> 'state', 'replay', 'validate: an applied batch => replay');
  v_res := tests.ob_validate(v_c, tests.obb(v_imp, 1, 2, tests.obb_rows(2)));
  return next is(tests.ob_errs(v_res), '-:import_id:conflict', 'validate: an applied batch with other rows => conflict');
  return next is(v_res -> 'valid', 'false'::jsonb, 'validate: not valid');
  v_res := tests.ob_validate(v_c, tests.obb(gen_random_uuid(), 3, 3, tests.obb_rows(2)));
  return next is(v_res -> 'already_applied', 'true'::jsonb, 'validate: another import => already_applied');
  return next is(tests.ob_validate(v_c, tests.obb_rows(2)) -> 'already_applied', 'true'::jsonb, 'validate (array): already_applied after a batch');
  -- validate on a fresh company: every batch can be validated before the first one is applied
  perform tests.set_claims((r2 ->> 'user')::uuid);
  v_res := tests.ob_validate(v_c2, tests.obb(v_imp, 2, 3, tests.obb_rows(2)));
  return next is(v_res -> 'valid', 'true'::jsonb, 'validate: a later batch of a new import is valid (validated before any apply)');
  return next is(v_res -> 'import' ->> 'state', 'out_of_order', 'validate: ... and says it is not the next one');
  return next is(v_res -> 'import' ->> 'expected', '1', 'validate: expected 1');
  return next is(tests.ob_validate(v_c2, tests.obb(v_imp, 1, 3, tests.obb_rows(1))) -> 'import' ->> 'state', 'next', 'validate: batch 1 is next');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c2), 0, 'validate wrote nothing');

  -- apply: a second import while one exists (even incomplete) => DUPLICATE, as today's second apply
  perform tests.set_claims((r ->> 'user')::uuid);
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(2))),
    'P0001', 'DUPLICATE', 'a second import => DUPLICATE');
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb_rows(2)),
    'P0001', 'DUPLICATE', 'a legacy array apply after a batch => DUPLICATE');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_n, 'nothing written');
  -- the other way round: a batch import after a legacy apply
  perform tests.set_claims((r2 ->> 'user')::uuid);
  perform tests.ob_apply(v_c2, tests.obb_rows(1));
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c2, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(2))),
    'P0001', 'DUPLICATE', 'a batch import after a legacy apply => DUPLICATE');
  return next throws_ok(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c2, tests.obb_rows(2)),
    'P0001', 'DUPLICATE', 'legacy path unchanged: a second array apply => DUPLICATE');
end $$;

-- ------------------------------------------------------------------ the engine's 1000-line cap per batch
create or replace function tests.test_opening_batches_05_line_cap()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_imp uuid := gen_random_uuid();
  v_rows jsonb := (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 1000));
  v_res jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 1, 2, v_rows))))), '-:rows:too_many_lines', '1000 rows + the 3214 line in one batch => too_many_lines');
  return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
      tests.obb(v_imp, 1, 2, v_rows || v_rows))))), '-:rows:too_many_lines', '2000 rows in one batch => too_many_lines (up front)');
  return next is(tests.ob_errs(tests.ob_validate(v_c, tests.obb(v_imp, 1, 2, v_rows))), '-:rows:too_many_lines', 'validate says the same');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'nothing written');
  -- 1800 rows in two batches of 900 go through
  v_rows := (select jsonb_agg(tests.ob_row('1111', 'debit', 1)) from generate_series(1, 900));
  perform tests.ob_apply(v_c, tests.obb(v_imp, 1, 2, v_rows));
  v_res := tests.ob_apply(v_c, tests.obb(v_imp, 2, 2, v_rows));
  return next is((v_res -> 'import' ->> 'complete')::boolean, true, '1800 rows in two batches: complete');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), 1800::numeric, 'all 1800 rows are in the books');
  return next is((select count(*)::int from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                   where e.company_id = v_c and e.source_type = 'opening'), 1802, '900 + 1 lines per batch');
end $$;

-- ------------------------------------------------------------------ undo: who may
create or replace function tests.test_opening_batches_06_undo_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb6@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('obb6a@x.test'); v_cash uuid := tests.create_user('obb6c@x.test');
  v_stranger uuid := tests.create_user('obb6s@x.test'); v_n bigint;
begin
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.add_member(v_c, v_cash, 'cashier', null);
  perform tests.set_claims(v_owner);
  perform tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1)));
  select count(*) into v_n from public.journal_entries where company_id = v_c;
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'خطأ في الملف')$q$, v_c), 'P0001', 'INSUFFICIENT_PERMISSION',
    'an accountant (who may apply) cannot undo');
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'خطأ')$q$, v_c), 'P0001', 'INSUFFICIENT_PERMISSION', 'a cashier cannot undo');
  perform tests.set_claims(v_stranger);
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'خطأ')$q$, v_c), 'P0001', 'NOT_A_MEMBER', 'a stranger is refused');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'خطأ')$q$, v_c), 'P0001', 'NOT_AUTHENTICATED', 'anonymous is refused');
  perform tests.set_claims(v_owner);
  return next is(tests.acc_err(format($q$select public.opening_balances_undo(%L, '   ')$q$, v_c)),
    '[{"field":"reason","code":"invalid"}]'::jsonb, 'a blank reason => reason/invalid');
  return next is(tests.acc_err(format($q$select public.opening_balances_undo(%L, null)$q$, v_c)),
    '[{"field":"reason","code":"invalid"}]'::jsonb, 'no reason => reason/invalid');
  return next is(tests.acc_err(format($q$select public.opening_balances_undo(%L, %L)$q$, v_c, repeat('x', 501))),
    '[{"field":"reason","code":"invalid"}]'::jsonb, 'a reason over 500 characters => reason/invalid');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_n, 'nothing written');
  -- a read-only company cannot undo
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = v_c;
  perform tests.set_claims(v_owner);
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'خطأ')$q$, v_c), 'P0001', 'SUBSCRIPTION_READ_ONLY', 'read-only company => SUBSCRIPTION_READ_ONLY');
  return next ok(has_function_privilege('authenticated', 'public.opening_balances_undo(uuid, text)', 'execute')
                 and not has_function_privilege('anon', 'public.opening_balances_undo(uuid, text)', 'execute'),
    'undo: authenticated yes, anon no');
end $$;

-- ------------------------------------------------------------------ undo by the owner
create or replace function tests.test_opening_batches_07_undo()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb7@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_imp uuid := gen_random_uuid(); v_ids uuid[]; v_res jsonb; v_tb text; v_ev audit.log%rowtype; v_fy uuid; a jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  select f.id into v_fy from public.fiscal_years f where f.company_id = v_c and f.start_date = tests.ob_jan1(v_c);
  -- some books before the import
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 70),
                                               tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 70)), tests.ob_jan1(v_c));
  v_tb := tests.obb_tb(v_c);
  perform tests.ob_apply(v_c, tests.obb(v_imp, 1, 3, tests.obb_rows(1)));
  perform tests.ob_apply(v_c, tests.obb(v_imp, 2, 3, tests.obb_rows(2)));
  perform tests.ob_apply(v_c, tests.obb(v_imp, 3, 3, tests.obb_rows(3)));
  return next isnt(tests.obb_tb(v_c), v_tb, 'the import changed the trial balance');
  select array_agg(id order by number) into v_ids from public.journal_entries where company_id = v_c and source_type = 'opening';

  v_res := public.opening_balances_undo(v_c, '  الملف فيه خطأ  ');
  return next is((v_res ->> 'reversed')::int, 3, 'three entries reversed');
  return next is((select array_agg((e #>> '{}')::uuid order by (e #>> '{}')) from jsonb_array_elements(v_res -> 'entry_ids') e),
    (select array_agg(x order by x) from unnest(v_ids) x), 'entry_ids = the opening entries');
  return next is((select count(*)::int from public.journal_entries where id = any (v_ids) and status = 'reversed'), 3, 'the originals are reversed');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and source_type = 'reversal'
                    and reversal_of = any (v_ids) and status = 'posted' and entry_date = tests.ob_jan1(v_c)), 3,
    'one reversal entry each, linked through reversal_of, dated the opening date');
  return next is(tests.obb_tb(v_c), v_tb, 'the trial balance is back to its state before the import');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'opening_balance')), 0::numeric, '3214 back to zero');
  select * into v_ev from audit.log where company_id = v_c and action = 'opening_undo';
  return next ok(v_ev.id is not null, 'an opening_undo audit event');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'opening_undo'), 1, 'exactly one');
  return next is(v_ev.new_data ->> 'reason', 'الملف فيه خطأ', 'with the trimmed reason');
  return next is(jsonb_array_length(v_ev.new_data -> 'entry_ids'), 3, 'and the reversed entry ids');
  return next is(v_ev.record_id, v_fy, 'on the fiscal year');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c and undone_at is not null and undone_by is not null), 3,
    'the state rows are kept, marked undone');

  -- the undone import cannot go on; a fresh import is accepted
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c, tests.obb(v_imp, 1, 3, tests.obb_rows(1)))),
    '[{"field":"import_id","code":"conflict"}]'::jsonb, 'the undone import id => conflict');
  return next is(tests.ob_validate(v_c, tests.obb_rows(1)) -> 'already_applied', 'false'::jsonb, 'validate: nothing applied any more');
  a := tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1) || tests.obb_rows(3)));
  return next is((a -> 'import' ->> 'complete')::boolean, true, 'a fresh import then succeeds');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'opening_balance'), v_b), -700::numeric, '3214 reflects only the new import');
  -- nothing left once the new one is undone too
  perform public.opening_balances_undo(v_c, 'مرة ثانية');
  return next is(tests.acc_err(format($q$select public.opening_balances_undo(%L, 'x')$q$, v_c)),
    '[{"field":"opening","code":"nothing_to_undo"}]'::jsonb, 'nothing left => nothing_to_undo');
  -- the legacy array path is accepted after an undo, and can be undone too
  a := tests.ob_apply(v_c, tests.obb_rows(1));
  return next is((select status from public.journal_entries where id = (a ->> 'entry_id')::uuid), 'posted', 'a legacy apply after an undo');
  return next is((public.opening_balances_undo(v_c, 'legacy') ->> 'reversed')::int, 1, 'a legacy opening entry is undone too');
end $$;

-- ------------------------------------------------------------------ undo: nothing, closed period, the public reverse
create or replace function tests.test_opening_batches_08_undo_edges()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb8@x.test'); v_c uuid := (r ->> 'company')::uuid; a jsonb; v_n bigint;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  return next is(tests.acc_err(format($q$select public.opening_balances_undo(%L, 'x')$q$, v_c)),
    '[{"field":"opening","code":"nothing_to_undo"}]'::jsonb, 'no opening entry => nothing_to_undo');
  a := tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1)));
  -- journal_reverse still refuses an opening entry; so does the engine without the undo's flag
  return next is(tests.acc_err(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, a ->> 'entry_id')),
    '[{"field":"source_type","code":"not_reversible"}]'::jsonb, 'journal_reverse on a batch opening entry => not_reversible');
  return next is(tests.acc_err(format($q$select private.reverse_journal(%L, %L, %L, 'x')$q$, v_c, a ->> 'entry_id', tests.ob_jan1(v_c))),
    '[{"field":"source_type","code":"not_reversible"}]'::jsonb, 'private.reverse_journal (default) still refuses it');
  return next ok(not has_function_privilege('authenticated', 'private.reverse_journal(uuid, uuid, date, text, boolean)', 'execute')
                 and not has_function_privilege('anon', 'private.reverse_journal(uuid, uuid, date, text, boolean)', 'execute'),
    'reverse_journal stays private');
  -- the opening period closed => PERIOD_CLOSED, nothing changes
  perform public.fiscal_period_close(v_c, tests.fp_period(v_c, 1));
  select count(*) into v_n from public.journal_entries where company_id = v_c;
  return next throws_ok(format($q$select public.opening_balances_undo(%L, 'x')$q$, v_c), 'P0001', 'PERIOD_CLOSED',
    'the opening date in a closed period => PERIOD_CLOSED');
  return next is((select count(*) from public.journal_entries where company_id = v_c), v_n, 'nothing written');
  return next is((select status from public.journal_entries where id = (a ->> 'entry_id')::uuid), 'posted', 'the entry is still posted');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c and undone_at is null), 1, 'the import is still active');
end $$;

-- ------------------------------------------------------------------ RLS, grants, rate limit
create or replace function tests.test_opening_batches_09_rls_grants()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb9@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_cb uuid := (tests.acc_new_company('obb9b@x.test') ->> 'company')::uuid;
  v_cash uuid := tests.create_user('obb9c@x.test'); v_acct uuid := tests.create_user('obb9a@x.test');
  v_owner_n bigint; v_acct_n bigint; v_cash_n bigint; v_other_n bigint; v_anon bigint; v_ins text;
begin
  perform tests.add_member(v_c, v_cash, 'cashier', null);
  perform tests.add_member(v_c, v_acct, 'accountant', null);
  perform tests.set_claims(v_owner);
  perform tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1)));
  perform tests.as_user(v_owner);
  select count(*) into v_owner_n from public.opening_import_batches where company_id = v_c;
  select count(*) into v_other_n from public.opening_import_batches where company_id = v_cb;
  perform tests.as_user(v_acct);
  select count(*) into v_acct_n from public.opening_import_batches where company_id = v_c;
  perform tests.as_user(v_cash);
  select count(*) into v_cash_n from public.opening_import_batches where company_id = v_c;
  begin
    insert into public.opening_import_batches (company_id, fiscal_year_id, import_id, batch_no, batch_count, row_count, rows_md5, entry_id, result, created_by)
    values (v_c, gen_random_uuid(), gen_random_uuid(), 1, 1, 1, md5('x'), gen_random_uuid(), '{}', v_cash);
    v_ins := 'inserted';
  exception when others then
    v_ins := sqlstate;
  end;
  perform tests.as_anon();
  begin select count(*) into v_anon from public.opening_import_batches; exception when others then v_anon := -2; end;
  perform tests.as_postgres();
  return next is(v_owner_n, 1::bigint, 'the owner sees the import state');
  return next is(v_acct_n, 1::bigint, 'an accountant (accounting.opening) sees it');
  return next is(v_cash_n, 0::bigint, 'a cashier (no accounting.opening) sees nothing');
  return next is(v_other_n, 0::bigint, 'nothing of another company');
  return next is(v_ins, '42501', 'authenticated cannot insert (no grant)');
  return next is(v_anon, -2::bigint, 'anon cannot read');
  return next ok(not has_table_privilege('authenticated', 'public.opening_import_batches', 'INSERT')
                 and not has_table_privilege('authenticated', 'public.opening_import_batches', 'UPDATE')
                 and not has_table_privilege('authenticated', 'public.opening_import_batches', 'DELETE')
                 and has_table_privilege('authenticated', 'public.opening_import_batches', 'SELECT'),
    'authenticated: select only');
  return next is((select string_agg(cmd, ',') from pg_policies where schemaname = 'public' and tablename = 'opening_import_batches' and permissive = 'PERMISSIVE'), 'SELECT',
    'one policy, select');
  return next is((select r2.key_type || ':' || r2.max_hits || ':' || r2.window_seconds from private.rate_limit_rules r2
                   where r2.scope = 'rpc:opening_balances_undo'), 'company:10:3600', 'undo rate-limit rule: company, 10 per hour');
end $$;

create or replace function tests.test_opening_batches_10_undo_rate_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb10@x.test'); v_c uuid := (r ->> 'company')::uuid; i int; v_state text;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 1, tests.obb_rows(1)));
  for i in 1..10 loop
    perform private.hit('c:' || v_c::text || ':opening_balances_undo', 10, 3600);
  end loop;
  begin
    perform public.opening_balances_undo(v_c, 'x');
    return next fail('the 11th undo must be limited');
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    return next is(v_state, 'PT429', '11th undo => PT429');
  end;
  return next is((select count(*)::int from public.journal_entries where company_id = v_c and status = 'reversed'), 0, 'nothing reversed');
end $$;

-- ------------------------------------------------------------------ T005 Task 3 (fix round 1, I2): the party of an opening row must exist in the company
-- (the coverage of the party that obb_rows(2) carried before: a customer on 1132, now with real and unknown parties)
create or replace function tests.test_opening_batches_11_party_exists()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obb11@x.test'); v_c uuid := (r ->> 'company')::uuid;
  r2 jsonb := tests.acc_new_company('obb11b@x.test'); v_c2 uuid := (r2 ->> 'company')::uuid;
  v_cust uuid; v_supp uuid; v_other uuid; v_rows jsonb; v_res jsonb; v_before text; v_e uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_cust := tests.party(v_c, 'customer'); v_supp := tests.party(v_c, 'supplier'); v_other := tests.party(v_c2, 'customer');
  v_rows := jsonb_build_array(tests.ob_row('1111', 'debit', 1000),
              tests.ob_row('1132', 'debit', 500, jsonb_build_object('party_type', 'customer', 'party_id', gen_random_uuid())),
              tests.ob_row('2112', 'credit', 300, jsonb_build_object('party_type', 'supplier', 'party_id', gen_random_uuid())),
              tests.ob_row('1132', 'debit', 50, jsonb_build_object('party_type', 'customer', 'party_id', v_other)),
              tests.ob_row('2112', 'credit', 30, jsonb_build_object('party_type', 'customer', 'party_id', v_supp)));
  v_res := tests.ob_validate(v_c, v_rows);
  return next is(tests.ob_errs(v_res), '2:party_id:not_found,3:party_id:not_found,4:party_id:not_found,5:party_id:not_found',
                 'validate names each row whose party is unknown, of another company, or of the other kind');
  return next is(v_res ->> 'valid', 'false', 'not valid');
  v_before := tests.ob_counts(v_c);
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, v_c,
                   tests.obb(gen_random_uuid(), 1, 1, v_rows))) -> 0, '{"row":2,"field":"party_id","code":"not_found"}'::jsonb,
                 'apply (batch form) refuses with the row, not a journal line number');
  return next is(tests.ob_counts(v_c), v_before, 'nothing is written');
  -- real parties pass and are kept on their lines
  v_res := tests.ob_apply(v_c, jsonb_build_array(tests.ob_row('1111', 'debit', 1000),
             tests.ob_row('1132', 'debit', 500, jsonb_build_object('party_type', 'customer', 'party_id', v_cust)),
             tests.ob_row('2112', 'credit', 300, jsonb_build_object('party_type', 'supplier', 'party_id', v_supp))));
  v_e := (v_res ->> 'entry_id')::uuid;
  return next is((select string_agg(a.code || ':' || l.party_type || ':' || (l.party_id in (v_cust, v_supp)), ' ' order by l.line_no)
                    from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and l.party_id is not null),
                 '1132:customer:true 2112:supplier:true', 'with real parties the opening posts and keeps them');
end $$;
