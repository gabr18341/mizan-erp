-- T003 Task 3: the stock engine (migration 20261218000004): batches, stock_balances, stock_moves, item_costs,
-- stock_move_costs, item_warehouse_settings, the view v_stock_moves_costed, private.apply_stock_move (weighted average cost
-- over the whole company, cost-difference entry after a negative balance), private.allocate_fefo, private.lock_items.
-- Uses tests.acc_new_company (accounts.test.sql) and tests.inv_new / inv_item / inv_err / inv_verrs (catalog.test.sql);
-- every helper is created before any test runs.
--
-- The document legs. No stock document exists yet, so tests.stk_doc SIMULATES what a caller (a sales invoice, a purchase
-- receipt) will do: it calls private.apply_stock_move and then posts the document's own journal entry through the engine
-- private.post_journal by account key: a receipt posts Dr inventory / Cr opening_balance for quantity x cost; an issue posts
-- Dr cogs / Cr inventory for quantity x the cost the engine returned. Only the cost-difference entry is written by the engine.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a company with its main branch, main warehouse W, the transit warehouse T and a unit: {user, company, branch, wh, transit, piece}
create or replace function tests.stk_new(p_email text, p_activity text default 'supermarket')
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company(p_email, p_activity);
  c uuid := (r ->> 'company')::uuid;
begin
  return r || jsonb_build_object(
    'wh', (select id from public.warehouses where company_id = c and kind = 'normal'),
    'transit', (select id from public.warehouses where company_id = c and kind = 'transit'),
    'piece', (select id from public.units where company_id = c and name_ar = 'حبة'));
end $$;

-- an item (as the owner, through item_upsert); returns its id
create or replace function tests.stk_item(p_company uuid, p_owner uuid, p_unit uuid, p_code text, p_track boolean default false)
returns uuid language plpgsql as $$
begin
  perform tests.set_claims(p_owner);
  return (public.item_upsert(p_company, tests.inv_item(p_code, p_unit, jsonb_build_object('track_batches', p_track))) ->> 'id')::uuid;
end $$;

-- a batch of an item (as postgres: batches are written by documents, no RPC exists yet)
create or replace function tests.stk_batch(p_company uuid, p_item uuid, p_no text, p_expiry date default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (p_company, p_item, p_no, p_expiry) returning id into v;
  return v;
end $$;

-- one move through the engine; q > 0 receipt, q < 0 sale unless p_type is given; p_cost null = the engine decides
create or replace function tests.stk_move(p_company uuid, p_branch uuid, p_wh uuid, p_item uuid, p_batch uuid, p_q numeric,
                                          p_cost numeric default null, p_type text default null, p_at timestamptz default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return private.apply_stock_move(p_company, p_branch, p_wh, p_item, p_batch, p_q, p_cost,
           coalesce(p_type, case when p_q > 0 then 'purchase_receipt' else 'sale' end),
           'test_doc', gen_random_uuid(), null, coalesce(p_at, now()));
end $$;

-- a simulated document: the move plus the document's own entry (see the header)
create or replace function tests.stk_doc(p_company uuid, p_branch uuid, p_wh uuid, p_item uuid, p_q numeric,
                                         p_cost numeric default null, p_batch uuid default null)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.stk_move(p_company, p_branch, p_wh, p_item, p_batch, p_q, p_cost);
  v_amount numeric := round(abs(p_q) * (r ->> 'cost_base')::numeric, 2);
begin
  if v_amount > 0 then
    perform private.post_journal(p_company, p_branch, tests.jv_today(), 'test_doc', (r ->> 'move_id')::uuid, 'document',
      case when p_q > 0
           then jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', v_amount),
                                  jsonb_build_object('account_key', 'opening_balance', 'credit', v_amount))
           else jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'debit', v_amount),
                                  jsonb_build_object('account_key', 'inventory', 'credit', v_amount)) end);
  end if;
  return r;
end $$;

-- the warning codes of an engine result, sorted, comma separated
create or replace function tests.stk_codes(p_result jsonb)
returns text language sql immutable as
$$ select coalesce(string_agg(w ->> 'code', ',' order by w ->> 'code'), '') from jsonb_array_elements(p_result -> 'warnings') w $$;

-- balance of the inventory account in the posted journals (debit - credit)
create or replace function tests.stk_ledger(p_company uuid)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0)
    from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = 'inventory' $$;

-- stock value = sum of qty x average cost over the company's balances
create or replace function tests.stk_value(p_company uuid)
returns numeric language sql stable as $$
  select coalesce(sum(sb.qty * ic.avg_cost_base), 0)
    from public.stock_balances sb join public.item_costs ic on ic.item_id = sb.item_id
   where sb.company_id = p_company $$;

create or replace function tests.stk_qty(p_company uuid, p_item uuid)
returns numeric language sql stable as
$$ select coalesce(sum(qty), 0) from public.stock_balances where company_id = p_company and item_id = p_item $$;

create or replace function tests.stk_avg(p_item uuid)
returns numeric language sql stable as $$ select avg_cost_base from public.item_costs where item_id = p_item $$;

-- the entries of the engine's cost-difference source, as 'account:debit:credit' lines
create or replace function tests.stk_diff_lines(p_company uuid, p_move uuid)
returns text language sql stable as $$
  select coalesce(string_agg(a.system_key || ':' || l.debit::numeric(20,2)::text || ':' || l.credit::numeric(20,2)::text, ',' order by l.line_no), '')
    from public.journal_entries e
    join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where e.company_id = p_company and e.source_type = 'stock_cost_diff' and e.source_id = p_move $$;

