-- T003 Task 4: opening stock (migration 20261218000006): opening_stock_validate / opening_stock_apply, the first stock document built on
-- the stock engine. Rows {warehouse_code, item_code, unit, qty, unit_cost, batch_no?, expiry_date?}; one document, one journal entry
-- (Dr inventory / Cr opening_balance, source 'opening_stock'), move_type 'opening'.
-- Uses tests.acc_new_company / tests.acc_err (accounts.test.sql), tests.inv_err / inv_verrs / inv_item (catalog.test.sql) and the engine
-- helpers tests.stk_* (stock_engine.test.sql: stk_new, stk_item, stk_batch, stk_doc, stk_ledger, stk_value, stk_ties); every helper is
-- created before any test runs.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a company with: items A1 (piece), B1 (piece + carton of 12), T1 (batch-tracked), S1 (a service); {…stk_new…, carton, whcode, a, b, t, s}
create or replace function tests.os_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.stk_new(p_email);
  c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_carton uuid; v_a uuid; v_b uuid; v_t uuid; v_s uuid;
begin
  select id into v_carton from public.units where company_id = c and name_ar = 'كرتونة';
  v_a := tests.stk_item(c, u, p, 'A1');
  v_b := (public.item_upsert(c, tests.inv_item('B1', p, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', '[]'::jsonb),
            jsonb_build_object('unit_id', v_carton, 'factor', 12, 'barcodes', '[]'::jsonb))))) ->> 'id')::uuid;
  v_t := tests.stk_item(c, u, p, 'T1', true);
  v_s := (public.item_upsert(c, tests.inv_item('S1', p, jsonb_build_object('kind', 'service'))) ->> 'id')::uuid;
  return r || jsonb_build_object('carton', v_carton, 'a', v_a, 'b', v_b, 't', v_t, 's', v_s,
    'whcode', (select code from public.warehouses where company_id = c and kind = 'normal'));
end $$;

-- one row of the payload
create or replace function tests.os_row(p_wh text, p_item text, p_unit text, p_qty numeric, p_cost numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('warehouse_code', p_wh, 'item_code', p_item, 'unit', p_unit, 'qty', p_qty, 'unit_cost', p_cost)
         || coalesce(p_extra, '{}'::jsonb) $$;

-- the three rows of the happy path (non-round numbers): 10 x 12.345, 5 cartons (x12) x 30.55, 7.25 x 3.3333 in batch L-7
create or replace function tests.os_rows3(p_wh text)
returns jsonb language sql immutable as $$
  select jsonb_build_array(
    tests.os_row(p_wh, 'A1', 'حبة', 10, 12.345),
    tests.os_row(p_wh, 'B1', 'كرتونة', 5, 30.55),
    tests.os_row(p_wh, 'T1', 'حبة', 7.25, 3.3333, jsonb_build_object('batch_no', 'L-7', 'expiry_date', '2027-06-30'))) $$;

create or replace function tests.os_apply(p_company uuid, p_rows jsonb)
returns jsonb language sql as $$ select public.opening_stock_apply(p_company, p_rows) $$;

-- the number of everything the document writes: moves, balances, batches, headers, journal entries of source 'opening_stock'
create or replace function tests.os_written(p_company uuid)
returns text language sql stable as $$
  select (select count(*) from public.stock_moves where company_id = p_company)::text || '/'
      || (select count(*) from public.stock_balances where company_id = p_company)::text || '/'
      || (select count(*) from public.batches where company_id = p_company)::text || '/'
      || (select count(*) from public.stock_openings where company_id = p_company)::text || '/'
      || (select count(*) from public.journal_entries where company_id = p_company and source_type = 'opening_stock')::text $$;

-- ------------------------------------------------------------------ 01 three good rows: balances, values, one entry, the ledger ties
create or replace function tests.test_os_01_three_rows_post_one_document()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os01@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode';
  v_res jsonb; v_doc uuid; v_entry uuid; v_start date;
begin
  perform tests.set_claims(u);
  v_res := tests.os_apply(c, tests.os_rows3(wc));
  v_doc := (v_res ->> 'id')::uuid;
  v_entry := (v_res ->> 'entry_id')::uuid;
  perform tests.as_postgres();
  select f.start_date into v_start from public.fiscal_years f
   where f.company_id = c and f.start_date <= tests.jv_today() and f.end_date >= tests.jv_today();

  return next is((v_res ->> 'rows')::int, 3, 'the result counts 3 rows');
  return next is((v_res ->> 'items')::int, 3, '... and 3 items');
  return next is((v_res ->> 'value')::numeric, 300.37, 'the value is 123.45 + 152.75 + 24.17 = 300.37');
  return next is(v_res -> 'warnings', '[]'::jsonb, 'no warnings');
  return next is((v_res ->> 'entry_date')::date, v_start, 'the entry is dated the first day of the fiscal year');

  return next is((select count(*)::int from public.stock_moves where company_id = c and source_id = v_doc and move_type = 'opening'
                     and source_type = 'opening_stock'), 3, 'three moves, move_type opening, source the document');
  return next is((select qty from public.stock_balances where company_id = c and item_id = (r ->> 'a')::uuid and warehouse_id = w), 10::numeric, 'A1: 10 pieces');
  return next is((select qty from public.stock_balances where company_id = c and item_id = (r ->> 'b')::uuid and warehouse_id = w), 60::numeric,
    'B1: 5 cartons x 12 = 60 base units');
  return next is((select sb.qty from public.stock_balances sb join public.batches bt on bt.id = sb.batch_id
                   where sb.company_id = c and sb.item_id = (r ->> 't')::uuid and bt.batch_no = 'L-7' and bt.expiry_date = date '2027-06-30'),
    7.25::numeric, 'T1: 7.25 in the new batch L-7 with its expiry');
  return next is((select stock_value_base from public.item_costs where item_id = (r ->> 'a')::uuid), 123.45, 'A1 value = round(10 x 12.345, 2)');
  return next is((select stock_value_base from public.item_costs where item_id = (r ->> 'b')::uuid), 152.75,
    'B1 value = 5 x 30.55 although the cost is per carton and the quantity is stored per piece');
  return next is((select stock_value_base from public.item_costs where item_id = (r ->> 't')::uuid), 24.17, 'T1 value = round(7.25 x 3.3333, 2)');

  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'opening_stock'), 1, 'exactly one journal entry');
  return next is((select e.entry_date from public.journal_entries e where e.id = v_entry), v_start, 'its date');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_entry), 2, 'two lines');
  return next is((select l.debit from public.journal_lines l join public.accounts a on a.id = l.account_id and a.company_id = l.company_id
                   where l.entry_id = v_entry and a.system_key = 'inventory'), 300.37, 'Dr inventory 300.37');
  return next is((select l.credit from public.journal_lines l join public.accounts a on a.id = l.account_id and a.company_id = l.company_id
                   where l.entry_id = v_entry and a.system_key = 'opening_balance'), 300.37, 'Cr opening_balance 300.37');
  return next is((select jsonb_build_array(h.row_count, h.journal_entry_id, h.created_by, h.entry_date) from public.stock_openings h where h.id = v_doc),
    jsonb_build_array(3, v_entry, u, v_start), 'the header: rows, entry, user, date');
  return next is(tests.stk_ledger(c), 300.37, 'the inventory account holds 300.37 = the value of the stock');
  return query select * from tests.stk_ties(c, 'after opening: ');
end $$;

-- ------------------------------------------------------------------ 02 validate: same checks, writes nothing
create or replace function tests.test_os_02_validate_writes_nothing()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os02@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v jsonb; v_before text;
begin
  perform tests.as_postgres();
  v_before := tests.os_written(c);
  perform tests.set_claims(u);
  v := public.opening_stock_validate(c, tests.os_rows3(wc));
  return next is(v ->> 'valid', 'true', 'valid');
  return next is(v -> 'errors', '[]'::jsonb, 'no errors');
  return next is((v ->> 'rows')::int, 3, '3 rows');
  return next is((v ->> 'value')::numeric, 300.37, 'the value of the document (the owner holds inventory.cost.view)');
  return next is(v ->> 'fiscal_year_pending', 'false', 'the fiscal year exists');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_before, 'validate wrote nothing (moves/balances/batches/headers/entries)');
  perform tests.set_claims(u);
  v := public.opening_stock_validate(c, jsonb_build_array(tests.os_row(wc, 'ZZ', 'حبة', 1, 1), tests.os_row(wc, 'A1', 'حبة', 0, 1)));
  return next is(v ->> 'valid', 'false', 'a bad payload is not valid');
  return next is(v -> 'errors', jsonb_build_array(jsonb_build_object('row', 1, 'field', 'item', 'code', 'not_found'),
                                                  jsonb_build_object('row', 2, 'field', 'qty', 'code', 'invalid')),
    'validate reports row errors as {row, field, code} instead of raising');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 03 one bad row: apply writes nothing; every error is reported
create or replace function tests.test_os_03_bad_rows_write_nothing()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os03@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_before text; v_rows jsonb; v_e jsonb;
begin
  perform tests.as_postgres();
  v_before := tests.os_written(c);
  perform tests.set_claims(u);
  v_rows := jsonb_build_array(
    tests.os_row(wc, 'A1', 'حبة', 10, 12.345),                                             -- 1 fine
    tests.os_row(wc, 'NOPE', 'حبة', 1, 1),                                                 -- 2 item not found
    tests.os_row(wc, 'T1', 'حبة', 1, 1),                                                   -- 3 tracked, no batch
    tests.os_row(wc, 'B1', 'حبة', 0, 1),                                                   -- 4 qty 0
    tests.os_row(wc, 'S1', 'حبة', 1, 1),                                                   -- 5 a service
    tests.os_row(wc, 'B1', 'متر', 1, 1),                                                   -- 6 unit not found
    tests.os_row('TRANSIT', 'B1', 'حبة', 1, 1),                                            -- 7 the transit warehouse
    tests.os_row(wc, 'A1', 'حبة', 2, 1),                                                   -- 8 same key as row 1
    tests.os_row(wc, 'B1', 'حبة', 1, -1),                                                  -- 9 negative cost
    (tests.os_row(wc, 'B1', 'حبة', 1, 1) - 'unit_cost'),                                   -- 10 no cost
    tests.os_row('NOWH', 'B1', 'حبة', 1, 1),                                               -- 11 warehouse not found
    tests.os_row(wc, 'B1', 'حبة', 1.0000001, 1),                                           -- 12 7 decimals
    tests.os_row(wc, 'B1', 'كرتونة', 1, 1, jsonb_build_object('batch_no', 'X')),           -- 13 batch on an untracked item
    tests.os_row(wc, 'T1', 'حبة', 1, 1, jsonb_build_object('batch_no', 'Q', 'expiry_date', '2026-02-31')));  -- 14 impossible date
  v_e := tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, v_rows));
  return next is(v_e, jsonb_build_array(
      jsonb_build_object('row', 2, 'field', 'item', 'code', 'not_found'),
      jsonb_build_object('row', 3, 'field', 'batch_no', 'code', 'BATCH_REQUIRED'),
      jsonb_build_object('row', 4, 'field', 'qty', 'code', 'invalid'),
      jsonb_build_object('row', 5, 'field', 'item', 'code', 'not_stock'),
      jsonb_build_object('row', 6, 'field', 'unit', 'code', 'not_found'),
      jsonb_build_object('row', 7, 'field', 'warehouse', 'code', 'transit'),
      jsonb_build_object('row', 8, 'field', 'item', 'code', 'duplicate_row'),
      jsonb_build_object('row', 9, 'field', 'unit_cost', 'code', 'invalid'),
      jsonb_build_object('row', 10, 'field', 'unit_cost', 'code', 'required'),
      jsonb_build_object('row', 11, 'field', 'warehouse', 'code', 'not_found'),
      jsonb_build_object('row', 12, 'field', 'qty', 'code', 'invalid'),
      jsonb_build_object('row', 13, 'field', 'batch_no', 'code', 'not_tracked'),
      jsonb_build_object('row', 14, 'field', 'expiry_date', 'code', 'invalid')),
    'apply reports every bad row with {row, field, code}; a tracked item without a batch is BATCH_REQUIRED');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_before, 'nothing was written: no move, balance, batch, header or entry (the good row 1 included)');
  return next is((select count(*)::int from public.item_costs where company_id = c), 0, '... and no cost row');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'opening_stock_apply'), 0, '... and no audit event');
