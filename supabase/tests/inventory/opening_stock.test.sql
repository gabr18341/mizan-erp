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
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, '{"a":1}'::jsonb)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'an object without rows');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, '"x"'::jsonb)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'a scalar');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, null)$q$, c)),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')), 'null');
  return next is(tests.inv_verrs(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c,
      (select jsonb_agg(v_row) from generate_series(1, 5001)))),
    jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', 5000)), '5001 rows are refused before any row is read');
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
  return next is((select count(*)::int from audit.log a where a.company_id = c and a.action = 'opening_stock_apply' and a.new_data::text ~ '300|152|123'), 0,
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