-- invariant (database.md §9.2): per (warehouse, item, batch) the balance is the sum of the moves, and every move has a balance
create or replace function tests.stk_invariants()
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    select coalesce(b.warehouse_id, m.warehouse_id), coalesce(b.item_id, m.item_id), coalesce(b.batch_id, m.batch_id)
                      from (select warehouse_id, item_id, batch_id, sum(qty) as q from public.stock_balances group by 1, 2, 3) b
                      full join (select warehouse_id, item_id, batch_id, sum(qty) as q from public.stock_moves group by 1, 2, 3) m
                        on b.warehouse_id = m.warehouse_id and b.item_id = m.item_id and b.batch_id is not distinct from m.batch_id
                     where coalesce(b.q, 0) <> coalesce(m.q, 0)) x), 0,
    'stock: every balance equals the sum of its moves');
end $$;

create or replace function tests.teardown_stock_invariants()
returns setof text language plpgsql as $$
begin
  return query select * from tests.stk_invariants();
end $$;

-- ------------------------------------------------------------------ 01 weighted average over the company
create or replace function tests.test_stk_01_weighted_average()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk1@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'A1');
  m1 jsonb; m2 jsonb;
begin
  m1 := tests.stk_move(c, b, w, i, null, 10, 100);
  return next is((m1 ->> 'cost_base')::numeric, 100::numeric, 'the first receipt costs 100');
  return next is(tests.stk_avg(i), 100::numeric, 'the average is the first cost');
  m2 := tests.stk_move(c, b, w, i, null, 10, 200);
  return next is(tests.stk_avg(i), 150::numeric, '10 at 100 then 10 at 200 => average 150');
  return next is((select last_cost_base from public.item_costs where item_id = i), 200::numeric, 'the last cost is the last receipt cost');
  return next is(tests.stk_qty(c, i), 20::numeric, 'the balance is 20');
  return next is(tests.stk_codes(m2), '', 'no warning');
  return next is((select count(*)::int from public.stock_moves where company_id = c and item_id = i), 2, 'two moves');
  return next is((select unit_cost_base from public.stock_move_costs where move_id = (m2 ->> 'move_id')::uuid), 200::numeric, 'the move cost row keeps its cost');
  -- the average is company-wide: a receipt in the transit warehouse counts in Q too
  perform tests.stk_move(c, b, t, i, null, 20, 150);
  return next is(tests.stk_avg(i), 150::numeric, '20 more at 150 keeps 150 (Q counts every warehouse, the transit one included)');
  return next is(tests.stk_qty(c, i), 40::numeric, 'the company quantity is 40');
  -- an issue leaves the average alone and is costed at it
  m1 := tests.stk_move(c, b, w, i, null, -5);
  return next is((m1 ->> 'cost_base')::numeric, 150::numeric, 'an issue is costed at the average');
  return next is(tests.stk_avg(i), 150::numeric, '... and does not change it');
  return next is(tests.stk_codes(m1), '', '... positive balance: no warning');
  return next is((select count(*)::int from public.stock_balances where company_id = c and item_id = i), 2, 'one balance row per warehouse');
end $$;

-- ------------------------------------------------------------------ 02 negative stock
create or replace function tests.test_stk_02_negative_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk2@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'N1');
  m jsonb;
begin
  perform tests.stk_move(c, b, w, i, null, 10, 100);
  perform tests.stk_move(c, b, w, i, null, 10, 200);
  m := tests.stk_move(c, b, w, i, null, -25);
  return next is(tests.stk_qty(c, i), -5::numeric, 'an issue of 25 from 20 leaves -5');
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', '... with the NEGATIVE_STOCK warning');
  return next is((m -> 'warnings' -> 0 -> 'detail' ->> 'balance')::numeric, -5::numeric, '... naming the balance');
  return next is((m ->> 'cost_base')::numeric, 150::numeric, 'the issue costs the last known average');
  return next is(tests.stk_avg(i), 150::numeric, 'the average did not move');
  -- another issue stays negative: warning again
  m := tests.stk_move(c, b, w, i, null, -1);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'a further issue warns again');
  return next is(tests.stk_qty(c, i), -6::numeric, '... balance -6');
  -- negative in a warehouse while the company total is positive still warns
  perform tests.stk_move(c, b, (r ->> 'transit')::uuid, i, null, 100, 150);
  m := tests.stk_move(c, b, w, i, null, -1);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'the warning is about the (warehouse, item, batch) balance');
end $$;

-- ------------------------------------------------------------------ 03 receipt after a negative balance: the cost-difference entry (R15)
create or replace function tests.test_stk_03_receipt_after_negative_cost_difference()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk3@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'D1');
  m jsonb; v_move uuid; v_entry public.journal_entries%rowtype;
begin
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, 10, 200);
  perform tests.stk_doc(c, b, w, i, -25);
  return next is(tests.stk_ledger(c), -750::numeric, 'before: the inventory account holds -5 x 150 = -750');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'before: ledger = sum(qty x average)');

  -- receive 10 at 180 while the average is 150: 5 units are covered at the new cost
  m := tests.stk_doc(c, b, w, i, 10, 180);
  v_move := (m ->> 'move_id')::uuid;
  return next is(tests.stk_qty(c, i), 5::numeric, 'the balance is 5');
  return next is(tests.stk_avg(i), 180::numeric, 'the average of the five that remain is 180');
  return next is(tests.stk_diff_lines(c, v_move), 'cogs:150.00:0.00,inventory:0.00:150.00',
    'cost difference 5 x 30 = 150: Dr cogs / Cr inventory (the five units already sold cost 180, not 150)');
  select * into v_entry from public.journal_entries where company_id = c and source_type = 'stock_cost_diff' and source_id = v_move;
  return next is(v_entry.branch_id, b, 'the entry is on the branch of the move');
  return next is(v_entry.status, 'posted', 'posted');
  return next is((select cost_diff_amount from public.stock_move_costs where move_id = v_move), 150::numeric, 'the cost row records the amount');
  return next is((select journal_entry_id from public.stock_move_costs where move_id = v_move), v_entry.id, '... and links the entry');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'), 1, 'one entry');
  return next is(tests.stk_ledger(c), 900::numeric, 'after: the inventory account holds 5 x 180 = 900');
  return next is(tests.stk_ledger(c), tests.stk_value(c),
    'INVARIANT: inventory ledger = sum(stock_balances.qty x item_costs.avg_cost) after the receipt');