end $$;

-- ------------------------------------------------------------------ 04 payload shape and limits
create or replace function tests.test_os_04_payload_shape_and_limits()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os04@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_row jsonb := tests.os_row(wc, 'A1', 'حبة', 1, 1);
begin
  perform tests.set_claims(u);
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, '[]'::jsonb)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'no rows');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_validate(%L, %L::jsonb)$q$, c, (select jsonb_agg(v_row) from generate_series(1, 1001)))),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', 1000)), 'validate has the same cap');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, '{"a":1}'::jsonb)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'an object without rows');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, '"x"'::jsonb)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'a scalar');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, null)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'null');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      (select jsonb_agg(v_row) from generate_series(1, 1001)))),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', 1000)), '1001 rows are refused before any row is read (the cap is 1000)');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('rows', jsonb_build_array(v_row), 'x', 1))),
    jsonb_build_array(jsonb_build_object('field', 'x', 'code', 'unknown')), 'an unknown key of the object form');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', 'nope', 'rows', jsonb_build_array(v_row)))),
    jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')), 'a request_id that is not a uuid');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(1))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'row', 'code', 'invalid')), 'a row that is not an object');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_validate(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', 'nope', 'rows', jsonb_build_array(v_row)))),
    jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')), 'validate checks the shape the same way');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 05 permissions, real role switching
create or replace function tests.test_os_05_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os05@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_rows jsonb := jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 12.345));
  u_cash uuid := tests.create_user('os05cash@x.test'); u_store uuid := tests.create_user('os05store@x.test');
  u_acct uuid := tests.create_user('os05acct@x.test'); u_ext uuid := tests.create_user('os05ext@x.test');
  u_b2 uuid := tests.create_user('os05b2@x.test'); u_out uuid := tests.create_user('os05out@x.test');
  v_sql text := format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, v_rows);
  v_vsql text := format($q$select public.opening_stock_validate(%L, %L::jsonb)$q$, c, v_rows);
begin
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2');
  perform tests.add_member(c, u_cash, 'cashier');
  perform tests.add_member(c, u_store, 'storekeeper');
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.add_member(c, u_ext, 'external_accountant');
  perform tests.add_member(c, u_b2, 'external_accountant', array['B2']);

  perform tests.as_user(u_cash);
  return next is(tests.inv_err(v_sql), jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.opening')),
    'a cashier cannot apply (inventory.opening)');
  return next is(tests.inv_err(v_vsql) -> 'code', to_jsonb('INSUFFICIENT_PERMISSION'::text), '... nor validate');
  perform tests.as_user(u_store);
  return next is(tests.inv_err(v_sql) -> 'detail' ->> 'permission', 'inventory.opening', 'a storekeeper cannot apply either');
  perform tests.as_user(u_out);
  return next is(tests.inv_err(v_sql) ->> 'code', 'NOT_A_MEMBER', 'a stranger is not a member');
  perform tests.as_anon();
  return next is(tests.inv_err(v_sql) ->> 'code', 'permission denied for function opening_stock_apply'::text, 'anon cannot execute it')
    ;
  perform tests.as_postgres();

  -- inventory.opening alone is not enough: entering costs needs inventory.cost.view (decision: both permissions)
  perform tests.set_claims(u);
  perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  perform tests.as_user(u_acct);
  return next is(tests.inv_err(v_sql), jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.cost.view')),
    'an accountant whose inventory.cost.view was revoked holds inventory.opening but cannot apply');
  return next is(tests.inv_err(v_vsql) -> 'detail' ->> 'permission', 'inventory.cost.view', '... nor validate');
  perform tests.as_postgres();
  return next is(tests.os_written(c), '0/0/0/0/0', 'nothing was written by the refused calls');

  -- branch scope: an accountant who works in branch B2 only cannot open stock of the main branch's warehouse
  perform tests.as_user(u_b2);
  return next is(tests.inv_err(v_sql) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'branch scope is checked for the warehouse''s branch (apply)');
  return next is(tests.inv_err(v_vsql) ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... (validate)');

  -- the external accountant holds both permissions
  perform tests.as_user(u_ext);
  return next is((tests.os_apply(c, v_rows) ->> 'rows')::int, 1, 'an external accountant (inventory.opening + inventory.cost.view) can apply');

  -- a read-only company
  perform tests.as_postgres();
  update public.companies set status = 'suspended' where id = c;
  perform tests.as_user(u);
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_array(tests.os_row(wc, 'B1', 'حبة', 1, 1)))) ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a suspended company cannot apply');
  return next is((public.opening_stock_validate(c, jsonb_build_array(tests.os_row(wc, 'B1', 'حبة', 1, 1))) ->> 'valid'), 'true', '... but may still validate (a read)');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 06 request_id: a repeat returns the stored document
create or replace function tests.test_os_06_request_id_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os06@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_req uuid := gen_random_uuid(); v_rows jsonb := tests.os_rows3(wc);
  v1 jsonb; v2 jsonb; v_w text; u2 uuid := tests.create_user('os06b@x.test'); v_ledger numeric;
begin
  perform tests.as_postgres();
  perform tests.add_member(c, u2, 'accountant');
  perform tests.set_claims(u);
  v1 := tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  perform tests.as_postgres();
  v_w := tests.os_written(c);
  v_ledger := tests.stk_ledger(c);
  perform tests.set_claims(u);
  v2 := tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  return next is(v2 ->> 'replayed', 'true', 'the repeat is flagged replayed');
  return next is(v2 - 'replayed', v1, 'and returns the first answer');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_w, 'the repeat wrote nothing');
  return next is(tests.stk_ledger(c), v_ledger, '... the ledger is unchanged');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'opening_stock_apply'), 1, '... and left one audit event only');
  perform tests.set_claims(u);
  -- replay comes before the state-dependent checks: the rows are "already opened" now, the repeat still answers
  return next is(tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows)) ->> 'id', v1 ->> 'id', 'the repeat answers although the rows are now opened');
  -- a different payload under the same request_id is a conflict
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_object('request_id', v_req, 'rows', jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 99, 1))))),
    jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')), 'other rows under the same request_id: conflict');
  -- another user's request id
  perform tests.set_claims(u2);
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_req, 'rows', v_rows))),
    jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'another user''s request_id: DUPLICATE {field: request_id}');
  -- without a request_id the same rows are refused: nothing is posted twice
  perform tests.set_claims(u);
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, v_rows)),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'item', 'code', 'already_opened'),
                      jsonb_build_object('row', 2, 'field', 'item', 'code', 'already_opened'),
                      jsonb_build_object('row', 3, 'field', 'item', 'code', 'already_opened')),
    'the same rows again without a request_id: already_opened, no double posting');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_w, 'still nothing more written');
  return query select * from tests.stk_ties(c, 'after the repeats: ');
end $$;

-- ------------------------------------------------------------------ 07 cost confidentiality of the document
create or replace function tests.test_os_07_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os07@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v jsonb; v_doc uuid; v_entry uuid;
  u_cash uuid := tests.create_user('os07cash@x.test'); u_acct uuid := tests.create_user('os07acct@x.test');
begin
  perform tests.as_postgres();
  perform tests.add_member(c, u_cash, 'cashier');
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.set_claims(u);
  v := tests.os_apply(c, tests.os_rows3(wc));
  v_doc := (v ->> 'id')::uuid; v_entry := (v ->> 'entry_id')::uuid;
  return next ok(v ? 'value', 'the caller holds inventory.cost.view: the result carries the value');
  return next is((select count(*)::int from public.stock_openings), 1, 'the owner reads the document header');

  perform tests.as_user(u_cash);
  return next is((select count(*)::int from public.stock_moves where source_id = v_doc), 3, 'a cashier sees the quantity moves');
  return next is((select count(*)::int from public.stock_move_costs) + (select count(*)::int from public.item_costs)
                  + (select count(*)::int from public.v_stock_moves_costed), 0, '... and no cost anywhere');
  return next is((select count(*)::int from public.stock_openings), 0, '... and not the document header');
  return next is((select count(*)::int from public.journal_entries where id = v_entry), 0, '... nor the opening entry');

  perform tests.set_claims(u);
  perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  perform tests.as_user(u_acct);
  return next is((select count(*)::int from public.stock_openings), 0, 'an accountant without inventory.cost.view does not read the header (it holds a hash of the rows, costs included)');
  return next is((select count(*)::int from public.journal_entries where id = v_entry), 0, '... nor the restricted journal entry (Task CC)');
  return next is((select count(*)::int from public.stock_move_costs), 0, '... nor the move costs');
  return next is((select count(*)::int from public.stock_moves where source_id = v_doc), 3, '... but the quantities');

  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.table_name = 'stock_openings'
                     and (a.new_data ? 'rows_hash' or a.new_data ? 'rows_md5')), 0, 'the audit log of the header carries no row hash');
  -- structural (final fix wave): the event's exact keys, and no leaf equal to an amount of the rows (a uuid or a time can never match)
  return next is((select string_agg(k, ',' order by k collate "C") from audit.log a, jsonb_object_keys(a.new_data) k
                   where a.company_id = c and a.action = 'opening_stock_apply'), 'entry_date,entry_id,expiry_corrected,items,rows',
    'the audit event of the document carries counts, the entry and its date only');
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.action = 'opening_stock_apply'
                   and tests.ad_has_amount(a.new_data, array[123.45, 152.75, 24.17, 300.37, 12.345, 30.55, 3.3333])), 0,
    'the audit event of the document names no amount');
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.action = 'opening_stock_apply'), 1, 'one audit event of the document');
end $$;

-- ------------------------------------------------------------------ 08 opening into negative stock: the engine's own cost-difference entry, the ledger still ties
create or replace function tests.test_os_08_opening_into_negative_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os08@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; a uuid := (r ->> 'a')::uuid;
  v jsonb; n int;
begin
  -- 3 pieces were sold before any stock was entered
  perform tests.stk_doc(c, b, w, a, -3);
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 20.5)));
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where item_id = a), 7::numeric, 'the balance is 10 - 3 = 7');
  return next is((v ->> 'value')::numeric, 205.00, 'the document posts the receipt amount 10 x 20.5');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'), 1,
    'the engine posted its own balancing entry for the receipt into negative stock');
  return next is((select stock_value_base from public.item_costs where item_id = a), 143.50, 'the value is 7 x 20.5');
  return next is(tests.stk_ledger(c), 143.50, 'the ledger = 205 - 61.50 (the engine''s entry)');
  return query select * from tests.stk_ties(c, 'after opening into negative stock: ');
end $$;

-- ------------------------------------------------------------------ 09 two branches: one entry, balanced per branch
create or replace function tests.test_os_09_two_branches_one_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os09@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; wc text := r ->> 'whcode'; b2 uuid; w2 uuid; v jsonb;
begin
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2') returning id into b2;
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b2, 'W-B2', 'مخزن 2', 'normal') returning id into w2;
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 12.345), tests.os_row('W-B2', 'A1', 'حبة', 4, 12.345),
                                          tests.os_row('W-B2', 'B1', 'حبة', 3, 7.77)));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'opening_stock'), 1, 'one entry for two branches');
  return next is((select count(*)::int from public.journal_lines where entry_id = (v ->> 'entry_id')::uuid), 4, 'four lines (inventory and opening_balance per branch)');
  return next is((select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.entry_id = (v ->> 'entry_id')::uuid and l.branch_id = b), 0::numeric, 'branch 1 balances on its own');
  return next is((select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.entry_id = (v ->> 'entry_id')::uuid and l.branch_id = b2), 0::numeric, 'branch 2 balances on its own');
  return next is((select l.debit from public.journal_lines l join public.accounts a on a.id = l.account_id and a.company_id = l.company_id
                   where l.entry_id = (v ->> 'entry_id')::uuid and l.branch_id = b2 and a.system_key = 'inventory'), 72.69,
    'Dr inventory of branch 2 = round(4 x 12.345, 2) + round(3 x 7.77, 2) = 49.38 + 23.31 = 72.69');
  return query select * from tests.stk_ties(c, 'two branches: ');