end $$;

create or replace function tests.test_stk_04_receipt_below_average_mirror()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk4@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'M1');
  m jsonb;
begin
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, 10, 200);
  perform tests.stk_doc(c, b, w, i, -25);
  -- receive 10 at 120 while the average is 150: c < A
  m := tests.stk_doc(c, b, w, i, 10, 120);
  return next is(tests.stk_diff_lines(c, (m ->> 'move_id')::uuid), 'inventory:150.00:0.00,cogs:0.00:150.00',
    'cost difference 5 x (-30): Dr inventory / Cr cogs');
  return next is((select cost_diff_amount from public.stock_move_costs where move_id = (m ->> 'move_id')::uuid), -150::numeric,
    'the cost row records -150');
  return next is(tests.stk_avg(i), 120::numeric, 'the average of the five that remain is 120');
  return next is(tests.stk_qty(c, i), 5::numeric, 'balance 5');
  return next is(tests.stk_ledger(c), 600::numeric, 'the inventory account holds 5 x 120 = 600');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'INVARIANT (mirror): inventory ledger = sum(qty x average)');
end $$;

-- ------------------------------------------------------------------ 05 partial cover, exact zero, Q = 0
create or replace function tests.test_stk_05_partial_cover_zero_and_empty()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk5@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'P1'); j uuid := tests.stk_item(c, u, p, 'P2'); k uuid := tests.stk_item(c, u, p, 'P3');
  m jsonb;
begin
  -- Q = -5, A = 150: a receipt of 3 covers only part of the shortage
  perform tests.stk_doc(c, b, w, i, 20, 150);
  perform tests.stk_doc(c, b, w, i, -25);
  m := tests.stk_doc(c, b, w, i, 3, 180);
  return next is(tests.stk_diff_lines(c, (m ->> 'move_id')::uuid), 'cogs:90.00:0.00,inventory:0.00:90.00', 'partial cover: (180 - 150) x 3 = 90');
  return next is(tests.stk_qty(c, i), -2::numeric, 'the balance is still -2');
  return next is(tests.stk_avg(i), 150::numeric, 'nothing enters the average: it stays 150');
  return next is(tests.stk_ledger(c), -300::numeric, 'ledger = -2 x 150');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'INVARIANT after a partial cover');
  -- the rest: Q + q = 0 exactly
  m := tests.stk_doc(c, b, w, i, 2, 160);
  return next is(tests.stk_diff_lines(c, (m ->> 'move_id')::uuid), 'cogs:20.00:0.00,inventory:0.00:20.00', 'Q + q = 0: (160 - 150) x 2 = 20');
  return next is(tests.stk_qty(c, i), 0::numeric, 'the balance is exactly 0');
  return next is(tests.stk_avg(i), 150::numeric, 'with nothing left the average stays (no division by zero)');
  return next is(tests.stk_ledger(c), 0::numeric, 'ledger 0');
  -- Q = 0 (A = 150 from before): the next receipt takes the new cost as average, no cost-difference entry
  m := tests.stk_doc(c, b, w, i, 4, 200);
  return next is(tests.stk_avg(i), 200::numeric, 'Q = 0: the average is the new cost');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'
                    and source_id = (m ->> 'move_id')::uuid), 0, '... and no cost-difference entry');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'INVARIANT at Q = 0');
  -- Q < 0 and the receipt more than covers it: the rest enters the average at the new cost
  perform tests.stk_doc(c, b, w, j, 10, 100);
  perform tests.stk_doc(c, b, w, j, -14);
  m := tests.stk_doc(c, b, w, j, 10, 130);
  return next is(tests.stk_diff_lines(c, (m ->> 'move_id')::uuid), 'cogs:120.00:0.00,inventory:0.00:120.00', 'Q = -4: 4 covered, (130 - 100) x 4 = 120');
  return next is(tests.stk_qty(c, j), 6::numeric, 'balance 6');
  return next is(tests.stk_avg(j), 130::numeric, 'the six that remain are at 130');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'INVARIANT after more-than-covered');
  -- an item with no cost row: issue first (cost 0), then a receipt
  m := tests.stk_move(c, b, w, k, null, -3);
  return next is((m ->> 'cost_base')::numeric, 0::numeric, 'no cost known yet: the issue costs 0');
  m := tests.stk_move(c, b, w, k, null, 10, 50);
  return next is(tests.stk_avg(k), 50::numeric, 'a receipt after an uncosted issue: 3 covered at 50 (diff 0.. 50 x 3 = 150), rest at 50');
  return next is(tests.stk_diff_lines(c, (m ->> 'move_id')::uuid), 'cogs:150.00:0.00,inventory:0.00:150.00', '... the cost difference corrects the uncosted issue');
end $$;

-- ------------------------------------------------------------------ 06 a null cost, ZERO_COST, no zero-amount entry
create or replace function tests.test_stk_06_null_cost_and_zero_amount()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk6@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'Z1'); j uuid := tests.stk_item(c, u, p, 'Z2');
  m jsonb;
begin
  -- no cost row yet: a null cost is 0 and says so
  m := tests.stk_move(c, b, w, i, null, 5, null);
  return next is((m ->> 'cost_base')::numeric, 0::numeric, 'no cost row: a receipt without a cost costs 0');
  return next is(tests.stk_codes(m), 'ZERO_COST', '... with the ZERO_COST warning');
  return next is((select last_cost_base from public.item_costs where item_id = i), null::numeric, 'a cost-less receipt does not set the last cost');
  -- with a cost row: the current average
  perform tests.stk_move(c, b, w, j, null, 10, 80);
  m := tests.stk_move(c, b, w, j, null, 4, null);
  return next is((m ->> 'cost_base')::numeric, 80::numeric, 'a null cost is the current average');
  return next is(tests.stk_codes(m), '', '... no warning');
  return next is(tests.stk_avg(j), 80::numeric, '... the average is unchanged');
  -- Q < 0, null cost: c = A, amount 0, no entry
  perform tests.stk_move(c, b, w, j, null, -20);
  m := tests.stk_move(c, b, w, j, null, 3, null);
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'), 0,
    'null cost after a negative balance: c = A, no cost-difference entry');
  return next is((select cost_diff_amount from public.stock_move_costs where move_id = (m ->> 'move_id')::uuid), 0::numeric, 'the cost row records 0');
  return next is((select journal_entry_id from public.stock_move_costs where move_id = (m ->> 'move_id')::uuid), null::uuid, '... and no entry');
  -- a difference that rounds to 0.00 posts nothing
  m := tests.stk_move(c, b, w, j, null, 2, 80.001);
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'), 0,
    '(80.001 - 80) x 2 = 0.002 rounds to 0.00: no entry');
  -- an explicit zero cost is a cost (free goods), no warning
  m := tests.stk_move(c, b, w, i, null, 5, 0);
  return next is(tests.stk_codes(m), '', 'an explicit 0 cost is accepted without a warning');
end $$;

-- ------------------------------------------------------------------ 07 precision
create or replace function tests.test_stk_07_average_precision()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk7@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'X1');
  n int; v_in numeric := 0;
begin
  perform tests.stk_move(c, b, w, i, null, 3, 10);
  perform tests.stk_move(c, b, w, i, null, 7, 10.3333333333);
  return next is(tests.stk_avg(i), 10.2333333333::numeric, '(3 x 10 + 7 x 10.3333333333) / 10 = 10.2333333333 (10 decimals kept)');
  -- many small receipts at awkward costs: the stored average must not drift from the true weighted average
  for n in 1..300 loop
    perform tests.stk_move(c, b, w, i, null, 1.5, (n::numeric / 7) + 0.1234567);
    v_in := v_in + 1.5 * ((n::numeric / 7) + 0.1234567);
  end loop;
  v_in := v_in + 3 * 10 + 7 * 10.3333333333;
  return next ok(abs(tests.stk_value(c) - v_in) < 0.000001, 'after 302 receipts the value qty x average equals the sum of qty x cost within 0.000001');
  -- a cost with more than 10 decimals is rounded to 10
  perform tests.stk_move(c, b, w, (select tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'X2')), null, 3, 1.0 / 3);
  return next is((select avg_cost_base from public.item_costs where item_id = (select id from public.items where company_id = c and code = 'X2')),
                 0.3333333333::numeric, '1/3 is stored with 10 decimals');
end $$;

-- ------------------------------------------------------------------ 08 transfers keep the average; transit
create or replace function tests.test_stk_08_transfer_legs_keep_average()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk8@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'T1');
  m jsonb;
begin
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, 10, 200);
  m := tests.stk_move(c, b, w, i, null, -8, null, 'transfer_out');
  return next is((m ->> 'cost_base')::numeric, 150::numeric, 'the sending leg is costed at the average');
  m := tests.stk_move(c, b, t, i, null, 8, null, 'transfer_in');
  return next is((m ->> 'cost_base')::numeric, 150::numeric, 'the receiving leg at the average too (null cost)');
  return next is(tests.stk_avg(i), 150::numeric, 'the average is unchanged by a transfer');
  return next is(tests.stk_qty(c, i), 20::numeric, 'the company quantity is unchanged');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'INVARIANT after a transfer (no entries, no change)');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'), 0, 'no cost-difference entry');
  return next is((select last_cost_base from public.item_costs where item_id = i), 200::numeric, 'a transfer leg does not change the last purchase cost');
end $$;

-- ------------------------------------------------------------------ 09 FEFO
create or replace function tests.test_stk_09_fefo()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk9@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'F1', true);
  v_today date := tests.jv_today();
  bm uuid; bj uuid; bo uuid; bn uuid;
  f2 uuid := tests.stk_item(c, u, p, 'F2'); f3 uuid := tests.stk_item(c, u, p, 'F3', true);
  v jsonb;