end $$;

-- ------------------------------------------------------------------ 10 an existing batch, an existing opening, another warehouse
create or replace function tests.test_os_10_batches_and_already_opened()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os10@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; wc text := r ->> 'whcode'; t uuid := (r ->> 't')::uuid; v_bt uuid; w2 uuid;
begin
  v_bt := tests.stk_batch(c, t, 'OLD', date '2027-01-31');
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-X', 'مخزن إضافي', 'normal') returning id into w2;
  perform tests.set_claims(u);
  -- the batch exists with another expiry: conflict; with the same expiry or none: used as it is
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_array(tests.os_row(wc, 'T1', 'حبة', 5, 2, jsonb_build_object('batch_no', 'OLD', 'expiry_date', '2027-02-28'))))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'expiry_date', 'code', 'conflict')), 'an existing batch with another expiry: conflict');
  perform tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'T1', 'حبة', 5, 2, jsonb_build_object('batch_no', 'OLD', 'expiry_date', '2027-01-31'))));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.batches where item_id = t), 1, 'the existing batch was used, not duplicated');
  return next is((select qty from public.stock_balances where item_id = t and batch_id = v_bt), 5::numeric, 'its balance is 5');
  perform tests.set_claims(u);
  -- the same item and batch in the same warehouse is already opened; in another warehouse or another batch it is not
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_array(tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'OLD'))))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'item', 'code', 'already_opened')), 'same warehouse, item and batch: already_opened');
  return next is((tests.os_apply(c, jsonb_build_array(tests.os_row('W-X', 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'OLD')),
                                                     tests.os_row(wc, 'T1', 'حبة', 2, 2, jsonb_build_object('batch_no', 'NEW')))) ->> 'rows')::int, 2,
    'another warehouse, or another batch of the item, can be opened');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.batches where item_id = t), 2, 'the batch NEW was created');
  return query select * from tests.stk_ties(c, 'batches: ');
end $$;

-- ------------------------------------------------------------------ 11 a closed period refuses the whole document
create or replace function tests.test_os_11_closed_period_writes_nothing()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os11@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_before text; v_start date;
begin
  perform tests.as_postgres();
  select f.start_date into v_start from public.fiscal_years f where f.company_id = c and f.start_date <= tests.jv_today() and f.end_date >= tests.jv_today();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date = v_start;
  v_before := tests.os_written(c);
  perform tests.set_claims(u);
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, tests.os_rows3(wc))) ->> 'code', 'PERIOD_CLOSED',
    'the opening date is in a closed period: PERIOD_CLOSED');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_before, 'nothing was written (the engine moves were rolled back with the document)');
  return next is((select count(*)::int from public.item_costs where company_id = c), 0, '... no cost row either');
end $$;

-- ------------------------------------------------------------------ 12 the opening balances tools and the stock opening live side by side
create or replace function tests.test_os_12_opening_balances_coexist()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os12@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v jsonb; v_entry uuid; o jsonb;
begin
  perform tests.set_claims(u);
  v := tests.os_apply(c, tests.os_rows3(wc));
  v_entry := (v ->> 'entry_id')::uuid;
  -- the accountant enters the other opening balances afterwards: no "already applied" because of the stock entry
  o := public.opening_balances_apply(c, jsonb_build_array(jsonb_build_object('account_code', '1111', 'debit', 1000)));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'opening'), 1, 'the opening balances entry is its own entry');
  return next is((select source_type from public.journal_entries where id = v_entry), 'opening_stock', 'the stock entry is not an opening-balances entry');
  -- the owner undoes the opening balances: the stock entry is not reversed
  perform tests.set_claims(u);
  perform public.opening_balances_undo(c, 'undo');
  perform tests.as_postgres();
  return next is((select status from public.journal_entries where id = v_entry), 'posted', 'undoing the opening balances leaves the stock entry posted');
  return next is(tests.stk_ledger(c), 300.37, '... and the inventory ledger still equals the stock value');
  return query select * from tests.stk_ties(c, 'after the opening balances were undone: ');
  -- 1141 stays closed to the opening balances tool
  perform tests.set_claims(u);
  return next is(tests.inv_verrs(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_array(jsonb_build_object('account_code', '1141', 'debit', 5)))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'account', 'code', 'control_account')), 'inventory (1141) is still refused as an opening balance row');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 13 a larger document keeps the invariants
create or replace function tests.test_os_13_two_hundred_rows()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os13@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  p uuid := (r ->> 'piece')::uuid; wc text := r ->> 'whcode'; v jsonb; v_rows jsonb; v_sum numeric;
begin
  perform tests.as_postgres();
  insert into public.items (company_id, code, name_ar, base_unit_id)
  select c, 'BULK' || g, 'صنف ' || g, p from generate_series(1, 200) g;
  insert into public.item_units (company_id, item_id, unit_id, factor)
  select c, i.id, p, 1 from public.items i where i.company_id = c and i.code like 'BULK%';
  select jsonb_agg(tests.os_row(wc, 'BULK' || g, 'حبة', g * 1.37, round(g * 0.0731 + 0.01, 4)) order by g) into v_rows from generate_series(1, 200) g;
  select sum(round((g * 1.37) * round(g * 0.0731 + 0.01, 4), 2)) into v_sum from generate_series(1, 200) g;
  perform tests.set_claims(u);
  v := tests.os_apply(c, v_rows);
  perform tests.as_postgres();
  return next is((v ->> 'rows')::int, 200, '200 rows');
  return next is((v ->> 'value')::numeric, v_sum, 'the value is the sum of the rounded row amounts');
  return next is((select count(*)::int from public.stock_moves where company_id = c and move_type = 'opening'), 200, '200 moves');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'opening_stock'), 1, 'one entry');
  return next is(tests.stk_ledger(c), v_sum, 'the ledger = the sum');
  return query select * from tests.stk_ties(c, '200 rows: ');
end $$;

-- ------------------------------------------------------------------ 14 grants, signatures, the rate limit
create or replace function tests.test_os_14_grants_and_rate_limit()
returns setof text language plpgsql as $$
begin
  return next ok(has_function_privilege('authenticated', 'public.opening_stock_apply(uuid,jsonb)', 'execute')
                 and has_function_privilege('authenticated', 'public.opening_stock_validate(uuid,jsonb)', 'execute'), 'authenticated can execute both RPCs');
  return next ok(not has_function_privilege('anon', 'public.opening_stock_apply(uuid,jsonb)', 'execute')
                 and not has_function_privilege('anon', 'public.opening_stock_validate(uuid,jsonb)', 'execute'), 'anon cannot');
  return next ok((select bool_and(p.prosecdef and p.provolatile = 'v') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname in ('opening_stock_apply', 'opening_stock_validate')),
    'both are security definer and volatile');
  return next is((select max_hits from private.rate_limit_rules where scope = 'rpc:opening_stock_apply'), 10, 'the rate rule is registered: 10 per hour');
  return next is((select key_type from private.rate_limit_rules where scope = 'rpc:opening_stock_apply'), 'company', '... per company');
  return next is((select max_hits from private.rate_limit_rules where scope = 'rpc:opening_stock_undo'), 10, 'the undo rate rule is registered: 10 per hour');
  return next ok(has_function_privilege('authenticated', 'public.opening_stock_undo(uuid,uuid,text)', 'execute')
                 and not has_function_privilege('anon', 'public.opening_stock_undo(uuid,uuid,text)', 'execute'), 'opening_stock_undo: authenticated yes, anon no');
  return next ok((select bool_and(p.prosecdef and p.provolatile = 'v' and 'statement_timeout=15s' = any (p.proconfig)) from pg_proc p
                   where p.pronamespace = 'public'::regnamespace and p.proname in ('opening_stock_apply', 'opening_stock_validate', 'opening_stock_undo')),
    'all three carry statement_timeout = 15s in the function SET clause');
  return next ok(not has_table_privilege('authenticated', 'public.stock_openings', 'insert')
                 and not has_table_privilege('authenticated', 'public.stock_openings', 'update')
                 and not has_table_privilege('authenticated', 'public.stock_openings', 'delete')
                 and has_table_privilege('authenticated', 'public.stock_openings', 'select'), 'stock_openings: select only for the API role');
end $$;

-- ------------------------------------------------------------------ 15 the rate limit counts applications, not replays
create or replace function tests.test_os_15_rate_limit_counts_applications()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os15@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_req uuid := gen_random_uuid(); v_rows jsonb := jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 1, 1)); i int;
  v_n int := 0;
begin
  perform tests.set_claims(u);
  perform tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  for i in 1..15 loop
    perform tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  end loop;
  return next ok(true, '16 calls with one request_id: the replays are not counted against the limit');
  perform tests.as_postgres();
  return next is((select count(*)::int from private.rate_hits where key = 'c:' || c::text || ':opening_stock_apply'), 1, 'only the real application was counted');
end $$;

-- ------------------------------------------------------------------ 16 fix round 1, I1: nothing of an earlier row leaks into the already_opened probe
create or replace function tests.test_os_16_already_opened_survives_a_batch_row()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os16@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; t uuid := (r ->> 't')::uuid; v_before text;
  e1 jsonb := jsonb_build_array(jsonb_build_object('row', 2, 'field', 'item', 'code', 'already_opened'));
begin
  perform tests.set_claims(u);
  perform tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 5.55)));
  perform tests.stk_batch(c, t, 'OLD', null);
  perform tests.set_claims(u);
  perform tests.as_postgres(); v_before := tests.os_written(c); perform tests.set_claims(u);
  -- the reviewer's reproduction: a tracked row with an existing batch, then the already opened untracked row
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'OLD')), tests.os_row(wc, 'A1', 'حبة', 10, 5.55)))),
    e1, 'tracked row (existing batch) then an opened untracked item: already_opened');
  -- tracked row with a NEW batch, then the untracked one
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'FRESH')), tests.os_row(wc, 'A1', 'حبة', 3, 5.55)))),
    e1, 'tracked row (new batch) then an opened untracked item: already_opened');
  -- untracked first, tracked after
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'A1', 'حبة', 3, 5.55), tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'OLD'))))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'item', 'code', 'already_opened')), 'untracked (opened) first, tracked row after');
  -- a tracked key that was opened is refused too, behind an untracked clean row
  perform tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'T1', 'حبة', 2, 2, jsonb_build_object('batch_no', 'OLD'))));
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'B1', 'حبة', 1, 2), tests.os_row(wc, 'T1', 'حبة', 2, 2, jsonb_build_object('batch_no', 'OLD'))))),
    e1, 'an opened batch key is refused behind a clean untracked row');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_moves where company_id = c and item_id = (r ->> 'a')::uuid and move_type = 'opening'), 1,
    'A1 has exactly one opening move');
  return next is((select qty from public.stock_balances where company_id = c and item_id = (r ->> 'a')::uuid), 10::numeric, '... and 10 pieces');
  return query select * from tests.stk_ties(c, 'after the refused re-sends: ');
end $$;

-- ------------------------------------------------------------------ 17 a document of zero costs still needs an open period; validate says so
create or replace function tests.test_os_17_zero_cost_document_and_closed_period()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os17@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_start date; v_before text; v jsonb;
begin
  perform tests.as_postgres();
  select f.start_date into v_start from public.fiscal_years f where f.company_id = c and f.start_date <= tests.jv_today() and f.end_date >= tests.jv_today();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date = v_start;
  v_before := tests.os_written(c);
  perform tests.set_claims(u);
  v := public.opening_stock_validate(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 0)));
  return next is(v -> 'errors', jsonb_build_array(jsonb_build_object('field', 'entry_date', 'code', 'period_closed')), 'validate reports the closed period');
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 0)))) ->> 'code',
    'PERIOD_CLOSED', 'all costs 0 and the first period closed: PERIOD_CLOSED');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_before, 'nothing was written (no move in a closed period)');
  update public.fiscal_periods set status = 'open', closed_at = null where company_id = c and start_date = v_start;
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 0)));
  return next is(v -> 'entry_id', 'null'::jsonb, 'an all-zero document in an open period posts no entry');
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where item_id = (r ->> 'a')::uuid), 10::numeric, '... but the quantity');
  return query select * from tests.stk_ties(c, 'zero cost: ');
end $$;

-- ------------------------------------------------------------------ 18 opening on top of existing stock blends the average
create or replace function tests.test_os_18_opening_on_existing_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os18@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; a uuid := (r ->> 'a')::uuid; v jsonb;
begin
  perform tests.stk_doc(c, b, w, a, 3, 10.0001);
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 7, 13.3333)));
  perform tests.as_postgres();
  return next is((v ->> 'value')::numeric, 93.33, 'the document value is round(7 x 13.3333, 2)');
  return next is((select stock_value_base from public.item_costs where item_id = a), 123.33, 'value 30.00 + 93.33');
  return next is(tests.stk_avg(a), round(123.33 / 10, 10), 'blended average');
  return query select * from tests.stk_ties(c, 'on existing stock: ');
end $$;

-- ------------------------------------------------------------------ 19 the header is visible only to members who can access all its branches
create or replace function tests.test_os_19_header_branch_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os19@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; b2 uuid; u1 uuid := tests.create_user('os19one@x.test'); u2 uuid := tests.create_user('os19two@x.test');
  u12 uuid := tests.create_user('os19both@x.test'); v jsonb; v_one jsonb;
begin
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2') returning id into b2;
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b2, 'W-B2', 'مخزن 2', 'normal');
  perform tests.add_member(c, u1, 'external_accountant', array['MAIN']);
  perform tests.add_member(c, u2, 'external_accountant', array['B2']);
  perform tests.add_member(c, u12, 'external_accountant');
  perform tests.set_claims(u);
  v_one := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 1, 2)));
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'B1', 'حبة', 1, 2), tests.os_row('W-B2', 'B1', 'حبة', 1, 2)));
  perform tests.as_user(u1);
  return next is((select count(*)::int from public.stock_openings), 1, 'a member of the main branch only reads the one-branch document, not the two-branch one');
  perform tests.as_user(u2);
  return next is((select count(*)::int from public.stock_openings), 0, 'a member of B2 only reads neither (the two-branch one needs both)');
  perform tests.as_user(u12);
  return next is((select count(*)::int from public.stock_openings), 2, 'a member of all branches reads both');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 20 replay: the caller's scope first
create or replace function tests.test_os_20_replay_checks_scope_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os20@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_req uuid := gen_random_uuid(); v_rows jsonb := jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 4, 2.75));
  u_b2 uuid := tests.create_user('os20b2@x.test'); u_acct uuid := tests.create_user('os20acct@x.test');
begin
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2');
  perform tests.add_member(c, u_b2, 'external_accountant', array['B2']);
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.set_claims(u);
  perform tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  perform tests.as_user(u_b2);
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_req, 'rows', v_rows))) ->> 'code',
    'BRANCH_OUT_OF_SCOPE', 'a member without access to the stored document''s branches gets BRANCH_OUT_OF_SCOPE, not DUPLICATE (another user''s id)');
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_object('request_id', v_req, 'rows', jsonb_build_array(tests.os_row(wc, 'B1', 'حبة', 1, 1))))) ->> 'code',
    'BRANCH_OUT_OF_SCOPE', '... and not request_id/conflict either');
  perform tests.as_user(u_acct);
  return next is(tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_req, 'rows', v_rows))) ->> 'code',
    'DUPLICATE', 'a member with the scope gets DUPLICATE for another user''s request id');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 21 unit ambiguity, cost overflow, 1000 rows in time
create or replace function tests.test_os_21_unit_ambiguity_overflow_and_speed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os21@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  p uuid := (r ->> 'piece')::uuid; wc text := r ->> 'whcode'; v_u1 uuid; v_u2 uuid; v_i uuid; v_rows jsonb; t0 timestamptz; v jsonb;
begin
  perform tests.as_postgres();
  insert into public.units (company_id, name_ar, name_en) values (c, 'وحدة س', 'Twin') returning id into v_u1;
  insert into public.units (company_id, name_ar, name_en) values (c, 'وحدة ص', 'twin') returning id into v_u2;
  insert into public.items (company_id, code, name_ar, base_unit_id) values (c, 'TW', 'توأم', p) returning id into v_i;
  insert into public.item_units (company_id, item_id, unit_id, factor) values (c, v_i, p, 1), (c, v_i, v_u1, 2), (c, v_i, v_u2, 3);
  perform tests.set_claims(u);
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.os_row(wc, 'TW', 'twin', 1, 1)))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'unit', 'code', 'ambiguous')), 'two units of the item with the same English name: ambiguous, not a guess');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.os_row(wc, 'TW', 'وحدة س', 1, 1)))) ,
    null, 'the Arabic name is exact and fine');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 99999999999999, 999999999999.999999)))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'unit_cost', 'code', 'overflow')), 'an amount beyond the engine''s range is a row error, not a raw failure');
  -- 1000 rows (the cap) in a few seconds
  perform tests.as_postgres();
  insert into public.items (company_id, code, name_ar, base_unit_id) select c, 'SP' || g, 'x', p from generate_series(1, 1000) g;
  insert into public.item_units (company_id, item_id, unit_id, factor) select c, i.id, p, 1 from public.items i where i.company_id = c and i.code like 'SP%';
  select jsonb_agg(tests.os_row(wc, 'SP' || g, 'حبة', g + 0.25, 1.5731)) into v_rows from generate_series(1, 1000) g;
  perform tests.set_claims(u);
  t0 := clock_timestamp();
  v := tests.os_apply(c, v_rows);
  return next ok(clock_timestamp() - t0 < interval '8 seconds', '1000 rows applied in ' || (clock_timestamp() - t0)::text || ' (guard: inside the 8 s default limit; 1.0 s locally, about 4 s on CI)');
  perform tests.as_postgres();
  return query select * from tests.stk_ties(c, '1000 rows: ');
end $$;

-- ------------------------------------------------------------------ 22 undo: stock and books come back exactly, the keys can be opened again
create or replace function tests.test_os_22_undo_and_reopen()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os22@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode';
  a uuid := (r ->> 'a')::uuid; bb uuid := (r ->> 'b')::uuid; t uuid := (r ->> 't')::uuid;
  v_a0 numeric; v_v0 numeric; v1 jsonb; v2 jsonb; v3 jsonb; v_un jsonb; v_ob uuid; v_ob_0 numeric;
begin
  perform tests.stk_doc(c, b, w, a, 3, 10.0001);
  v_ob_0 := tests.jv_bal(c, tests.acc_id(c, 'opening_balance'));
  v_a0 := tests.stk_avg(a); v_v0 := (select stock_value_base from public.item_costs where item_id = a);
  perform tests.set_claims(u);
  v1 := tests.os_apply(c, tests.os_rows3(wc));
  v_ob := tests.acc_id(c, 'opening_balance');
  perform tests.as_postgres();
  return next is(tests.stk_ledger(c), 30.00 + 300.37, 'before the undo: the ledger holds 30.00 + 300.37');
  perform tests.set_claims(u);
  v_un := public.opening_stock_undo(c, (v1 ->> 'id')::uuid, '  تصحيح التكلفة  ');
  perform tests.as_postgres();
  return next is(v_un ->> 'status', 'undone', 'the result says undone');
  return next is((v_un ->> 'moves')::int, 3, '... three moves reversed');
  return next is((select stock_value_base from public.item_costs where item_id = a), v_v0, 'A1 (opened on top of stock): the value is back');
  return next is(tests.stk_avg(a), v_a0, '... and the average is back to the prior one to 10 decimals');
  return next is(tests.stk_qty(c, a), 3::numeric, '... and the quantity');
  return next is((select stock_value_base from public.item_costs where item_id = bb), 0::numeric, 'B1 (opened into empty stock): value 0');
  return next is(tests.stk_qty(c, bb), 0::numeric, '... quantity 0');
  return next is((select stock_value_base from public.item_costs where item_id = t), 0::numeric, 'T1: value 0');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'the ledger equals the stock value');
  return next is(tests.stk_ledger(c), v_v0, '... and holds only the 30.00 that was there');
  return next is(tests.jv_bal(c, v_ob), v_ob_0, 'opening_balance is back to what the prior 30.00 receipt left');
  return next is((select jsonb_build_array(status, undone_by, undone_reason, undo_entry_id is not null) from public.stock_openings where id = (v1 ->> 'id')::uuid),
    jsonb_build_array('undone', u, 'تصحيح التكلفة', true), 'the header: undone, by whom, the trimmed reason, the reversal entry');
  return next is((select status from public.journal_entries where id = (v1 ->> 'entry_id')::uuid), 'reversed', 'the original entry is reversed');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_id = (v1 ->> 'id')::uuid and move_type = 'opening'), 3, 'the opening moves stay as history');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_id = (v1 ->> 'id')::uuid and move_type = 'opening_reversal'), 3, '... with their three reversals');
  return next is((select count(*)::int from public.batches where item_id = t), 1, 'the batch the document created stays');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'opening_stock_undo' and new_data::text !~ '[0-9]+\.[0-9]{2}'), 1,
    'one audit event of the undo, naming no amount');
  return query select * from tests.stk_ties(c, 'after the undo: ');
  -- the same keys can be opened again, with the corrected cost
  perform tests.set_claims(u);
  v2 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 12.35), tests.os_row(wc, 'B1', 'كرتونة', 5, 30.55),
    tests.os_row(wc, 'T1', 'حبة', 7.25, 3.3333, jsonb_build_object('batch_no', 'L-7', 'expiry_date', '2027-06-30'))));
  perform tests.as_postgres();
  return next is((v2 ->> 'value')::numeric, 123.50 + 152.75 + 24.17, 're-opened with a corrected cost: 123.50 + 152.75 + 24.17');
  return next is(tests.stk_ledger(c), v_v0 + 123.50 + 152.75 + 24.17, 'the ledger = 30.00 + the new document');
  return next is((select count(*)::int from public.batches where item_id = t), 1, 'the existing batch was used again');
  return query select * from tests.stk_ties(c, 'after the re-open: ');
  -- a second undo of the first document: not in the expected state
  perform tests.set_claims(u);
  return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'again')$q$, c, v1 ->> 'id')),
    jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'undone')), 'a second undo: DOCUMENT_NOT_DRAFT {status: undone}');
  -- the new document can be undone too and everything is back to the 30.00
  perform public.opening_stock_undo(c, (v2 ->> 'id')::uuid, 'again');
  perform tests.as_postgres();
  return next is(tests.stk_ledger(c), v_v0, 'both documents undone: only the 30.00 is left');
  return next is(tests.jv_bal(c, v_ob), v_ob_0, '... opening_balance is back to what the prior receipt left');
  return query select * from tests.stk_ties(c, 'after both undos: ');
end $$;