begin
  bj := tests.stk_batch(c, i, 'JUN', v_today + 120);
  bm := tests.stk_batch(c, i, 'MAR', v_today + 30);
  perform tests.stk_move(c, b, w, i, bj, 10, 5);
  perform tests.stk_move(c, b, w, i, bm, 5, 5);
  select jsonb_agg(jsonb_build_object('b', x.batch_id, 'q', x.base_qty, 'e', x.expired) order by x.base_qty desc, x.batch_id) into v
    from private.allocate_fefo(c, w, i, 7, v_today) x;
  return next is(jsonb_array_length(v), 2, 'a sale of 7 spans two batches');
  return next is((select base_qty from private.allocate_fefo(c, w, i, 7, v_today) where batch_id = bm), 5::numeric, '5 from the batch that expires first');
  return next is((select base_qty from private.allocate_fefo(c, w, i, 7, v_today) where batch_id = bj), 2::numeric, '2 from the next');
  return next is((select string_agg(batch_id::text, ',' order by ord) from (
                    select batch_id, row_number() over () as ord from private.allocate_fefo(c, w, i, 7, v_today)) q),
                 bm::text || ',' || bj::text, 'rows come in expiry order (earliest first)');
  return next is((select count(*)::int from private.allocate_fefo(c, w, i, 3, v_today)), 1, 'a sale of 3 needs only the first batch');
  return next is((select bool_or(expired) from private.allocate_fefo(c, w, i, 7, v_today)), false, 'nothing expired');
  -- more than the stock: the rest goes to the last batch (it turns negative)
  return next is((select base_qty from private.allocate_fefo(c, w, i, 20, v_today) where batch_id = bm), 5::numeric, 'beyond the stock: the first batch gives all it has');
  return next is((select base_qty from private.allocate_fefo(c, w, i, 20, v_today) where batch_id = bj), 15::numeric, '... the last batch takes the rest (10 + 5 negative)');
  return next is((select sum(base_qty) from private.allocate_fefo(c, w, i, 20, v_today)), 20::numeric, '... and the total is what was asked');
  -- an expired batch is flagged
  bo := tests.stk_batch(c, i, 'OLD', v_today - 5);
  perform tests.stk_move(c, b, w, i, bo, 4, 5);
  return next is((select expired from private.allocate_fefo(c, w, i, 2, v_today) where batch_id = bo), true, 'an expired batch is flagged expired = true');
  return next is((select batch_id from private.allocate_fefo(c, w, i, 2, v_today) limit 1), bo, 'and, being the earliest, it comes first');
  -- the date the caller gives decides what is expired
  return next is((select expired from private.allocate_fefo(c, w, i, 2, v_today - 10) where batch_id = bo), false, 'expiry is judged at p_at');
  -- a batch without an expiry date goes last; a zero balance is skipped
  bn := tests.stk_batch(c, i, 'NOEXP', null);
  perform tests.stk_move(c, b, w, i, bn, 3, 5);
  perform tests.stk_move(c, b, w, i, bo, -4, null, 'write_off');
  return next is((select string_agg(batch_id::text, ',' order by ord) from (
                    select batch_id, row_number() over () as ord from private.allocate_fefo(c, w, i, 18, v_today)) q),
                 bm::text || ',' || bj::text || ',' || bn::text, 'an emptied batch is skipped and a batch without expiry comes last');
  -- an item without batch tracking: one row without a batch
  return next is((select count(*)::int from private.allocate_fefo(c, w, f2, 3, v_today) where batch_id is null and base_qty = 3), 1,
    'an item that does not track batches: one row, no batch');
  -- nothing in stock at all and no batch: no batch to name
  return next is(tests.inv_verrs(format($q$select * from private.allocate_fefo(%L, %L, %L, 1, %L::date)$q$, c, w,
                   f3, v_today)), '[{"field":"batch","code":"no_batch"}]'::jsonb, 'a tracked item with no batch at all: batch/no_batch');
  return next is(tests.inv_verrs(format($q$select * from private.allocate_fefo(%L, %L, %L, 0, %L::date)$q$, c, w, i, v_today)),
                 '[{"field":"base_qty","code":"invalid"}]'::jsonb, 'a quantity of 0 is invalid');
end $$;

-- ------------------------------------------------------------------ 10 batches and expiry policy in the engine
create or replace function tests.test_stk_10_batch_rules_and_expiry_policy()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk10@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  t uuid := tests.stk_item(c, u, p, 'B1', true); n uuid := tests.stk_item(c, u, p, 'B2', false); o uuid := tests.stk_item(c, u, p, 'B3', true);
  v_today date := tests.jv_today();
  bt uuid := tests.stk_batch(c, t, 'T-1', v_today + 10); bold uuid := tests.stk_batch(c, t, 'T-OLD', v_today - 3);
  bo uuid := tests.stk_batch(c, o, 'O-1', v_today + 10);
  m jsonb; e jsonb;
begin
  perform tests.stk_move(c, b, w, t, bt, 10, 5);
  perform tests.stk_move(c, b, w, t, bold, 10, 5);
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c, b, w, t)),
                 '[{"field":"batch_id","code":"required"}]'::jsonb, 'a batch-tracked item needs a batch');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, %L, 1, 5)$q$, c, b, w, n, bt)),
                 '[{"field":"batch_id","code":"not_tracked"}]'::jsonb, 'an item that does not track batches takes none');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, %L, 1, 5)$q$, c, b, w, t, bo)),
                 '[{"field":"batch_id","code":"not_found"}]'::jsonb, 'a batch of another item is refused');
  -- default policy: warn
  m := tests.stk_move(c, b, w, t, bold, -1);
  return next is(tests.stk_codes(m), 'EXPIRED_BATCH', 'issuing from an expired batch warns by default');
  return next is((m -> 'warnings' -> 0 -> 'detail' ->> 'batch_id')::uuid, bold, '... naming the batch');
  m := tests.stk_move(c, b, w, t, bt, -1);
  return next is(tests.stk_codes(m), '', 'a batch in date: no warning');
  m := tests.stk_move(c, b, w, t, bold, 2, 5);
  return next is(tests.stk_codes(m), '', 'receiving into an expired batch (a return) is not warned');
  -- block
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -1)$q$, c, b, w, t, bold));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'policy block: a sale from an expired batch is refused');
  return next is(e -> 'detail' ->> 'batch_id', bold::text, '... naming the batch');
  return next is(tests.stk_qty(c, t), 20::numeric - 1 - 1 + 2 - 0, 'nothing was written by the refused move (balance unchanged)');
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -1, null, 'transfer_out')$q$, c, b, w, t, bold));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'policy block: a transfer out of expired stock is refused too');
  m := tests.stk_move(c, b, w, t, bold, -1, null, 'write_off');
  return next is(tests.stk_codes(m), '', 'a write-off of expired stock is never blocked (that is what it is for)');
  m := tests.stk_move(c, b, w, t, bold, -1, null, 'count_adjust');
  return next is(tests.stk_codes(m), '', 'nor a count adjustment');
  m := tests.stk_move(c, b, w, t, bt, -1);
  return next is(tests.stk_codes(m), '', 'a batch in date is fine under block');
  update public.companies set settings = settings || '{"expired_batch_policy":"nonsense"}'::jsonb where id = c;
  m := tests.stk_move(c, b, w, t, bold, -1);
  return next is(tests.stk_codes(m), 'EXPIRED_BATCH', 'an unknown policy value behaves as warn');
end $$;

-- ------------------------------------------------------------------ 11 input validation
create or replace function tests.test_stk_11_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk11@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'V1'); i2 uuid := tests.stk_item(c, u, p, 'V2');
  r2 jsonb := tests.stk_new('stk11b@x.test'); c2 uuid := (r2 ->> 'company')::uuid;
  v_svc uuid;
  v_b2 uuid;
  v_w2 uuid;
begin
  perform tests.set_claims(u);
  v_svc := (public.item_upsert(c, tests.inv_item('SVC', p, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2') returning id into v_b2;
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, v_b2, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 0, 5)$q$, c, b, w, i)),
                 '[{"field":"base_qty","code":"invalid"}]'::jsonb, 'a zero quantity is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1.0000001, 5)$q$, c, b, w, i)),
                 '[{"field":"base_qty","code":"invalid"}]'::jsonb, 'more than 6 decimals are refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, -1)$q$, c, b, w, i)),
                 '[{"field":"unit_cost_base","code":"invalid"}]'::jsonb, 'a negative cost is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5, 'bogus')$q$, c, b, w, i)),
                 '[{"field":"move_type","code":"invalid"}]'::jsonb, 'an unknown move type is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5, 'sale')$q$, c, b, w, i)),
                 '[{"field":"base_qty","code":"wrong_direction"}]'::jsonb, 'a sale cannot be a receipt');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'purchase_receipt')$q$, c, b, w, i)),
                 '[{"field":"base_qty","code":"wrong_direction"}]'::jsonb, 'a purchase receipt cannot be an issue');
  return next is(tests.inv_verrs(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, 1, 5, 'purchase_receipt', 'Bad Type', %L, null, now())$q$,
                   c, b, w, i, gen_random_uuid())), '[{"field":"source_type","code":"invalid"}]'::jsonb, 'the source type has the journal format');
  return next is(tests.inv_verrs(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, 1, 5, 'purchase_receipt', 'test_doc', null, null, now())$q$,
                   c, b, w, i)), '[{"field":"source_id","code":"invalid"}]'::jsonb, 'a source id is required');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c, b, w, gen_random_uuid())),
                 '[{"field":"item_id","code":"not_found"}]'::jsonb, 'an unknown item');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c, b, w, v_svc)),
                 '[{"field":"item_id","code":"not_stock"}]'::jsonb, 'a service has no stock');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c2, b, w, i)),
                 '[{"field":"item_id","code":"not_found"},{"field":"warehouse_id","code":"not_found"},{"field":"branch_id","code":"not_found"}]'::jsonb,
                 'another company''s item, warehouse and branch are not found');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c, b, v_w2, i)),
                 '[{"field":"warehouse_id","code":"branch_mismatch"}]'::jsonb, 'a normal warehouse belongs to the branch of the move');
  return next is(tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c, v_b2, t, i2)), null::jsonb,
                 'the transit warehouse takes a move of any branch');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5)$q$, c, gen_random_uuid(), t, i)),
                 '[{"field":"branch_id","code":"not_found"}]'::jsonb, 'an unknown branch');
  -- nothing was written by any refused call
  return next is((select count(*)::int from public.stock_moves where company_id = c and item_id = i), 0, 'refused moves leave no move behind');
  return next is((select count(*)::int from public.item_costs where item_id = i), 0, '... and no cost row');
end $$;

-- ------------------------------------------------------------------ 12 atomicity of the move and its cost-difference entry
create or replace function tests.test_stk_12_atomic_with_the_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk12@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'AT1');
  e jsonb; v_moves bigint;
begin
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, -15);
  select count(*) into v_moves from public.stock_moves where company_id = c;
  -- the cogs account is deactivated: the cost-difference entry cannot post, so the receipt must not stay either
  perform tests.as_postgres();
  update public.accounts set is_active = false where company_id = c and system_key = 'cogs';
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 10, 130)$q$, c, b, w, i));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'the entry cannot post (inactive account): the engine call fails');
  return next is((select count(*) from public.stock_moves where company_id = c), v_moves, 'no move was kept');
  return next is(tests.stk_qty(c, i), -5::numeric, 'the balance is unchanged');
  return next is(tests.stk_avg(i), 100::numeric, 'the average is unchanged');
  return next is((select last_cost_base from public.item_costs where item_id = i), 100::numeric, 'the last cost is unchanged');
  update public.accounts set is_active = true where company_id = c and system_key = 'cogs';
  -- a closed period fails the same way
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 10, 130, null, %L)$q$, c, b, w, i, (now() - interval '3 years')));
  return next ok(e ->> 'code' is not null, 'a move dated in a year with no period fails and writes nothing (' || coalesce(e ->> 'code', 'no error') || ')');
  return next is((select count(*) from public.stock_moves where company_id = c), v_moves, 'still no new move');
end $$;