-- ------------------------------------------------------------------ 23 undo refusals
create or replace function tests.test_os_23_undo_refusals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os23@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; p uuid := (r ->> 'piece')::uuid;
  a uuid := (r ->> 'a')::uuid; bb uuid := (r ->> 'b')::uuid; n1 uuid; n2 uuid; w2 uuid; v1 jsonb; v2 jsonb; v3 jsonb; v_w text;
  u_acct uuid := tests.create_user('os23acct@x.test'); u_cash uuid := tests.create_user('os23cash@x.test');
  v_sql text;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-2', 'مخزن 2', 'normal') returning id into w2;
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.add_member(c, u_cash, 'cashier');
  n1 := tests.stk_item(c, u, p, 'N1'); n2 := tests.stk_item(c, u, p, 'N2');
  perform tests.set_claims(u);
  v1 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 5, 4.44)));
  -- a later move in ANOTHER warehouse of the same item
  perform tests.stk_doc(c, b, w2, a, 2, 4.44);
  perform tests.as_postgres(); v_w := tests.os_written(c);
  perform tests.set_claims(u);
  return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v1 ->> 'id')) -> 'detail' -> 'errors',
    jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'later_move', 'item_id', a)),
    'a later move of the item in another warehouse: not_reversible with the item id');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_w, 'nothing changed'); 
  return next is((select status from public.stock_openings where id = (v1 ->> 'id')::uuid), 'posted', '... the document is still posted');
  -- a cost-difference entry: 3 pieces of B1 were sold before the opening
  perform tests.stk_doc(c, b, w, bb, -3);
  perform tests.set_claims(u);
  v2 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'B1', 'حبة', 10, 20.5)));
  return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v2 ->> 'id')) -> 'detail' -> 'errors',
    jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'cost_difference', 'item_id', bb)),
    'the opening produced a stock_cost_diff entry: not_reversible');
  -- negative before, no cost difference: 2 @ 20, 5 sold (Q = -3, A = 20), then 10 @ 20
  perform tests.stk_doc(c, b, w, n1, 2, 20);
  perform tests.stk_doc(c, b, w, n1, -5);
  perform tests.set_claims(u);
  v3 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'N1', 'حبة', 10, 20)));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'
                     and source_id in (select id from public.stock_moves where item_id = n1)), 0, 'setup: no cost-difference entry for N1');
  perform tests.set_claims(u);
  return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v3 ->> 'id')) -> 'detail' -> 'errors',
    jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'negative_before', 'item_id', n1)),
    'the stock was negative before the opening: not_reversible');
  perform tests.as_postgres();
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'the refusals left the ledger = the value');
  return query select * from tests.stk_ties(c, 'after the refusals: ');

  -- who, what and when
  v_sql := format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v1 ->> 'id');
  perform tests.as_user(u_acct);
  return next is(tests.inv_err(v_sql), jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'owner')), 'an accountant (not the owner) cannot undo');
  perform tests.as_user(u_cash);
  return next is(tests.inv_err(v_sql) -> 'detail' ->> 'permission', 'inventory.opening', 'a cashier lacks inventory.opening');
  perform tests.as_anon();
  return next ok(not has_function_privilege('anon', 'public.opening_stock_undo(uuid,uuid,text)', 'execute'), 'anon cannot execute it');
  perform tests.set_claims(u);
  return next is(tests.inv_verrs(format($q$select public.opening_stock_undo(%L, %L, '   ')$q$, c, v1 ->> 'id')),
    jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')), 'an empty reason is refused');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_undo(%L, %L, %L)$q$, c, v1 ->> 'id', repeat('x', 401))),
    jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')), 'a reason over 400 characters is refused');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_undo(%L, null, 'x')$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'invalid')), 'no document id');
  return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'an unknown document: NOT_FOUND');
  -- another company's document
  declare r2 jsonb := tests.os_new('os23b@x.test'); begin
    perform tests.set_claims((r2 ->> 'user')::uuid);
    return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, r2 ->> 'company', v1 ->> 'id')) ->> 'code', 'NOT_FOUND',
      'a document of another company is not found');
  end;
  -- a suspended company
  perform tests.as_postgres();
  update public.companies set status = 'suspended' where id = c;
  perform tests.set_claims(u);
  return next is(tests.inv_err(v_sql) ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a read-only company cannot undo');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 24 undo and Task CC: the reversal is restricted like the original
create or replace function tests.test_os_24_undo_and_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os24@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; u_acct uuid := tests.create_user('os24acct@x.test'); v jsonb; v_un jsonb;
begin
  perform tests.as_postgres();
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.set_claims(u);
  perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  v := tests.os_apply(c, tests.os_rows3(wc));
  perform tests.as_user(u_acct);
  return next is(private.opening_cost_restricted(c), true, 'the accountant without cost view is restricted once the stock opening exists');
  perform tests.set_claims(u);
  v_un := public.opening_stock_undo(c, (v ->> 'id')::uuid, 'تصحيح');
  perform tests.as_user(u_acct);
  return next is(private.opening_cost_restricted(c), true, '... and still after the undo (the entries stay restricted)');
  return next is((select count(*)::int from public.journal_entries where id in ((v ->> 'entry_id')::uuid, (v_un ->> 'undo_entry_id')::uuid)), 0,
    'neither the original nor the reversal entry is readable without cost view');
  return next is((select count(*)::int from public.stock_openings), 0, 'nor the header');
  perform tests.as_user(u);
  return next is(private.opening_cost_restricted(c), false, 'the owner is not restricted');
  return next is((select count(*)::int from public.journal_entries where id in ((v ->> 'entry_id')::uuid, (v_un ->> 'undo_entry_id')::uuid)), 2, 'the owner reads both entries');
  return next is((select count(*)::int from public.journal_lines where entry_id = (v_un ->> 'undo_entry_id')::uuid), 2, 'the reversal has the two mirrored lines');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.table_name = 'stock_openings' and (a.new_data ? 'rows_hash' or a.old_data ? 'rows_hash')), 0,
    'no audit row of the header carries the row hash (the undo updates it)');
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.action = 'opening_stock_undo' and a.new_data ? 'reason'), 1, 'the undo event names the reason');
end $$;

-- ------------------------------------------------------------------ 25 undo of a two-branch document with a tracked item
create or replace function tests.test_os_25_undo_two_branches_tracked()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os25@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; t uuid := (r ->> 't')::uuid; b2 uuid; v jsonb;
begin
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2') returning id into b2;
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b2, 'W-B2', 'مخزن 2', 'normal');
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(
    tests.os_row(wc, 'T1', 'حبة', 4.5, 6.789, jsonb_build_object('batch_no', 'A-1', 'expiry_date', '2027-03-01')),
    tests.os_row('W-B2', 'T1', 'حبة', 2.25, 6.789, jsonb_build_object('batch_no', 'A-1', 'expiry_date', '2027-03-01')),   -- m-1: rows of a new batch agree on its date
    tests.os_row('W-B2', 'T1', 'حبة', 1, 7.01, jsonb_build_object('batch_no', 'A-2'))));
  perform public.opening_stock_undo(c, (v ->> 'id')::uuid, 'two branches');
  perform tests.as_postgres();
  return next is(tests.stk_qty(c, t), 0::numeric, 'quantity 0 over three balances');
  return next is((select stock_value_base from public.item_costs where item_id = t), 0::numeric, 'value 0');
  return next is((select count(*)::int from public.stock_balances where item_id = t and qty <> 0), 0, 'every balance is back to 0');
  return next is((select sum(l.debit) - sum(l.credit) from public.journal_lines l
                   where l.company_id = c and l.entry_id in (select entry_id from (select (v ->> 'entry_id')::uuid as entry_id) z)), 0::numeric, 'the original entry balances');
  return next is((select count(*)::int from (select l.branch_id from public.journal_lines l join public.accounts a on a.id = l.account_id and a.company_id = l.company_id
                   where l.company_id = c and a.system_key in ('inventory', 'opening_balance') group by l.branch_id having sum(l.debit) - sum(l.credit) <> 0) x), 0,
    'inventory and opening_balance net to zero in every branch');
  return query select * from tests.stk_ties(c, 'two-branch undo: ');
end $$;

-- ------------------------------------------------------------------ helpers for the R29 tests
-- the cost state and the balances of every item of a company, as text (an item that was never moved counts as average 0, no last cost, value 0)
create or replace function tests.os_snap(p_company uuid)
returns text language sql stable as $$
  select coalesce((select string_agg(i.code || ':' || coalesce(ic.avg_cost_base, 0::numeric)::numeric(30,10)::text || ':' || coalesce(ic.last_cost_base::text, '-') || ':' || coalesce(ic.stock_value_base, 0::numeric)::numeric(20,2)::text, ',' order by i.code collate "C")
                     from public.items i left join public.item_costs ic on ic.item_id = i.id where i.company_id = p_company and i.kind = 'stock'), '')
         || '|' ||
         coalesce((select string_agg(w.code || ':' || i.code || ':' || coalesce(b.batch_no, '-') || ':' || sb.qty::text, ',' order by w.code collate "C", i.code collate "C", b.batch_no collate "C")
                     from public.stock_balances sb join public.warehouses w on w.id = sb.warehouse_id join public.items i on i.id = sb.item_id
                     left join public.batches b on b.id = sb.batch_id where sb.company_id = p_company and sb.qty <> 0), '') $$;

-- ------------------------------------------------------------------ 26 N1: the undo gives back the average and the last cost
create or replace function tests.test_os_26_undo_restores_average_and_last_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os26@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; p uuid := (r ->> 'piece')::uuid;
  a uuid := (r ->> 'a')::uuid; n uuid := tests.stk_item(c, u, p, 'AW'); w2 uuid; v jsonb; v_un jsonb; m jsonb; v_s0 text;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-2', 'مخزن 2', 'normal') returning id into w2;
  -- 10 pieces at 1250 (a typo of 12.50) into empty stock, undone
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 1250)));
  perform tests.as_postgres();
  return next is(tests.stk_avg(a), 1250::numeric, 'the typo set the average to 1250');
  perform tests.set_claims(u);
  v_un := public.opening_stock_undo(c, (v ->> 'id')::uuid, 'خطأ في التكلفة');
  perform tests.as_postgres();
  return next is(tests.stk_qty(c, a), 0::numeric, 'empty stock: quantity 0');
  return next is((select stock_value_base from public.item_costs where item_id = a), 0::numeric, '... value 0');
  return next is(tests.stk_avg(a), 0::numeric, '... the average is 0 again, not 1250');
  return next is((select last_cost_base from public.item_costs where item_id = a), null::numeric, '... the last cost is null again');
  m := tests.stk_move(c, b, w, a, null, 2, null, 'count_adjust');
  return next is(tests.stk_codes(m), 'ZERO_COST', 'the next cost-less count gain is ZERO_COST');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, '... and costs 0, not 1250 each');
  perform tests.stk_post(c, b, m, 'opening_balance');
  return query select * from tests.stk_ties(c, 'typo undone: ');

  -- on top of stock with an awkward prior average: a receipt into negative stock leaves A = c = 10.004 and V = 30.01 (not V / Q)
  perform tests.stk_doc(c, b, w, n, -4);
  perform tests.stk_doc(c, b, w, n, 7, 10.004);
  return next is(tests.stk_avg(n), 10.004::numeric, 'setup: the average is 10.004 with 3 pieces worth 30.01');
  v_s0 := tests.os_snap(c);
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'AW', 'حبة', 7, 13.3333)));
  perform tests.as_postgres();
  return next isnt(tests.stk_avg(n), 10.004::numeric, 'the opening moved the average');
  perform tests.set_claims(u);
  perform public.opening_stock_undo(c, (v ->> 'id')::uuid, 'تصحيح');
  perform tests.as_postgres();
  return next is(tests.stk_avg(n), 10.004::numeric, 'the average is 10.004 again (not 30.01 / 3), to 10 decimals');
  return next is((select last_cost_base from public.item_costs where item_id = n), 10.004::numeric, 'the last cost is 10.004 again (not 13.3333)');
  return next is((select stock_value_base from public.item_costs where item_id = n), 30.01::numeric, 'the value is 30.01');
  return next is(tests.stk_qty(c, n), 3::numeric, 'the quantity is 3');
  return next is(tests.os_snap(c), v_s0, 'the whole cost state and every balance equal the snapshot before the document');
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.table_name = 'stock_move_costs'
                     and (a.new_data ? 'avg_cost_before' or a.new_data ? 'last_cost_before' or a.old_data ? 'avg_cost_before')), 0,
    'the audit log of the cost rows carries neither the stored average nor the stored last cost');
  return query select * from tests.stk_ties(c, 'awkward average undone: ');
end $$;

-- ------------------------------------------------------------------ 27 N1: a document with the same item in several warehouses and batches reverses newest first, exactly
create or replace function tests.test_os_27_multi_row_document_restores_exactly()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os27@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; w2 uuid;
  a uuid := (r ->> 'a')::uuid; v jsonb; v_s0 text;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-2', 'مخزن 2', 'normal') returning id into w2;
  perform tests.stk_doc(c, b, w, a, 3, 10.0001);
  perform tests.stk_doc(c, b, w2, a, 1.5, 7.77);
  v_s0 := tests.os_snap(c);
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(
    tests.os_row(wc, 'A1', 'حبة', 2.5, 8.41),
    tests.os_row('W-2', 'A1', 'حبة', 4.125, 4.3171),
    tests.os_row(wc, 'T1', 'حبة', 4.5, 6.789, jsonb_build_object('batch_no', 'M-1', 'expiry_date', '2027-03-01')),
    tests.os_row('W-2', 'T1', 'حبة', 2.25, 6.789, jsonb_build_object('batch_no', 'M-1', 'expiry_date', '2027-03-01')),   -- m-1: rows of a new batch agree on its date
    tests.os_row('W-2', 'T1', 'حبة', 1, 7.01, jsonb_build_object('batch_no', 'M-2')),
    tests.os_row(wc, 'B1', 'كرتونة', 2, 31.17)));
  perform tests.as_postgres();
  return next isnt(tests.os_snap(c), v_s0, 'the document changed the state');
  return query select * from tests.stk_ties(c, 'multi-row opened: ');
  perform tests.set_claims(u);
  perform public.opening_stock_undo(c, (v ->> 'id')::uuid, 'الملف الخاطئ');
  perform tests.as_postgres();
  return next is(tests.os_snap(c), v_s0, 'after the undo: every average, last cost, value and balance equals the state before the document');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_id = (v ->> 'id')::uuid and move_type = 'opening_reversal'), 6, 'six reversal moves');
  return next is((select count(*)::int from public.stock_move_costs c2 join public.stock_moves m on m.id = c2.move_id
                   where m.company_id = c and m.move_type = 'opening_reversal'), 6, '... each with its cost row');
  return query select * from tests.stk_ties(c, 'multi-row undone: ');
end $$;

-- ------------------------------------------------------------------ 28 N2: documents that share an item are undone newest first; undone documents do not block
create or replace function tests.test_os_28_undo_in_sequence()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os28@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; w2 uuid; p uuid := (r ->> 'piece')::uuid;
  a uuid := (r ->> 'a')::uuid; d1 jsonb; d2 jsonb; d3 jsonb; v_s0 text; v_sale uuid; v_cnt uuid; v_xfer uuid; v_s1 text; e jsonb;
  v_x1 uuid := tests.stk_item(c, u, p, 'X1'); v_x2 uuid := tests.stk_item(c, u, p, 'X2'); v_x3 uuid := tests.stk_item(c, u, p, 'X3');
  v_late jsonb; v_t uuid;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-2', 'مخزن 2', 'normal') returning id into w2;
  perform tests.stk_doc(c, b, w, a, 3, 10.0001);
  v_s0 := tests.os_snap(c);
  perform tests.set_claims(u);
  d1 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 2.5, 8.41)));
  perform tests.as_postgres(); v_s1 := tests.os_snap(c); perform tests.set_claims(u);
  d2 := tests.os_apply(c, jsonb_build_array(tests.os_row('W-2', 'A1', 'حبة', 4.125, 4.3171)));
  -- D1 first: refused (D2 is posted and later)
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, d1 ->> 'id'));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'later_move', 'item_id', a)),
    'D1 while D2 is still posted: later_move');
  perform tests.as_postgres();
  return next is((select status from public.stock_openings where id = (d1 ->> 'id')::uuid), 'posted', '... D1 stays posted');
  perform tests.set_claims(u);
  perform public.opening_stock_undo(c, (d2 ->> 'id')::uuid, 'D2');
  perform tests.as_postgres();
  return next is(tests.os_snap(c), v_s1, 'D2 undone: the state is the one before D2');
  return query select * from tests.stk_ties(c, 'D2 undone: ');
  perform tests.set_claims(u);
  perform public.opening_stock_undo(c, (d1 ->> 'id')::uuid, 'D1');
  perform tests.as_postgres();
  return next is(tests.os_snap(c), v_s0, 'then D1 undone: the state is the one before D1, exactly');
  return next is((select count(*)::int from public.stock_openings where company_id = c and status = 'undone'), 2, 'both documents are undone');
  return query select * from tests.stk_ties(c, 'both undone: ');

  -- the keys are free again, and a third document on top of the undone ones is undone the same way
  perform tests.set_claims(u);
  d1 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 2.5, 8.99)));
  d3 := tests.os_apply(c, jsonb_build_array(tests.os_row('W-2', 'A1', 'حبة', 1.75, 9.13)));
  perform public.opening_stock_undo(c, (d3 ->> 'id')::uuid, 'D3');
  perform public.opening_stock_undo(c, (d1 ->> 'id')::uuid, 'D1 again');
  perform tests.as_postgres();
  return next is(tests.os_snap(c), v_s0, 'two undone documents below a fresh pair: still exact');
  return query select * from tests.stk_ties(c, 'second pair: ');

  -- a REAL later move still blocks: a sale, a count gain and a transfer_out, each after its own document
  perform tests.set_claims(u);
  d1 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 2.5, 8.41), tests.os_row(wc, 'B1', 'حبة', 1, 1), tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'Q-1'))));
  perform tests.as_postgres();
  perform tests.stk_doc(c, b, w, a, -1);
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, d1 ->> 'id'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'reason', 'later_move', 'a later sale blocks');
  perform tests.as_postgres();
  perform tests.stk_doc(c, b, w, a, 1, 5);   -- put it back so the next probes are of a count and a transfer
  return query select * from tests.stk_ties(c, 'sale blocks: ');

  perform tests.set_claims(u);
  d2 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'X1', 'حبة', 3, 2.5)));
  perform tests.as_postgres();
  v_late := tests.stk_move(c, b, w, v_x1, null, 1, null, 'count_adjust', null, 3.25);
  perform tests.stk_post(c, b, v_late, 'opening_balance');
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, d2 ->> 'id'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'reason', 'later_move', 'a later count gain blocks');

  d3 := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'X2', 'حبة', 3, 2.5)));
  perform tests.as_postgres();
  perform tests.stk_send(c, b, w, (r ->> 'transit')::uuid, v_x2, 1);
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, d3 ->> 'id'));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'reason', 'later_move', 'a later transfer_out blocks');
  perform tests.as_postgres();
  return query select * from tests.stk_ties(c, 'later moves block: ');
end $$;

-- ------------------------------------------------------------------ 29 m3: a batch of an undone document takes its corrected expiry on re-open
create or replace function tests.test_os_29_expiry_correction_after_undo()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os29@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; t uuid := (r ->> 't')::uuid; v jsonb; b_old uuid; v2 jsonb;
  row_ok jsonb := tests.os_row(wc, 'T1', 'حبة', 2.5, 3.3333, jsonb_build_object('batch_no', 'E-1', 'expiry_date', '2027-06-30'));
  row_bad jsonb := tests.os_row(wc, 'T1', 'حبة', 2.5, 3.3333, jsonb_build_object('batch_no', 'E-1', 'expiry_date', '2207-06-30'));
begin
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(row_bad));
  -- while the document is posted the date cannot be changed by another document: the key is simply taken
  perform public.opening_stock_undo(c, (v ->> 'id')::uuid, 'تاريخ الصلاحية');
  perform tests.as_postgres();
  return next is((select expiry_date from public.batches where item_id = t and batch_no = 'E-1'), date '2207-06-30', 'the typo is still on the batch after the undo');
  perform tests.set_claims(u);
  return next is(public.opening_stock_validate(c, jsonb_build_array(row_ok)) -> 'errors', '[]'::jsonb, 'validate accepts the corrected expiry');
  v2 := tests.os_apply(c, jsonb_build_array(row_ok));
  perform tests.as_postgres();
  return next is((select expiry_date from public.batches where item_id = t and batch_no = 'E-1'), date '2027-06-30', 'the batch has the corrected expiry');
  return next is((select count(*)::int from public.batches where item_id = t and batch_no = 'E-1'), 1, '... and is the same batch');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'batches' and action = 'update'), 1, 'the change is audited');
  return query select * from tests.stk_ties(c, 'expiry corrected: ');
  -- a batch with a move of any other kind keeps the conflict
  b_old := tests.stk_batch(c, t, 'OTHER', date '2027-01-01');
  perform tests.stk_doc(c, (r ->> 'branch')::uuid, (r ->> 'wh')::uuid, t, 2, 5, b_old);
  perform tests.set_claims(u);
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'OTHER', 'expiry_date', '2028-01-01'))))),
    jsonb_build_array(jsonb_build_object('row', 1, 'field', 'expiry_date', 'code', 'conflict')), 'a batch that has a receipt of its own: expiry_date/conflict');
  -- a batch of a POSTED document keeps it too (the key is taken, and the date would be a conflict if it were free)
  v := public.opening_stock_validate(c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 1, 2, jsonb_build_object('batch_no', 'E-1', 'expiry_date', '2031-01-01'))));
  return next is(v -> 'errors', jsonb_build_array(jsonb_build_object('row', 1, 'field', 'expiry_date', 'code', 'conflict')),
    'a batch of a posted document keeps the date conflict (and its key is taken anyway)');
end $$;

-- ------------------------------------------------------------------ 30 m4: replaying the request_id of an undone document opens nothing
create or replace function tests.test_os_30_replay_of_an_undone_document()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os30@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; v_req uuid := gen_random_uuid(); v_rows jsonb := jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 4, 2.75));
  v jsonb; v_rep jsonb; v_s text;
begin
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  perform public.opening_stock_undo(c, (v ->> 'id')::uuid, 'x');
  perform tests.as_postgres(); v_s := tests.os_snap(c) || tests.os_written(c); perform tests.set_claims(u);
  v_rep := tests.os_apply(c, jsonb_build_object('request_id', v_req, 'rows', v_rows));
  return next is(v_rep ->> 'status', 'undone', 'the replay says the document is undone');
  return next is(v_rep ->> 'id', v ->> 'id', '... it is the same document');
  return next is((v_rep ->> 'replayed')::boolean, true, '... flagged as a replay');
  perform tests.as_postgres();
  return next is(tests.os_snap(c) || tests.os_written(c), v_s, 'nothing was opened or written');
  perform tests.set_claims(u);
  v_rep := tests.os_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', v_rows));
  return next is(v_rep ->> 'status', 'posted', 'a new request id opens the keys again');
  perform tests.as_postgres();
  return query select * from tests.stk_ties(c, 'replay of an undone document: ');
end $$;

-- ------------------------------------------------------------------ 31 P1: the undo and re-open paths are index-backed (a regression guard; 2.5M moves are too slow to seed in CI)
-- The plans are taken on a small populated, ANALYZEd history (32 items x 200 moves), so that the planner's choice follows the
-- conditions and not the creation order of equivalent indexes (m-2); the checks name conditions, not indexes, where two indexes fit.
create or replace function tests.test_os_31_index_guards()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os31@x.test'); c uuid := (r ->> 'company')::uuid; a uuid := (r ->> 'a')::uuid; t uuid := (r ->> 't')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid;
  v_plan text; v_dup boolean := false; v_m uuid; v_src text; v_bt uuid; v_doc jsonb; v_last timestamptz; v_probe text; v_nodes jsonb;