-- ------------------------------------------------------------------ 13 the control account is posted by key, not by hand
create or replace function tests.test_stk_13_engine_posts_to_control_account()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk13@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid;
  i uuid := tests.stk_item(c, u, (r ->> 'piece')::uuid, 'CA1');
  v_inv uuid := (select id from public.accounts where company_id = c and system_key = 'inventory');
begin
  return next ok((select is_control from public.accounts where id = v_inv), 'inventory (1141) is a control account');
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, -15);
  perform tests.stk_doc(c, b, w, i, 10, 130);
  return next ok(exists (select 1 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                          where l.company_id = c and l.account_id = v_inv and e.source_type = 'stock_cost_diff'),
    'the cost-difference entry reached the control account through the engine');
  -- the manual path is still closed
  perform tests.set_claims(u);
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, c,
      jsonb_build_object('branch_id', b, 'entry_date', tests.jv_today()::text, 'lines', jsonb_build_array(
        jsonb_build_object('account_key', 'cash', 'debit', 10), jsonb_build_object('account_key', 'inventory', 'credit', 10))))),
    '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, 'a manual journal on 1141 is still refused');
end $$;

-- ------------------------------------------------------------------ 14 locks
create or replace function tests.test_stk_14_lock_items()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk14@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  a uuid := tests.stk_item(c, u, p, 'L1'); b uuid := tests.stk_item(c, u, p, 'L2');
begin
  perform tests.as_postgres();
  return next lives_ok(format($q$select private.lock_items(array[%L, %L]::uuid[])$q$, b, a), 'lock_items takes [B, A] (the engine locks them ascending)');
  return next lives_ok(format($q$select private.lock_items(array[%L, %L, %L]::uuid[])$q$, a, a, b), 'duplicates are fine');
  return next lives_ok($q$select private.lock_items('{}'::uuid[])$q$, 'an empty list is fine');
  return next lives_ok($q$select private.lock_items(null)$q$, 'null is fine');
  return next lives_ok(format($q$select private.lock_items(array[%L]::uuid[])$q$, gen_random_uuid()), 'an unknown id locks nothing and is not an error');
  return next ok(has_function_privilege('postgres', 'private.lock_items(uuid[])', 'execute')
                 and not has_function_privilege('authenticated', 'private.lock_items(uuid[])', 'execute')
                 and not has_function_privilege('authenticated', 'private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamptz)', 'execute')
                 and not has_function_privilege('anon', 'private.allocate_fefo(uuid,uuid,uuid,numeric,date)', 'execute'),
    'the engine functions are not executable by API roles');
end $$;

-- ------------------------------------------------------------------ 15 who sees what: cost confidentiality, branch scope, company isolation
create or replace function tests.test_stk_15_visibility_and_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk15@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'R1');
  v_b2 uuid; v_w2 uuid;
  u_cash uuid := tests.create_user('stk15cash@x.test'); u_acct uuid := tests.create_user('stk15acct@x.test');
  u_store2 uuid := tests.create_user('stk15store2@x.test'); u_mgr uuid := tests.create_user('stk15mgr@x.test');
  r2 jsonb := tests.stk_new('stk15b@x.test'); u_other uuid := (r2 ->> 'user')::uuid;
begin
  perform tests.as_postgres();
  insert into public.branches (company_id, code, name_ar) values (c, 'B2', 'فرع 2') returning id into v_b2;
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, v_b2, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  perform tests.add_member(c, u_cash, 'cashier');
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.add_member(c, u_mgr, 'branch_manager');
  perform tests.add_member(c, u_store2, 'storekeeper', array['B2']);
  perform tests.stk_move(c, b, w, i, null, 10, 100);                 -- branch 1
  perform tests.stk_move(c, v_b2, v_w2, i, null, 5, 120);            -- branch 2
  perform tests.stk_move(c, b, w, i, null, -20);                     -- negative: a cost-difference later
  perform tests.stk_doc(c, b, w, i, 30, 140);

  -- a cashier: moves and balances yes, costs no
  perform tests.as_user(u_cash);
  return next ok((select count(*) from public.stock_moves) >= 4, 'a cashier sees the stock moves');
  return next ok((select count(*) from public.stock_balances) >= 2, '... and the balances');
  return next is((select count(*)::int from public.item_costs), 0, 'a cashier reads 0 rows from item_costs');
  return next is((select count(*)::int from public.stock_move_costs), 0, '... 0 rows from stock_move_costs');
  return next is((select count(*)::int from public.v_stock_moves_costed), 0, '... 0 rows from v_stock_moves_costed');
  return next is((select count(*)::int from public.v_stock_moves_costed where unit_cost_base is not null), 0, '... and no cost value through the view');
  -- the storekeeper limited to branch 2: its own branch only, still no cost
  perform tests.as_user(u_store2);
  return next is((select count(*)::int from public.stock_moves where branch_id = b), 0, 'a branch-2 storekeeper sees no branch-1 move');
  return next is((select count(*)::int from public.stock_moves where branch_id = v_b2), 1, '... and sees the branch-2 move');
  return next is((select count(*)::int from public.stock_balances where warehouse_id = w), 0, '... no branch-1 balance');
  return next is((select count(*)::int from public.stock_balances where warehouse_id = v_w2), 1, '... the branch-2 balance');
  return next is((select count(*)::int from public.item_costs) + (select count(*)::int from public.stock_move_costs)
                  + (select count(*)::int from public.v_stock_moves_costed), 0, '... and no cost anywhere');
  -- an accountant holds inventory.cost.view
  perform tests.as_user(u_acct);
  return next is((select count(*)::int from public.item_costs), 1, 'a member with inventory.cost.view reads item_costs');
  return next ok((select avg_cost_base from public.item_costs where item_id = i) > 0, 'the average cost is visible');
  return next is((select count(*)::int from public.stock_move_costs), (select count(*)::int from public.stock_moves), 'stock_move_costs: one row per move');
  return next ok((select count(*) from public.v_stock_moves_costed where unit_cost_base is not null) >= 4, 'v_stock_moves_costed shows the costs');
  -- the branch manager (all branches, cost.view)
  perform tests.as_user(u_mgr);
  return next is((select count(*)::int from public.v_stock_moves_costed), (select count(*)::int from public.stock_moves), 'a manager with cost.view sees every costed move');
  -- the owner of the other company sees nothing of this company
  perform tests.as_user(u_other);
  return next is((select count(*)::int from public.stock_moves) + (select count(*)::int from public.stock_balances)
                  + (select count(*)::int from public.item_costs) + (select count(*)::int from public.stock_move_costs)
                  + (select count(*)::int from public.v_stock_moves_costed) + (select count(*)::int from public.batches)
                  + (select count(*)::int from public.item_warehouse_settings), 0, 'another company''s member sees nothing');
  -- nobody writes through the API
  perform tests.as_user((r ->> 'user')::uuid);
  return next ok(not has_table_privilege('authenticated', 'public.stock_moves', 'insert')
                 and not has_table_privilege('authenticated', 'public.stock_balances', 'update')
                 and not has_table_privilege('authenticated', 'public.item_costs', 'update')
                 and not has_table_privilege('authenticated', 'public.stock_move_costs', 'insert')
                 and not has_table_privilege('authenticated', 'public.batches', 'insert')
                 and not has_table_privilege('authenticated', 'public.v_stock_moves_costed', 'insert'),
    'no write privilege for the API role on any stock table or the view');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 16 the audit log carries no cost