begin
  perform tests.as_postgres();
  return next ok((select count(*) = 1 from pg_indexes where schemaname = 'public' and tablename = 'stock_moves'
                     and indexname = 'stock_moves_reversal_line_uidx' and indexdef ~ 'UNIQUE' and indexdef ~ '\(company_id, source_line_id\)'
                     and indexdef ~ 'opening_reversal'), 'unique partial index stock_moves (company_id, source_line_id) where move_type = opening_reversal');
  -- a history older than the document: 200 moves of each of 30 other items, of A1 and of T1 (batch HB)
  insert into public.items (company_id, code, name_ar, base_unit_id) select c, 'H' || g, 'H' || g, (r ->> 'piece')::uuid from generate_series(1, 30) g;
  v_bt := tests.stk_batch(c, t, 'HB');
  insert into public.stock_moves (company_id, branch_id, warehouse_id, item_id, batch_id, qty, move_type, source_type, source_id, move_date, created_at)
    select c, b, w, i.id, case when i.id = t then v_bt end, 1, 'purchase_receipt', 'x_test', gen_random_uuid(),
           now() - interval '1 day' - g * interval '1 minute', now() - interval '1 day' - g * interval '1 minute'
      from public.items i, generate_series(1, 200) g where i.company_id = c and (i.code like 'H%' or i.id in (a, t));
  insert into public.stock_balances (company_id, warehouse_id, item_id, batch_id, qty)
    select c, w, m.item_id, m.batch_id, sum(m.qty) from public.stock_moves m where m.company_id = c group by m.item_id, m.batch_id;
  perform tests.set_claims((r ->> 'user')::uuid);
  v_doc := tests.os_apply(c, jsonb_build_array(tests.os_row(r ->> 'whcode', 'A1', 'حبة', 3, 2.5),
                                               tests.os_row(r ->> 'whcode', 'T1', 'حبة', 2, 1.25, jsonb_build_object('batch_no', 'HB'))));
  perform tests.as_postgres();
  select max(m.created_at) into v_last from public.stock_moves m where m.company_id = c and m.source_id = (v_doc ->> 'id')::uuid;
  analyze public.stock_moves;
  -- the planner can serve the engine's "already reversed" probe from the unique index (seq scans off: a small table cannot hide the answer)
  perform set_config('enable_seqscan', 'off', true);
  v_plan := tests.os_explain(format($q$select 1 from public.stock_moves m where m.company_id = %L and m.move_type = 'opening_reversal' and m.source_line_id = %L$q$, c, gen_random_uuid()));
  return next ok(v_plan like '%stock_moves_reversal_line_uidx%', 'the reversed-once probe uses the partial unique index');
  -- m-2: the expiry probe (company, item, batch) is an index scan on the item, whichever index the planner picks
  v_nodes := tests.os_sm_nodes(format($q$select 1 from public.stock_moves m where m.company_id = %L and m.item_id = %L and m.batch_id = %L$q$, c, t, v_bt), false);
  return next ok(jsonb_array_length(v_nodes) > 0 and not jsonb_path_exists(v_nodes, '$[*] ? (@."Node Type" == "Seq Scan")')
                 and jsonb_path_exists(v_nodes, '$[*] ? (@."Index Cond" like_regex "item_id")'),
    'the expiry probe (company, item, batch) is an index scan with the item in its index condition');
  -- I-1: the undo's later-move probe (one per item, in a loop) reads only the moves of that item created after the document: item and
  -- created_at are both in ONE index condition, for the custom and the generic plan (plpgsql may cache either), nothing of the
  -- history passes through a filter, and there is no join that could walk the company's index range instead
  v_probe := $q$(select 1 from public.stock_moves m
                where m.company_id = $2 and m.item_id = $1 and m.created_at > $3
                  and m.move_type <> 'opening_reversal'
                  and not (m.source_type = 'opening_stock'
                           and exists (select 1 from public.stock_openings o where o.company_id = $2 and o.id = m.source_id and o.status = 'undone')))$q$;
  perform set_config('enable_seqscan', 'on', true);
  foreach v_m in array array[a, t] loop
    v_nodes := tests.os_sm_nodes('select exists ' || replace(replace(replace(v_probe, '$1', quote_literal(v_m) || '::uuid'), '$2', quote_literal(c) || '::uuid'),
                                         '$3', quote_literal(v_last) || '::timestamptz'), true);
    return next ok(jsonb_array_length(v_nodes) = 1 and jsonb_path_exists(v_nodes, '$[*] ? (@."Index Cond" like_regex "item_id" && @."Index Cond" like_regex "created_at")')
                   and coalesce((v_nodes -> 0 ->> 'Rows Removed by Filter')::numeric, 0) = 0,
      'the later-move probe (custom plan) is one index range on (item, created_at) and reads none of the item''s 200 older moves');
  end loop;
  execute 'prepare os31_probe(uuid, uuid, timestamptz) as select exists ' || v_probe;
  perform set_config('plan_cache_mode', 'force_generic_plan', true);
  v_nodes := tests.os_sm_nodes(format('execute os31_probe(%L, %L, %L)', t, c, v_last), true);
  perform set_config('plan_cache_mode', 'auto', true);
  deallocate os31_probe;
  return next ok(jsonb_array_length(v_nodes) = 1 and jsonb_path_exists(v_nodes, '$[*] ? (@."Index Cond" like_regex "item_id" && @."Index Cond" like_regex "created_at")')
                 and coalesce((v_nodes -> 0 ->> 'Rows Removed by Filter')::numeric, 0) = 0,
    'the later-move probe (generic plan) is the same index range');
  -- the functions run these probes: the item filter in both expiry probes, and the later-move probe is the one planned above
  select prosrc into v_src from pg_proc where pronamespace = 'private'::regnamespace and proname = 'opening_stock_rows';
  return next ok((select count(*) from regexp_matches(v_src, 'm\.item_id = v_item\.id', 'g')) >= 2, 'both expiry-correction probes filter on the item');
  select prosrc into v_src from pg_proc where pronamespace = 'public'::regnamespace and proname = 'opening_stock_undo';
  return next ok(position(regexp_replace('if exists ' || replace(replace(replace(v_probe, '$1', 'v_it'), '$2', 'p_company_id'), '$3', 'v_last'), '\s+', ' ', 'g')
                          in regexp_replace(v_src, '\s+', ' ', 'g')) > 0
                 and v_src ~ 'foreach v_it in array \(select array_agg\(x\.i order by x\.i\) from unnest\(v_items\) x\(i\)\) loop',
    'opening_stock_undo runs exactly the later-move probe planned above, item by item in id order');
  -- the database refuses a second reversal of one opening move
  perform tests.set_claims((r ->> 'user')::uuid);
  declare v jsonb := tests.os_apply(c, jsonb_build_array(tests.os_row(r ->> 'whcode', 'B1', 'حبة', 3, 2.5))); begin
    perform tests.as_postgres();
    select m.id into v_m from public.stock_moves m where m.source_id = (v ->> 'id')::uuid and m.move_type = 'opening';
    perform tests.stk_undo(c, b, w, (r ->> 'b')::uuid, 3, jsonb_build_object('move_id', v_m, 'cost_amount', 7.5));
    begin
      insert into public.stock_moves (company_id, branch_id, warehouse_id, item_id, qty, move_type, source_type, source_id, source_line_id, move_date)
      values (c, b, w, (r ->> 'b')::uuid, -1, 'opening_reversal', 'x_test', gen_random_uuid(), v_m, now());
    exception when unique_violation then v_dup := true;
    end;
  end;
  return next ok(v_dup, 'a second opening_reversal of one move is a unique violation');
end $$;

-- every plan node on public.stock_moves of a statement (EXPLAIN, with ANALYZE when p_analyze), as a jsonb array (the helper of test 31)
create or replace function tests.os_sm_nodes(p_sql text, p_analyze boolean)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  execute 'explain (format json' || case when p_analyze then ', analyze' else '' end || ') ' || p_sql into v;
  return coalesce((select jsonb_agg(n) from jsonb_path_query(v, 'strict $.** ? (exists (@."Node Type"))') n
                    where n ->> 'Relation Name' = 'stock_moves'), '[]'::jsonb);
end $$;

-- a plan as jsonb (the helper of test 31)
create or replace function tests.os_explain(p_sql text)
returns text language plpgsql as $$
declare v text;
begin
  execute 'explain (format json) ' || p_sql into v;
  return v;
end $$;

-- ------------------------------------------------------------------ 32 O12: an opening of a closed fiscal year cannot be undone
create or replace function tests.test_os_32_undo_refused_in_a_closed_year()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os32@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  wc text := r ->> 'whcode'; a uuid := (r ->> 'a')::uuid; v jsonb; v_fy uuid; v_w text; v_s text; e jsonb;
begin
  perform tests.set_claims(u);
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 3, 2.5), tests.os_row(wc, 'B1', 'كرتونة', 1, 17.17)));
  perform tests.as_postgres();
  select f.id into v_fy from public.fiscal_years f where f.company_id = c and (v ->> 'entry_date')::date between f.start_date and f.end_date;
  update public.fiscal_years set status = 'closed' where id = v_fy;
  v_w := tests.os_written(c); v_s := tests.os_snap(c);
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v ->> 'id'));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(
      jsonb_build_object('field', 'period', 'code', 'year_closed')))), 'the fiscal year of the opening is closed: VALIDATION_FAILED period/year_closed (the project''s existing code)');
  perform tests.as_postgres();
  return next is(tests.os_written(c), v_w, 'nothing was written');
  return next is(tests.os_snap(c), v_s, '... the stock is unchanged');
  return next is((select status from public.stock_openings where id = (v ->> 'id')::uuid), 'posted', '... and the document is still posted');
  return next is((select count(*)::int from public.stock_moves where company_id = c and move_type = 'opening_reversal'), 0, '... with no reversal move');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'opening_stock_undo'), 0, '... and no audit event');
  -- another reason is not shadowed: a non-owner still gets the permission error first
  update public.fiscal_years set status = 'open' where id = v_fy;
  perform tests.set_claims(u);
  return next is(public.opening_stock_undo(c, (v ->> 'id')::uuid, 'تصحيح') ->> 'status', 'undone', 'with the year open the undo works');
  return query select * from tests.stk_ties(c, 'closed year: ');
end $$;

-- ------------------------------------------------------------------ 33 m-c: one batch, one date per payload; expiry_corrected counts batches
create or replace function tests.test_os_33_one_expiry_per_batch_in_a_payload()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os33@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; wc text := r ->> 'whcode'; t uuid := (r ->> 't')::uuid; w2 uuid; v jsonb; v2 jsonb; v_w text;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-2', 'مخزن 2', 'normal') returning id into w2;
  perform tests.set_claims(u);
  -- a NEW batch with two dates in one payload
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'N-1', 'expiry_date', '2027-01-01')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'N-1', 'expiry_date', '2028-12-31'))))),
    jsonb_build_array(jsonb_build_object('row', 2, 'field', 'expiry_date', 'code', 'conflict')), 'a new batch with two different dates: the later row is expiry_date/conflict');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.batches where item_id = t and batch_no = 'N-1'), 0, 'nothing was created');
  perform tests.set_claims(u);
  return next is(public.opening_stock_validate(c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'N-1', 'expiry_date', '2027-01-01')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'N-1', 'expiry_date', '2027-01-01')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'N-2')))) -> 'errors', '[]'::jsonb,
    'the same date twice, and another batch without a date: fine');
  -- m-1: an undated row and a dated row of the same NEW batch disagree too, in either order (no batch created without the declared date)
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'NB-1')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'NB-1', 'expiry_date', '2031-05-05'))))),
    jsonb_build_array(jsonb_build_object('row', 2, 'field', 'expiry_date', 'code', 'conflict')), 'a new batch, undated then dated: the later row is expiry_date/conflict');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'NB-1', 'expiry_date', '2031-05-05')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', ' NB-1 '))))),
    jsonb_build_array(jsonb_build_object('row', 2, 'field', 'expiry_date', 'code', 'conflict')), 'a new batch, dated then undated: the later row is expiry_date/conflict');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.batches where item_id = t and batch_no = 'NB-1'), 0, '... and no batch was created');
  perform tests.set_claims(u);
  return next is(public.opening_stock_validate(c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'NB-2')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'NB-2')))) -> 'errors', '[]'::jsonb,
    'a new batch undated in every row: fine');
  -- an undone-only batch, corrected by two rows with the same new date: one batch, counted once
  v := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2207-06-30'))));
  perform public.opening_stock_undo(c, (v ->> 'id')::uuid, 'x');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2027-01-01')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2028-12-31'))))),
    jsonb_build_array(jsonb_build_object('row', 2, 'field', 'expiry_date', 'code', 'conflict')), 'a corrected batch with two different dates: the later row conflicts');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2207-06-30')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2028-12-31'))))),
    jsonb_build_array(jsonb_build_object('row', 2, 'field', 'expiry_date', 'code', 'conflict')), 'the old date first, a new one second: the second row conflicts (no silent override)');
  perform tests.as_postgres(); v_w := tests.os_written(c); perform tests.set_claims(u);
  v2 := tests.os_apply(c, jsonb_build_array(
      tests.os_row(wc, 'T1', 'حبة', 2, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2027-01-01')),
      tests.os_row('W-2', 'T1', 'حبة', 1, 3.5, jsonb_build_object('batch_no', 'F-1', 'expiry_date', '2027-01-01'))));
  perform tests.as_postgres();
  return next is((select expiry_date from public.batches where item_id = t and batch_no = 'F-1'), date '2027-01-01', 'both rows carry the corrected date: the batch has it');
  return next is((select (a.new_data ->> 'expiry_corrected')::int from audit.log a where a.company_id = c and a.action = 'opening_stock_apply' and a.record_id = (v2 ->> 'id')::uuid),
    1, 'expiry_corrected counts batches (1), not rows (2)');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'batches' and action = 'update'), 1, 'one audited batch update');
  return query select * from tests.stk_ties(c, 'one expiry per batch: ');