create or replace function tests.test_stk_16_audit_has_no_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk16@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'AU1');
begin
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, -15);
  perform tests.stk_doc(c, b, w, i, 10, 130);
  perform tests.as_postgres();
  return next ok((select count(*) from audit.log where company_id = c and table_name in ('stock_moves', 'stock_balances', 'stock_move_costs', 'item_costs')) > 0,
    'the stock tables are audited');
  return next is((select count(*)::int from audit.log
                   where company_id = c and table_name in ('stock_moves', 'stock_balances', 'stock_move_costs', 'item_costs')
                     and (coalesce(new_data, '{}'::jsonb) ?| array['avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount']
                          or coalesce(old_data, '{}'::jsonb) ?| array['avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount'])), 0,
    'no audit row of a stock table holds a cost value (audit_log_list is open to members without inventory.cost.view)');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'stock_moves' and action = 'insert'), 3, 'each move is audited once');
end $$;

-- ------------------------------------------------------------------ 17 the ledger of moves is immutable
create or replace function tests.test_stk_17_moves_are_immutable()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk17@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'IM1');
  m jsonb := tests.stk_move(c, b, w, i, null, 10, 100);
begin
  return next is(tests.inv_err(format($q$update public.stock_moves set qty = 11 where id = %L$q$, m ->> 'move_id')) ->> 'code', 'STOCK_MOVE_IMMUTABLE', 'a move cannot be updated');
  return next is(tests.inv_err(format($q$delete from public.stock_moves where id = %L$q$, m ->> 'move_id')) ->> 'code', 'STOCK_MOVE_IMMUTABLE', '... or deleted');
  return next is(tests.inv_err(format($q$update public.stock_move_costs set unit_cost_base = 1 where move_id = %L$q$, m ->> 'move_id')) ->> 'code', 'STOCK_MOVE_IMMUTABLE', 'nor its cost row');
  begin
    insert into public.stock_moves (company_id, branch_id, warehouse_id, item_id, move_date, qty, move_type, source_type, source_id)
    values (c, b, w, i, now(), 0, 'opening', 'test_doc', gen_random_uuid());
    return next fail('a zero-quantity move is refused by the table');
  exception when check_violation then
    return next pass('a zero-quantity move is refused by the table');
  end;
end $$;

-- ------------------------------------------------------------------ 18 shape of the schema
create or replace function tests.test_stk_18_schema_shape()
returns setof text language plpgsql as $$
begin
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.stock_balances'::regclass and contype = 'u'
                    and pg_get_constraintdef(oid) like '%NULLS NOT DISTINCT%' and pg_get_constraintdef(oid) like '%warehouse_id, item_id, batch_id%'), 1,
    'stock_balances: unique nulls not distinct (warehouse_id, item_id, batch_id)');
  return next is((select reloptions::text from pg_class where oid = 'public.v_stock_moves_costed'::regclass), '{security_invoker=on}', 'the view is security_invoker');
  return next is((select data_type || ':' || numeric_precision || ',' || numeric_scale from information_schema.columns
                   where table_schema = 'public' and table_name = 'stock_balances' and column_name = 'qty'), 'numeric:20,6', 'quantities are numeric(20,6)');
  return next is((select numeric_precision || ',' || numeric_scale from information_schema.columns
                   where table_schema = 'public' and table_name = 'item_costs' and column_name = 'avg_cost_base'), '30,10', 'the average cost has 10 decimals');
  return next is((select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'stock_moves'
                     and column_name ~ 'cost'), 0, 'stock_moves carries no cost column (costs live in stock_move_costs)');
  return next is((select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace and proname ~ '^(stock_|apply_stock|allocate_fefo|lock_items)'), 0,
    'the engine adds no public function');
  -- Task 1 stand-in is gone: item_upsert checks the real table
  return next ok(to_regclass('public.stock_moves') is not null, 'public.stock_moves exists (item_upsert checks it at run time)');
end $$;