end $$;

-- ------------------------------------------------------------------ helpers for R30
-- an opening document of the PREVIOUS fiscal year, written the way opening_stock_apply writes it (now() cannot be moved inside a test,
-- see opening_cross_year.test.sql): that year with 12 open months, one engine 'opening' move per item at 1 January of it (company time),
-- one entry Dr inventory / Cr opening_balance on that date with source 'opening_stock', and the header; returns the document id
create or replace function tests.os_prev_doc(p_company uuid, p_user uuid, p_branch uuid, p_wh uuid, p_items uuid[], p_qty numeric[], p_cost numeric[])
returns uuid language plpgsql as $$
declare
  v_fy uuid := tests.obc_prev_year(p_company); v_date date; v_tz text; v_doc uuid := gen_random_uuid(); v_tot numeric := 0; v_entry uuid; k int;
begin
  select f.start_date into v_date from public.fiscal_years f where f.id = v_fy;
  select co.timezone into v_tz from public.companies co where co.id = p_company;
  perform tests.set_claims(p_user);
  for k in 1 .. cardinality(p_items) loop
    v_tot := v_tot + (private.apply_stock_move(p_company, p_branch, p_wh, p_items[k], null, p_qty[k], p_cost[k], 'opening', 'opening_stock',
                        v_doc, null, v_date::timestamp at time zone v_tz) ->> 'cost_amount')::numeric;
  end loop;
  v_entry := private.post_journal(p_company, p_branch, v_date, 'opening_stock', v_doc, 'المخزون الافتتاحي', jsonb_build_array(
      jsonb_build_object('account_key', 'inventory', 'branch_id', p_branch, 'debit', v_tot),
      jsonb_build_object('account_key', 'opening_balance', 'branch_id', p_branch, 'credit', v_tot)));
  perform tests.as_postgres();
  insert into public.stock_openings (id, company_id, entry_date, row_count, rows_hash, branch_ids, journal_entry_id, created_by)
  values (v_doc, p_company, v_date, cardinality(p_items), md5(v_doc::text), array[p_branch], v_entry, p_user);
  return v_doc;
end $$;

-- the balance of an account (by system key) in the posted journals up to a date
create or replace function tests.os_bal(p_company uuid, p_key text, p_upto date)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = p_key and l.entry_date <= p_upto $$;

-- ------------------------------------------------------------------ 34 R30: the undo reverses on the document's entry date, not today
create or replace function tests.test_os_34_undo_on_the_entry_date()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os34@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; p uuid := (r ->> 'piece')::uuid;
  v_x uuid := tests.stk_item(c, u, p, 'X1'); v_doc uuid; v_doc2 uuid; v_date date; v_end date; v_tz text; v jsonb; e jsonb; v_w text;
  v_cur jsonb; v_jan date;
begin
  -- an opening of year N (the previous year) undone now, in year N+1
  v_doc := tests.os_prev_doc(c, u, b, w, array[(r ->> 'a')::uuid, (r ->> 'b')::uuid], array[3, 2.5], array[2.5, 4.1234]);
  select o.entry_date into v_date from public.stock_openings o where o.id = v_doc;
  v_end := (v_date + interval '1 year')::date - 1;
  select co.timezone into v_tz from public.companies co where co.id = c;
  return next ok(v_end < tests.jv_today(), 'setup: the document belongs to the previous fiscal year');
  return next isnt(tests.os_bal(c, 'inventory', v_end), 0::numeric, 'setup: year N holds the opening on inventory');
  perform tests.set_claims(u);
  v := public.opening_stock_undo(c, v_doc, 'سنة سابقة');
  perform tests.as_postgres();
  return next is(v ->> 'status', 'undone', 'the opening of year N is undone in year N+1');
  return next is((select e2.entry_date from public.journal_entries e2 where e2.id = (v ->> 'undo_entry_id')::uuid), v_date,
    'the reversal entry carries the document''s entry date, not today');
  return next is((select count(*)::int from public.stock_moves m where m.company_id = c and m.move_type = 'opening_reversal'
                    and m.move_date = v_date::timestamp at time zone v_tz), 2, 'both reversal moves carry the document''s entry date');
  return next is(tests.os_bal(c, 'inventory', v_end), 0::numeric, 'year N as of its end: inventory is 0 for the document');
  return next is(tests.os_bal(c, 'opening_balance', v_end), 0::numeric, 'year N as of its end: opening_balance is 0 for the document');
  return next is((select coalesce(sum(m.qty), 0) from public.stock_moves m where m.company_id = c and m.move_date < (v_end + 1)::timestamp at time zone v_tz),
    0::numeric, 'year N as of its end: the stock nets to 0 by move date');
  return query select * from tests.stk_ties(c, 'undone on the entry date: ');

  -- the period of the entry date is closed: PERIOD_CLOSED (the engine's code) and nothing is written
  v_doc2 := tests.os_prev_doc(c, u, b, w, array[v_x], array[4], array[1.75]);
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date = v_date;
  v_w := tests.os_written(c) || tests.os_snap(c) || (select count(*) from audit.log where company_id = c)::text;
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v_doc2));
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_date)),
    'the period of the entry date is closed: PERIOD_CLOSED for that date');
  perform tests.as_postgres();
  return next is(tests.os_written(c) || tests.os_snap(c) || (select count(*) from audit.log where company_id = c)::text, v_w, '... nothing was written');
  return next is((select status from public.stock_openings where id = v_doc2), 'posted', '... the document is still posted');

  -- a document without an entry (every cost 0) needs the period of its entry date open as well
  perform tests.set_claims(u);
  v_cur := tests.os_apply(c, jsonb_build_array(tests.os_row(wc, 'T1', 'حبة', 2, 0, jsonb_build_object('batch_no', 'Z-1'))));
  perform tests.as_postgres();
  v_jan := (v_cur ->> 'entry_date')::date;
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date = v_jan;
  perform tests.set_claims(u);
  e := tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v_cur ->> 'id'));
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_jan)),
    'no entry, the period of the entry date closed (today''s is open): PERIOD_CLOSED');
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'open', closed_at = null where company_id = c and start_date = v_jan;
  perform tests.set_claims(u);
  return next is(public.opening_stock_undo(c, (v_cur ->> 'id')::uuid, 'x') ->> 'status', 'undone', '... and works once it is open');
  return query select * from tests.stk_ties(c, 'R30: ');
end $$;

-- ------------------------------------------------------------------ 35 I-1: the later-move rule, kind by kind (the probe was rewritten; its meaning is unchanged)
-- One document of ten items and a tracked one; later moves are added item by item in DESCENDING id order, so each new blocking item is
-- the smallest id that blocks and must be the one reported (the first offending item is deterministic).
create or replace function tests.test_os_35_every_real_later_move_blocks()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('os35@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  b uuid := (r ->> 'branch')::uuid; w uuid := (r ->> 'wh')::uuid; wc text := r ->> 'whcode'; p uuid := (r ->> 'piece')::uuid;
  t uuid := (r ->> 't')::uuid; w2 uuid; v_doc jsonb; v_rows jsonb := '[]'::jsonb; v_kinds text[] := array['sale', 'transfer_in', 'transit_only',
  'count_up', 'count_down', 'write_off', 'purchase_receipt', 'other_warehouse', 'created_later_dated_earlier', 'posted_opening_of_another_document'];
  k int := 0; v_kind text; v_it record; v jsonb;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W-2', 'مخزن 2', 'normal') returning id into w2;
  for k in 1 .. 10 loop
    perform tests.stk_item(c, u, p, 'K' || k);
    v_rows := v_rows || tests.os_row(wc, 'K' || k, 'حبة', 5, 2.5);
  end loop;
  v_rows := v_rows || tests.os_row(wc, 'T1', 'حبة', 5, 2.5, jsonb_build_object('batch_no', 'L-1'));
  perform tests.set_claims(u);
  v_doc := tests.os_apply(c, v_rows);
  k := 0;
  for v_it in select i.id, i.code from public.items i where i.company_id = c and (i.code like 'K%' or i.id = t) order by i.id desc loop
    perform tests.as_postgres();
    if v_it.id = t then
      v_kind := 'another_batch';
      perform tests.stk_doc(c, b, w, t, 1, 2, tests.stk_batch(c, t, 'L-2'));
    else
      k := k + 1; v_kind := v_kinds[k];
      case v_kind
        when 'sale' then perform tests.stk_doc(c, b, w, v_it.id, -1);
        when 'transfer_in' then perform tests.stk_doc(c, b, w2, v_it.id, 1, null, null, 'transfer_in', 2.5);
        when 'transit_only' then perform tests.stk_move(c, b, (r ->> 'transit')::uuid, v_it.id, null, 1, null, 'transfer_in');
        when 'count_up' then perform tests.stk_doc(c, b, w, v_it.id, 1, null, null, 'count_adjust');
        when 'count_down' then perform tests.stk_doc(c, b, w, v_it.id, -1, null, null, 'count_adjust');
        when 'write_off' then perform tests.stk_doc(c, b, w, v_it.id, -1, null, null, 'write_off');
        when 'purchase_receipt' then perform tests.stk_doc(c, b, w, v_it.id, 1, 2.75);
        when 'other_warehouse' then perform tests.stk_doc(c, b, w2, v_it.id, 2, 2.5);
        when 'created_later_dated_earlier' then
          v := tests.stk_move(c, b, w, v_it.id, null, -1, null, 'sale', now() - interval '400 days');
          perform tests.stk_post(c, b, v, 'cogs');
        else
          perform tests.set_claims(u);
          perform tests.os_apply(c, jsonb_build_array(tests.os_row('W-2', v_it.code, 'حبة', 1, 2)));
      end case;
    end if;
    perform tests.set_claims(u);
    return next is(tests.inv_err(format($q$select public.opening_stock_undo(%L, %L, 'x')$q$, c, v_doc ->> 'id')) -> 'detail' -> 'errors',
      jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'later_move', 'item_id', v_it.id)),
      format('a later %s blocks, and the smallest blocking item id is reported', v_kind));
  end loop;
  perform tests.as_postgres();
  return next is((select status from public.stock_openings where id = (v_doc ->> 'id')::uuid), 'posted', 'the document is still posted');
  return query select * from tests.stk_ties(c, 'every later move blocks: ');
end $$;
