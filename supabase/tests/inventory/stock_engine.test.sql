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
-- Fix round 1 (ruling R17): the simulated document posts EXACTLY the cost_amount the engine returns (positive: Dr inventory,
-- negative: Cr inventory), so the ledger must equal the sum of item_costs.stock_value_base to the cent.
-- Fix round 2 (ruling R19): goods in transit are NOT part of the item value or of the cost quantity Q. A transfer is staged:
-- SEND = transfer_out of the source warehouse (a plain issue, amount X) + transfer_in to the transit warehouse (quantity only,
-- cost_amount 0); the document posts Dr goods_in_transit / Cr inventory X. RECEIVE = transfer_out of the transit warehouse
-- (quantity only) + transfer_in to the destination with p_cost_amount = the prorated part of X (a plain receipt); the document
-- posts Dr inventory / Cr goods_in_transit; the last receipt (or the shortage write-off) takes the remainder. tests.stk_send,
-- tests.stk_recv and tests.stk_short simulate that and keep the open in-transit amounts in tests.stk_transfers.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a company with its main branch, main warehouse W, the transit warehouse T and a unit: {user, company, branch, wh, transit, piece}
create or replace function tests.stk_new(p_email text, p_activity text default 'supermarket')
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company(p_email, p_activity);
  c uuid := (r ->> 'company')::uuid;
begin
  -- O22 (migration 12): a piece and a carton do not allow fractions; the quantities of the stock fixtures are fractional on purpose (cost rounding),
  -- so their piece and carton units allow them. The rule itself is tested in ui_reads.test.sql, which sets the flag explicitly.
  if exists (select 1 from pg_attribute a where a.attrelid = 'public.units'::regclass and a.attname = 'allows_fractions' and not a.attisdropped) then
    execute 'update public.units set allows_fractions = true where company_id = $1 and name_ar in (''حبة'', ''كرتونة'')' using c;
  end if;
  -- O37 (N5, 20270113000001): onboarding now writes allow_negative_stock = false. The suites built on this fixture were written for the earlier
  -- default (key absent = allowed) and set the key themselves where they test it, so the fixture keeps that state; the new default is tested in
  -- nav/n5_stock.test.sql.
  update public.companies set settings = settings - 'allow_negative_stock' where id = c;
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

-- one move through the engine; q > 0 receipt, q < 0 sale unless p_type is given; p_cost null = the engine decides;
-- p_amount = the exact cost_amount of an inbound move (R19)
create or replace function tests.stk_move(p_company uuid, p_branch uuid, p_wh uuid, p_item uuid, p_batch uuid, p_q numeric,
                                          p_cost numeric default null, p_type text default null, p_at timestamptz default null,
                                          p_amount numeric default null, p_line uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return private.apply_stock_move(p_company, p_branch, p_wh, p_item, p_batch, p_q, p_cost,
           coalesce(p_type, case when p_q > 0 then 'purchase_receipt' else 'sale' end),
           'test_doc', gen_random_uuid(), p_line, coalesce(p_at, now()), p_amount);
end $$;

-- the document's own entry for EXACTLY the cost_amount of an engine result: + Dr inventory / Cr p_other, - Dr p_other / Cr inventory
create or replace function tests.stk_post(p_company uuid, p_branch uuid, p_result jsonb, p_other text)
returns void language plpgsql as $$
declare v_amount numeric := (p_result ->> 'cost_amount')::numeric;
begin
  if v_amount <> 0 then
    perform private.post_journal(p_company, p_branch, tests.jv_today(), 'test_doc', (p_result ->> 'move_id')::uuid, 'document',
      case when v_amount > 0
           then jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', v_amount),
                                  jsonb_build_object('account_key', p_other, 'credit', v_amount))
           else jsonb_build_array(jsonb_build_object('account_key', p_other, 'debit', - v_amount),
                                  jsonb_build_object('account_key', 'inventory', 'credit', - v_amount)) end);
  end if;
end $$;

-- a simulated document: the move plus the document's own entry for EXACTLY the cost_amount the engine returned
create or replace function tests.stk_doc(p_company uuid, p_branch uuid, p_wh uuid, p_item uuid, p_q numeric,
                                         p_cost numeric default null, p_batch uuid default null, p_type text default null,
                                         p_amount numeric default null)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.stk_move(p_company, p_branch, p_wh, p_item, p_batch, p_q, p_cost, p_type, null, p_amount);
begin
  perform tests.stk_post(p_company, p_branch, r, case when (r ->> 'cost_amount')::numeric > 0 then 'opening_balance' else 'cogs' end);
  return r;
end $$;

-- the exact undo of an OPENING receipt (Task 4, R29): an 'opening_reversal' issue of the same quantity with the receipt's amount,
-- referring to the receipt's move; the document posts Dr opening_balance / Cr inventory for it. The engine restores the average
-- and the last cost the item had before the receipt.
create or replace function tests.stk_undo(p_company uuid, p_branch uuid, p_wh uuid, p_item uuid, p_q numeric, p_rcpt jsonb, p_batch uuid default null)
returns jsonb language plpgsql as $$
declare r jsonb := tests.stk_move(p_company, p_branch, p_wh, p_item, p_batch, - p_q, null, 'opening_reversal', null,
                                  (p_rcpt ->> 'cost_amount')::numeric, (p_rcpt ->> 'move_id')::uuid);
begin
  perform tests.stk_post(p_company, p_branch, r, 'opening_balance');
  return r;
end $$;

-- open transfers (R19): what is in transit and the amount the goods_in_transit account must still hold for it
create table if not exists tests.stk_transfers (
  id uuid primary key default gen_random_uuid(), company_id uuid not null, item_id uuid not null,
  qty_sent numeric not null, amt_sent numeric not null, qty_left numeric not null, amt_left numeric not null);

-- SEND: transfer_out of p_wh (plain issue, amount X) + transfer_in to the transit warehouse (quantity only);
-- the document posts Dr goods_in_transit / Cr inventory X. Returns the transfer id.
create or replace function tests.stk_send(p_company uuid, p_branch uuid, p_wh uuid, p_transit uuid, p_item uuid, p_q numeric,
                                          p_batch uuid default null)
returns uuid language plpgsql as $$
declare o jsonb; n jsonb; v_id uuid := gen_random_uuid();
begin
  o := tests.stk_move(p_company, p_branch, p_wh, p_item, p_batch, - p_q, null, 'transfer_out');
  perform tests.stk_post(p_company, p_branch, o, 'goods_in_transit');
  n := tests.stk_move(p_company, p_branch, p_transit, p_item, p_batch, p_q, null, 'transfer_in');
  if (n ->> 'cost_amount')::numeric <> 0 then
    raise exception 'the transit leg must be quantity only, got %', n ->> 'cost_amount';
  end if;
  insert into tests.stk_transfers values (v_id, p_company, p_item, p_q, - (o ->> 'cost_amount')::numeric, p_q, - (o ->> 'cost_amount')::numeric);
  return v_id;
end $$;

-- the prorated part of the open amount for p_q of the quantity (the last quantity takes the remainder)
create or replace function tests.stk_part(p_transfer uuid, p_q numeric)
returns numeric language sql stable as $$
  select case when p_q = x.qty_left then x.amt_left else least(x.amt_left, round(x.amt_sent * p_q / x.qty_sent, 2)) end
    from tests.stk_transfers x where x.id = p_transfer $$;

-- RECEIVE p_q of a transfer into p_wh: transfer_out of the transit warehouse (quantity only) + transfer_in with p_cost_amount;
-- the document posts Dr inventory / Cr goods_in_transit. Returns the engine result of the receiving leg.
create or replace function tests.stk_recv(p_transfer uuid, p_branch uuid, p_wh uuid, p_transit uuid, p_q numeric)
returns jsonb language plpgsql as $$
declare x tests.stk_transfers%rowtype; v_amt numeric; o jsonb; n jsonb;
begin
  select * into x from tests.stk_transfers where id = p_transfer;
  v_amt := tests.stk_part(p_transfer, p_q);
  o := tests.stk_move(x.company_id, p_branch, p_transit, x.item_id, null, - p_q, null, 'transfer_out');
  if (o ->> 'cost_amount')::numeric <> 0 then
    raise exception 'the transit leg must be quantity only, got %', o ->> 'cost_amount';
  end if;
  n := tests.stk_move(x.company_id, p_branch, p_wh, x.item_id, null, p_q, null, 'transfer_in', null, v_amt);
  perform tests.stk_post(x.company_id, p_branch, n, 'goods_in_transit');
  update tests.stk_transfers set qty_left = qty_left - p_q, amt_left = amt_left - v_amt where id = p_transfer;
  return n;
end $$;

-- a SHORTAGE of p_q of a transfer: write_off of the transit warehouse (quantity only); Dr inventory_adjust / Cr goods_in_transit
create or replace function tests.stk_short(p_transfer uuid, p_branch uuid, p_transit uuid, p_q numeric)
returns numeric language plpgsql as $$
declare x tests.stk_transfers%rowtype; v_amt numeric; o jsonb;
begin
  select * into x from tests.stk_transfers where id = p_transfer;
  v_amt := tests.stk_part(p_transfer, p_q);
  o := tests.stk_move(x.company_id, p_branch, p_transit, x.item_id, null, - p_q, null, 'write_off');
  if (o ->> 'cost_amount')::numeric <> 0 then
    raise exception 'the transit leg must be quantity only, got %', o ->> 'cost_amount';
  end if;
  if v_amt <> 0 then
    perform private.post_journal(x.company_id, p_branch, tests.jv_today(), 'test_doc', (o ->> 'move_id')::uuid, 'shortage',
      jsonb_build_array(jsonb_build_object('account_key', 'inventory_adjust', 'debit', v_amt),
                        jsonb_build_object('account_key', 'goods_in_transit', 'credit', v_amt)));
  end if;
  update tests.stk_transfers set qty_left = qty_left - p_q, amt_left = amt_left - v_amt where id = p_transfer;
  return v_amt;
end $$;

-- the goods_in_transit account in the posted journals (debit - credit), and the sum of the open in-transit amounts
create or replace function tests.stk_git_ledger(p_company uuid)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0)
    from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = 'goods_in_transit' $$;
create or replace function tests.stk_git_open(p_company uuid)
returns numeric language sql stable as $$ select coalesce(sum(amt_left), 0) from tests.stk_transfers where company_id = p_company $$;

-- the warning codes of an engine result, sorted, comma separated
create or replace function tests.stk_codes(p_result jsonb)
returns text language sql immutable as
$$ select coalesce(string_agg(w ->> 'code', ',' order by w ->> 'code' collate "C"), '') from jsonb_array_elements(p_result -> 'warnings') w $$;

-- balance of the inventory account in the posted journals (debit - credit), less what customers have bought and not taken (T012: 1141 - 1143)
create or replace function tests.stk_ledger(p_company uuid)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0)
    from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key in ('inventory', 'inventory_undelivered') $$;

-- the engine's money value of the stock: sum of item_costs.stock_value_base
create or replace function tests.stk_value(p_company uuid)
returns numeric language sql stable as
$$ select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = p_company $$;

-- the three value invariants (R17) after a scenario that posted every document leg through tests.stk_doc:
-- (1) the inventory account = the sum of stock_value_base EXACTLY; (2) Q >= 0 => |value - Q x average| <= 0.01; (3) Q = 0 => value = 0
create or replace function tests.stk_ties(p_company uuid, p_label text default '')
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is(tests.stk_ledger(p_company), tests.stk_value(p_company), p_label || 'INVARIANT 1: inventory ledger = sum(stock_value_base) exactly');
  return next is((select count(*)::int from public.item_costs ic
                   where ic.company_id = p_company
                     and tests.stk_qty(p_company, ic.item_id) >= 0
                     and abs(ic.stock_value_base - tests.stk_qty(p_company, ic.item_id) * ic.avg_cost_base) > 0.01), 0,
    p_label || 'INVARIANT 2: Q >= 0 => |value - Q x average| <= 0.01');
  return next is((select count(*)::int from public.item_costs ic
                   where ic.company_id = p_company and tests.stk_qty(p_company, ic.item_id) = 0 and ic.stock_value_base <> 0), 0,
    p_label || 'INVARIANT 3: Q = 0 => value = 0');
  return next is(tests.stk_git_ledger(p_company), tests.stk_git_open(p_company), p_label || 'INVARIANT 4: goods_in_transit ledger = sum of the open in-transit amounts');
  -- Task EN (O11): the engine's own stock_rounding entries (the `rounding` account) add up to the residuals recorded on the cost rows
  return next is(tests.stk_rnd_ledger(p_company), tests.stk_rnd_sum(p_company), p_label || 'INVARIANT 5: the stock_rounding entries on the rounding account = sum of the residuals');
end $$;

-- Task EN (O11): the rounding entries of the engine. The residual of a move is recorded on its cost row as rounding_amount (read
-- through to_jsonb so these helpers also run before the column exists): + = Dr rounding / Cr inventory, - = Dr inventory / Cr rounding.
create or replace function tests.stk_rnd_lines(p_company uuid, p_move uuid)
returns text language sql stable as $$
  select coalesce(string_agg(a.system_key || ':' || l.debit::numeric(20,2)::text || ':' || l.credit::numeric(20,2)::text, ',' order by l.line_no), '')
    from public.journal_entries e
    join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where e.company_id = p_company and e.source_type = 'stock_rounding' and e.source_id = p_move $$;
create or replace function tests.stk_rnd_ledger(p_company uuid)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0)
    from public.journal_entries e
    join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where e.company_id = p_company and e.source_type = 'stock_rounding' and a.system_key = 'rounding' $$;
create or replace function tests.stk_rnd_sum(p_company uuid)
returns numeric language sql stable as $$
  select coalesce(sum((to_jsonb(c) ->> 'rounding_amount')::numeric), 0) from public.stock_move_costs c where c.company_id = p_company $$;
-- the balance of an account key over every posted line (debit - credit)
create or replace function tests.stk_key_balance(p_company uuid, p_key text)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0)
    from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = p_key $$;
-- allow_negative_stock = false for the company (the engine tests set it directly; the RPC has its own test)
create or replace function tests.stk_neg_off(p_company uuid, p_value text default 'false')
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update public.companies set settings = settings || jsonb_build_object('allow_negative_stock', p_value::jsonb) where id = p_company;
end $$;

-- Q for cost: the quantity in the normal warehouses (the transit warehouse is quantity only, R19), less what is reserved (T012)
create or replace function tests.stk_qty(p_company uuid, p_item uuid)
returns numeric language sql stable as
$$ select (select coalesce(sum(sb.qty), 0) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
    where sb.company_id = p_company and sb.item_id = p_item and w.kind <> 'transit') - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company and sr.item_id = p_item) $$;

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
  -- R17: after every test of the suite, whatever it did, the money value of every item stays within the bounds
  return next is((select count(*)::int from public.item_costs ic
                   where tests.stk_qty(ic.company_id, ic.item_id) = 0 and ic.stock_value_base <> 0), 0,
    'stock: an item with no stock has no value');
  return next is((select count(*)::int from public.item_costs ic
                   where tests.stk_qty(ic.company_id, ic.item_id) > 0
                     and abs(ic.stock_value_base - tests.stk_qty(ic.company_id, ic.item_id) * ic.avg_cost_base) > 0.01), 0,
    'stock: with stock on hand, |value - Q x average| <= 0.01');
  -- T012: what is reserved, said three ways (the total, the lines, the ledger), and its cost twice
  return next is((select count(*)::int from (select warehouse_id, item_id, sum(a) as a, sum(b) as b, sum(c) as c from (
                      select warehouse_id, item_id, qty as a, 0 as b, 0 as c from public.stock_reserved
                      union all select warehouse_id, item_id, 0, reserved_qty, 0 from public.sales_line_reservations
                      union all select warehouse_id, item_id, 0, 0, qty from public.stock_reservation_moves) u group by 1, 2) x where a <> b or a <> c), 0,
    'stock: the reserved total = the open lines = the reservation ledger');
  return next is((select count(*)::int from public.sales_line_reservation_costs k join public.sales_line_reservations l on l.line_id = k.line_id
                   where k.reserved_value <> (select sum(c.reserved_value) from public.stock_reservation_moves m join public.stock_reservation_move_costs c on c.move_id = m.id where m.line_id = k.line_id)
                      or (l.reserved_qty = 0 and k.reserved_value <> 0)), 0,
    'stock: the reserved value of a line = its ledger, and 0 when nothing is left');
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
  return next is((m1 ->> 'cost_amount')::numeric, 1000::numeric, 'cost_amount = the amount the document posts to inventory (Dr, positive): 10 x 100');
  return next is((select stock_value_base from public.item_costs where item_id = i), 1000::numeric, 'the stock value is 1000');
  return next is(tests.stk_avg(i), 100::numeric, 'the average is the first cost');
  m2 := tests.stk_move(c, b, w, i, null, 10, 200);
  return next is(tests.stk_avg(i), 150::numeric, '10 at 100 then 10 at 200 => average 150');
  return next is((select last_cost_base from public.item_costs where item_id = i), 200::numeric, 'the last cost is the last receipt cost');
  return next is(tests.stk_qty(c, i), 20::numeric, 'the balance is 20');
  return next is(tests.stk_codes(m2), '', 'no warning');
  return next is((select count(*)::int from public.stock_moves where company_id = c and item_id = i), 2, 'two moves');
  return next is((select unit_cost_base from public.stock_move_costs where move_id = (m2 ->> 'move_id')::uuid), 200::numeric, 'the move cost row keeps its cost');
  -- the transit warehouse is quantity only (R19): no amount, no value, the average, last cost and Q are untouched
  m2 := tests.stk_move(c, b, t, i, null, 20, null, 'transfer_in');   -- Task 5 carry: transfer_in without a cost (a cost is refused there)
  return next is((m2 ->> 'cost_amount')::numeric, 0::numeric, 'a receipt into the transit warehouse has cost_amount 0 (quantity only)');
  return next is(tests.stk_avg(i), 150::numeric, '... the average is unchanged');
  return next is((select stock_value_base from public.item_costs where item_id = i), 3000::numeric, '... so is the value');
  return next is((select last_cost_base from public.item_costs where item_id = i), 200::numeric, '... and the last cost');
  return next is(tests.stk_qty(c, i), 20::numeric, 'the cost quantity Q is 20 (the transit warehouse is not part of it)');
  return next is((select sum(qty) from public.stock_balances where company_id = c and item_id = i), 40::numeric, 'the stock on hand, transit included, is 40');
  -- an issue leaves the average alone and is costed at it
  m1 := tests.stk_move(c, b, w, i, null, -5);
  return next is((m1 ->> 'cost_amount')::numeric, -750::numeric, 'an issue returns a negative cost_amount (Cr inventory): 5 x 150');
  return next is((select stock_value_base from public.item_costs where item_id = i), 2250::numeric, 'the value is 3000 - 750');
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
  m jsonb; v_w2 uuid;
begin
  perform tests.stk_move(c, b, w, i, null, 10, 100);
  perform tests.stk_move(c, b, w, i, null, 10, 200);
  m := tests.stk_move(c, b, w, i, null, -25);
  return next is((m ->> 'cost_amount')::numeric, -3750::numeric, 'the issue across zero takes the whole value 3000 plus 5 x 150');
  return next is((select stock_value_base from public.item_costs where item_id = i), -750::numeric, 'the value is -750');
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
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  perform tests.stk_move(c, b, v_w2, i, null, 100, 150);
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

-- ------------------------------------------------------------------ 07 rounding: the books tie to the cent (R17)
create or replace function tests.test_stk_07_rounding_ties_to_the_ledger()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk7@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'X1'); j uuid := tests.stk_item(c, u, p, 'X2'); k uuid := tests.stk_item(c, u, p, 'X3');
  n int; m jsonb; v_amounts numeric[] := '{}';
begin
  -- the reviewer's reproduction: receive 3 for 10.00 (3.3333333333 each), sell 1 + 1 + 1, 101 times
  for n in 1..101 loop
    perform tests.stk_doc(c, b, w, i, 3, 3.3333333333);
    m := tests.stk_doc(c, b, w, i, -1);
    if n = 1 then v_amounts := v_amounts || (m ->> 'cost_amount')::numeric; end if;
    m := tests.stk_doc(c, b, w, i, -1);
    if n = 1 then v_amounts := v_amounts || (m ->> 'cost_amount')::numeric; end if;
    m := tests.stk_doc(c, b, w, i, -1);
    if n = 1 then v_amounts := v_amounts || (m ->> 'cost_amount')::numeric; end if;
  end loop;
  return next is(v_amounts, array[-3.33, -3.34, -3.33]::numeric[], 'the three sales take 3.33, 3.34 and the last takes what is left (3.33): 10.00 in all');
  return next is(tests.stk_qty(c, i), 0::numeric, 'after 101 cycles the quantity is 0');
  return next is(tests.stk_ledger(c), 0::numeric, '... and the ledger is exactly 0 (it was 1.01 with per-move rounding)');
  return next is((select stock_value_base from public.item_costs where item_id = i), 0::numeric, '... and so is the stock value');
  return query select * from tests.stk_ties(c, 'cycles: ');

  -- the average is value / quantity: 3 at 10 then 7 at 10.3333333333
  perform tests.stk_doc(c, b, w, j, 3, 10);
  m := tests.stk_doc(c, b, w, j, 7, 10.3333333333);
  return next is((m ->> 'cost_amount')::numeric, 72.33::numeric, 'the receipt amount is round(7 x 10.3333333333, 2) = 72.33');
  return next is((select stock_value_base from public.item_costs where item_id = j), 102.33::numeric, 'value 30.00 + 72.33');
  return next is(tests.stk_avg(j), 10.233::numeric, 'the average is value / quantity = 102.33 / 10');
  return query select * from tests.stk_ties(c, 'two receipts: ');

  -- a cost with more than 10 decimals; 1/3 each, three of them
  m := tests.stk_doc(c, b, w, k, 3, 1.0 / 3);
  return next is((select last_cost_base from public.item_costs where item_id = k), 0.3333333333::numeric, 'a cost is kept with 10 decimals');
  return next is((m ->> 'cost_amount')::numeric, 1.00::numeric, '3 x 0.3333333333 = 1.00');
  return query select * from tests.stk_ties(c, 'one third: ');

  -- many receipts at awkward costs
  for n in 1..300 loop
    perform tests.stk_doc(c, b, w, j, 1.5, (n::numeric / 7) + 0.1234567);
  end loop;
  return query select * from tests.stk_ties(c, '300 receipts: ');
end $$;

-- ------------------------------------------------------------------ 19 a negative-stock sequence with awkward costs
create or replace function tests.test_stk_19_negative_sequence_awkward_costs()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk19@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'NG1');
  m jsonb;
begin
  m := tests.stk_doc(c, b, w, i, 7, 1.1111111111);
  return next is((m ->> 'cost_amount')::numeric, 7.78::numeric, 'receive 7 at 1.1111111111: round(7.7777777777, 2) = 7.78');
  return next is(tests.stk_avg(i), 1.1114285714::numeric, 'average 7.78 / 7');
  m := tests.stk_doc(c, b, w, i, -9);
  return next is((m ->> 'cost_amount')::numeric, -10.00::numeric, 'sell 9: the whole value 7.78 plus 2 x 1.1114285714 = 2.22');
  return next is(tests.stk_qty(c, i), -2::numeric, 'quantity -2');
  return next is((select stock_value_base from public.item_costs where item_id = i), -2.22::numeric, 'value -2.22');
  m := tests.stk_doc(c, b, w, i, 5, 1.3333333333);
  return next is((m ->> 'cost_amount')::numeric, 6.67::numeric, 'receive 5 at 1.3333333333: the document posts 6.67');
  return next is((select stock_value_base from public.item_costs where item_id = i), 4.00::numeric, 'target value: 3 left x 1.3333333333 = 4.00');
  return next is(tests.stk_diff_lines(c, (m ->> 'move_id')::uuid), 'cogs:0.45:0.00,inventory:0.00:0.45',
    'the balancing entry is 4.00 - (-2.22 + 6.67) = -0.45: Dr cogs / Cr inventory');
  return next is(tests.stk_avg(i), 1.3333333333::numeric, 'the remainder enters at the new cost');
  return query select * from tests.stk_ties(c, 'negative sequence: ');
  -- shortage again, partial cover with awkward numbers, then the exact cover
  perform tests.stk_doc(c, b, w, i, -7);
  perform tests.stk_doc(c, b, w, i, 2, 1.7777777777);
  return next is(tests.stk_qty(c, i), -2::numeric, 'quantity -2 again');
  return query select * from tests.stk_ties(c, 'partial cover: ');
  perform tests.stk_doc(c, b, w, i, 2, 1.9999999999);
  return next is(tests.stk_qty(c, i), 0::numeric, 'exact cover: quantity 0');
  return next is((select stock_value_base from public.item_costs where item_id = i), 0::numeric, '... value 0');
  return query select * from tests.stk_ties(c, 'exact cover: ');
end $$;

-- ------------------------------------------------------------------ 20 a scripted sequence of 240+ mixed moves, staged transfers included
create or replace function tests.test_stk_20_scripted_sequence()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk20@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_w2 uuid;
  v_items uuid[] := array[tests.stk_item(c, u, p, 'S1'), tests.stk_item(c, u, p, 'S2'), tests.stk_item(c, u, p, 'S3')];
  n int; k int; v_item uuid; v_q numeric; v_moves int := 0; v_bad int := 0; v_first_bad int; v_emptied int := 0;
  v_tid uuid; v_left numeric; v_rcpt jsonb; v_rev jsonb; v_undone int := 0; v_restore_bad int := 0; v_s0 record; v_s1 record; v_sends int := 0; v_recvs int := 0; v_shorts int := 0; v_git_bad int := 0;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  for n in 1..240 loop
    v_item := v_items[1 + (n % 3)];
    k := (n * 7919) % 14;
    v_q := tests.stk_qty(c, v_item);
    v_tid := null;
    select x.id, x.qty_left into v_tid, v_left from tests.stk_transfers x where x.company_id = c and x.item_id = v_item and x.qty_left > 0 order by x.id limit 1;
    if k < 6 then          -- receipt, an awkward quantity and cost
      select ic.avg_cost_base a, ic.last_cost_base l, ic.stock_value_base v into v_s0 from public.item_costs ic where ic.item_id = v_item;
      v_rcpt := tests.stk_doc(c, b, w, v_item, ((n * 31) % 9 + 1) * 0.75, ((n * 53) % 97) / 8.0 + 0.17, null,
                              case when n % 7 = 0 and v_q >= 0 then 'opening' end);
      v_moves := v_moves + 1;
      if n % 7 = 0 and v_q >= 0 then   -- Task 4: undo that opening receipt exactly (same quantity, the original amount)
        v_rev := tests.stk_undo(c, b, w, v_item, ((n * 31) % 9 + 1) * 0.75, v_rcpt);
        v_moves := v_moves + 1;
        v_undone := v_undone + 1;
        select ic.avg_cost_base a, ic.last_cost_base l, ic.stock_value_base v into v_s1 from public.item_costs ic where ic.item_id = v_item;
        if v_s1.a is distinct from v_s0.a or v_s1.l is distinct from v_s0.l or v_s1.v is distinct from v_s0.v then
          v_restore_bad := v_restore_bad + 1;
        end if;
      end if;
    elsif k < 9 then       -- issue of an awkward quantity (the stock may go negative)
      perform tests.stk_doc(c, b, w, v_item, - (((n * 17) % 6 + 1) * 0.5));
      v_moves := v_moves + 1;
    elsif k < 11 and v_q > 0 then   -- sell out exactly what is there
      perform tests.stk_doc(c, b, w, v_item, - v_q);
      v_moves := v_moves + 1;
      v_emptied := v_emptied + 1;
    elsif k in (11, 12) then        -- SEND a transfer of an awkward quantity (out of W, into the transit warehouse)
      perform tests.stk_send(c, b, w, t, v_item, ((n * 13) % 5 + 1) * 0.35);
      v_moves := v_moves + 2;
      v_sends := v_sends + 1;
    elsif v_tid is not null and n % 5 = 0 then   -- a shortage: the whole open quantity is lost
      perform tests.stk_short(v_tid, b, t, v_left);
      v_moves := v_moves + 1;
      v_shorts := v_shorts + 1;
    elsif v_tid is not null then    -- RECEIVE a part (or the rest) into W2
      perform tests.stk_recv(v_tid, b, v_w2, t, least(v_left, 0.25));
      v_moves := v_moves + 2;
      v_recvs := v_recvs + 1;
    else                            -- nothing in transit: a plain receipt instead
      perform tests.stk_doc(c, b, w, v_item, 1.25, 7.77);
      v_moves := v_moves + 1;
    end if;
    if tests.stk_ledger(c) <> tests.stk_value(c) then
      v_bad := v_bad + 1;
      v_first_bad := coalesce(v_first_bad, n);
    end if;
    if tests.stk_git_ledger(c) <> tests.stk_git_open(c) then
      v_git_bad := v_git_bad + 1;
    end if;
  end loop;
  return next ok(v_moves >= 240, 'the script made ' || v_moves || ' moves');
  return next is((select count(*)::int from public.stock_moves where company_id = c), v_moves, 'every scripted move is a stock move');
  return next ok(v_undone > 3, 'the script undid ' || v_undone || ' receipts exactly');
  return next is(v_restore_bad, 0, 'every undo gave back the average, the last cost and the value of before the receipt');
  return next ok(v_emptied > 5, 'the script emptied a stock ' || v_emptied || ' times');
  return next ok(v_sends > 10 and v_recvs > 5 and v_shorts > 0, 'the script staged ' || v_sends || ' sends, ' || v_recvs || ' receipts and ' || v_shorts || ' shortages');
  return next is(v_bad, 0, 'the ledger equalled the stock value after EVERY step (first difference at step ' || coalesce(v_first_bad::text, 'none') || ')');
  return next is(v_git_bad, 0, 'goods_in_transit equalled the open in-transit amounts after EVERY step');
  return query select * from tests.stk_ties(c, 'script: ');
  -- settle what is still in transit: the receipts take the remainders, goods_in_transit ends at exactly 0
  for v_tid, v_left in select x.id, x.qty_left from tests.stk_transfers x where x.company_id = c and x.qty_left > 0 order by x.id loop
    perform tests.stk_recv(v_tid, b, v_w2, t, v_left);
  end loop;
  return next is(tests.stk_git_ledger(c), 0::numeric, 'every transfer settled: goods_in_transit is exactly 0');
  return next is((select count(*)::int from tests.stk_transfers where company_id = c and (qty_left <> 0 or amt_left <> 0)), 0, '... and no transfer keeps an open amount');
  return next is((select coalesce(sum(qty), 0) from public.stock_balances where company_id = c and warehouse_id = t), 0::numeric, '... and nothing is left in the transit warehouse');
  return query select * from tests.stk_ties(c, 'script settled: ');
end $$;

-- ------------------------------------------------------------------ 08 a transfer is an issue and a receipt; transit is quantity only (R19)
create or replace function tests.test_stk_08_transfer_staged_and_transit_quantity_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk8@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; v_w2 uuid;
  i uuid := tests.stk_item(c, (r ->> 'user')::uuid, (r ->> 'piece')::uuid, 'T1');
  m jsonb; x uuid; v_entries bigint;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, 10, 200);
  -- transfer_out is a plain issue: costed at the average, the item value and Q fall, the average is recomputed (V / Q)
  m := tests.stk_move(c, b, w, i, null, -8, null, 'transfer_out');
  return next is((m ->> 'cost_base')::numeric, 150::numeric, 'the sending leg is costed at the average');
  return next is((m ->> 'cost_amount')::numeric, -1200::numeric, 'the sending leg: cost_amount -1200');
  return next is((select stock_value_base from public.item_costs where item_id = i), 1800::numeric, 'the value fell by the amount (3000 - 1200)');
  return next is(tests.stk_qty(c, i), 12::numeric, '... and Q by the quantity (20 - 8)');
  return next is(tests.stk_avg(i), 150::numeric, 'the average is V / Q = 1800 / 12');
  -- the transit leg: quantity only
  perform tests.stk_post(c, b, m, 'goods_in_transit');
  v_entries := (select count(*) from public.journal_entries where company_id = c);
  m := tests.stk_move(c, b, t, i, null, 8, null, 'transfer_in');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'the receiving leg into the transit warehouse has cost_amount 0');
  return next is((select stock_value_base from public.item_costs where item_id = i), 1800::numeric, '... the value is untouched');
  return next is(tests.stk_qty(c, i), 12::numeric, '... Q is untouched');
  return next is(tests.stk_avg(i), 150::numeric, '... the average is untouched');
  return next is((select last_cost_base from public.item_costs where item_id = i), 200::numeric, 'a transfer leg does not change the last purchase cost');
  return next is((select count(*) from public.journal_entries where company_id = c), v_entries, 'the engine posts no entry for it');
  -- Task 5 carry: the transit warehouse takes only transfer_in, transfer_out and write_off, and refuses a unit cost
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 999, 'transfer_in')$q$, c, b, t, i)),
                 '[{"field":"unit_cost_base","code":"transit"}]'::jsonb, 'a cost given for a transit receipt is refused (unit_cost_base/transit)');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'purchase_receipt')$q$, c, b, t, i)),
                 '[{"field":"move_type","code":"transit"}]'::jsonb, 'a purchase receipt into the transit warehouse is refused (move_type/transit)');
  return next is((select stock_value_base from public.item_costs where item_id = i), 1800::numeric, '... the value is still 1800');
  m := tests.stk_move(c, b, t, i, null, -1, null, 'transfer_out');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'an issue out of the transit warehouse has cost_amount 0 as well');
  -- the receipt: transit out (quantity only), then a plain receipt with the exact amount
  perform tests.stk_move(c, b, t, i, null, -8, null, 'transfer_out');
  m := tests.stk_move(c, b, v_w2, i, null, 8, null, 'transfer_in', null, 1200);
  perform tests.stk_post(c, b, m, 'goods_in_transit');
  return next is((m ->> 'cost_amount')::numeric, 1200::numeric, 'the receiving leg into a normal warehouse: cost_amount = p_cost_amount exactly');
  return next is((select stock_value_base from public.item_costs where item_id = i), 3000::numeric, 'the value is back to 3000');
  return next is(tests.stk_qty(c, i), 20::numeric, '... Q is 20');
  return next is(tests.stk_avg(i), 150::numeric, '... the average 150');
  return next is((select last_cost_base from public.item_costs where item_id = i), 200::numeric, '... and the last cost is still the last purchase cost');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_cost_diff'), 0, 'no cost-difference entry');
  -- the same through the staged helpers: nothing is left in transit
  x := tests.stk_send(c, b, w, t, i, 4);
  return next is(tests.stk_git_ledger(c), tests.stk_git_open(c), 'goods in transit: the account holds the open amount');
  perform tests.stk_recv(x, b, v_w2, t, 4);
  return next is(tests.stk_git_ledger(c), 0::numeric, 'received in full: goods_in_transit is exactly 0');
  return query select * from tests.stk_ties(c, 'staged transfer: ');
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
  return next is(tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'transfer_in')$q$, c, v_b2, t, i2)), null::jsonb,
                 'the transit warehouse takes a move of any branch');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'transfer_in')$q$, c, gen_random_uuid(), t, i)),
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
                 and not has_function_privilege('authenticated', 'private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamptz,numeric)', 'execute')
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
  return next is((select count(*)::int from public.stock_moves), 4, 'a cashier sees the 4 stock moves');
  return next is((select count(*)::int from public.stock_balances), 2, '... and the 2 balances');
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
  return next is((select avg_cost_base from public.item_costs where item_id = i), 140::numeric, 'the average cost is visible (140)');
  return next is((select stock_value_base from public.item_costs where item_id = i), 3500::numeric, '... and so is the stock value (25 x 140)');
  return next is((select count(*)::int from public.stock_move_costs), (select count(*)::int from public.stock_moves), 'stock_move_costs: one row per move');
  return next is((select count(*)::int from public.v_stock_moves_costed where unit_cost_base is not null), 4, 'v_stock_moves_costed shows the costs of all 4 moves');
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
                     and (coalesce(new_data, '{}'::jsonb) ?| array['avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount', 'stock_value_base', 'cost_amount']
                          or coalesce(old_data, '{}'::jsonb) ?| array['avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount', 'stock_value_base', 'cost_amount'])), 0,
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
  return next is((select numeric_precision || ',' || numeric_scale from information_schema.columns
                   where table_schema = 'public' and table_name = 'item_costs' and column_name = 'stock_value_base'), '20,2', 'the stock value is money scale');
  return next is((select numeric_precision || ',' || numeric_scale from information_schema.columns
                   where table_schema = 'public' and table_name = 'stock_move_costs' and column_name = 'cost_amount'), '20,2', 'cost_amount is money scale');
  return next is((select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'stock_moves'
                     and column_name ~ 'cost'), 0, 'stock_moves carries no cost column (costs live in stock_move_costs)');
  return next is((select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace and proname ~ '^(stock_(?!transfer_|count_|adjustment_|voucher_)|apply_stock|allocate_fefo|lock_items)'), 0,
    'the engine adds no public function');
  -- Task 1 stand-in is gone: item_upsert checks the real table
  return next ok(to_regclass('public.stock_moves') is not null, 'public.stock_moves exists (item_upsert checks it at run time)');
end $$;

-- ------------------------------------------------------------------ 21 transfers under R19: the reviewer's reproductions; the reversal contract
create or replace function tests.test_stk_21_transfers_r19_and_reversal_contract()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk21@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_w2 uuid;
  i uuid := tests.stk_item(c, u, p, 'TN1'); j uuid := tests.stk_item(c, u, p, 'TN2'); k uuid := tests.stk_item(c, u, p, 'TN3');
  q uuid := tests.stk_item(c, u, p, 'TN4'); z uuid := tests.stk_item(c, u, p, 'TN5');
  o jsonb; n jsonb; x1 uuid; x2 uuid; v_val numeric; v_bad int := 0; s int;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;

  -- (1) a transfer that CROSSES ZERO (send 5 of 2 on hand): the out leg takes the whole value and the negative part at the average
  perform tests.stk_doc(c, b, w, i, 2, 3.3333333333);
  x1 := tests.stk_send(c, b, w, t, i, 5);
  return next is((select amt_sent from tests.stk_transfers where id = x1), 16.68::numeric, 'crossing zero: the sent amount is the whole value 6.67 plus 3 x 3.335 = 16.68');
  return next is((select stock_value_base from public.item_costs where item_id = i), -10.01::numeric, '... the value is the negative part -10.01');
  return query select * from tests.stk_ties(c, 'crossing, in transit: ');
  o := tests.stk_recv(x1, b, w, t, 5);
  return next is((o ->> 'cost_amount')::numeric, 16.68::numeric, 'received in full: the receipt carries exactly the sent amount');
  return next is(tests.stk_git_ledger(c), 0::numeric, '... goods_in_transit is exactly 0');
  return next is((select stock_value_base from public.item_costs where item_id = i), (select round(tests.stk_qty(c, i) * avg_cost_base, 2) from public.item_costs where item_id = i),
                 '... the value is round(Q x average) again');
  return query select * from tests.stk_ties(c, 'crossing, received: ');

  -- (2) the SAME ITEM TWICE in one transfer, all outs before all ins: no cent is created or destroyed
  perform tests.stk_doc(c, b, w, j, 7, 1.1111111111);
  x1 := tests.stk_send(c, b, w, t, j, 3);
  x2 := tests.stk_send(c, b, w, t, j, 4);
  return next is((select amt_sent from tests.stk_transfers where id = x1) + (select amt_sent from tests.stk_transfers where id = x2), 7.78::numeric,
                 'two sends of one item empty it: the two amounts add up to the whole value 7.78');
  return next is((select amt_sent from tests.stk_transfers where id = x2), 4.45::numeric, '... the last takes the remainder (4.45)');
  return next is(tests.stk_git_ledger(c), 7.78::numeric, '... goods_in_transit holds 7.78');
  return next is((select stock_value_base from public.item_costs where item_id = j), 0::numeric, '... the item value is 0 (nothing on hand outside transit)');
  perform tests.stk_recv(x1, b, w, t, 3);
  perform tests.stk_recv(x2, b, w, t, 4);
  return next is((select stock_value_base from public.item_costs where item_id = j), 7.78::numeric, 'both received: the value is back to exactly 7.78');
  return next is(tests.stk_ledger(c) - (select sum(stock_value_base) from public.item_costs where item_id <> j and company_id = c), 7.78::numeric, '... and the ledger holds it');
  return query select * from tests.stk_ties(c, 'twice, received: ');

  -- (3) a transfer_out left UNPAIRED for 400 other moves: every invariant holds
  perform tests.stk_doc(c, b, w, k, 50, 0.0151);
  x1 := tests.stk_send(c, b, w, t, k, 1);
  for s in 1..200 loop
    perform tests.stk_doc(c, b, w, k, 1.5, 0.0151 + (s % 7) / 1000.0);
    perform tests.stk_doc(c, b, w, k, -1.25);
    if tests.stk_ledger(c) <> tests.stk_value(c) then v_bad := v_bad + 1; end if;
  end loop;
  return next is(v_bad, 0, 'an unpaired send, then 400 other moves: the ledger equalled the value after every one');
  return query select * from tests.stk_ties(c, 'unpaired, 400 moves: ');
  -- (3b) the reviewer's 400 sends of 1 at an average of 0.0151, none received
  perform tests.stk_doc(c, b, w, q, 400, 0.0151);
  for s in 1..400 loop
    perform tests.stk_send(c, b, w, t, q, 1);
  end loop;
  return next is((select stock_value_base from public.item_costs where item_id = q), 0::numeric, '400 sends of 1 out of 400: the value ends at exactly 0');
  return next is((select sum(amt_sent) from tests.stk_transfers where item_id = q), 6.04::numeric, '... and the 400 amounts add up to the 6.04 that was received');
  return query select * from tests.stk_ties(c, 'unpaired sends: ');

  -- reversal contract: a sale_return passes the original AMOUNT (p_cost_amount), or its prorated part
  perform tests.stk_doc(c, b, w, z, 3, 3.3333333333);
  v_val := (select stock_value_base from public.item_costs where item_id = z);
  o := tests.stk_doc(c, b, w, z, -3);
  return next is((o ->> 'cost_amount')::numeric, - v_val, 'a sale of everything costs round(q x A, 2), which here is the whole value (no residual)');
  n := tests.stk_doc(c, b, w, z, 1, null, null, 'sale_return', 3.33);
  n := tests.stk_doc(c, b, w, z, 1, null, null, 'sale_return', 3.33);
  n := tests.stk_doc(c, b, w, z, 1, null, null, 'sale_return', round(v_val - 6.66, 2));
  return next is((n ->> 'cost_amount')::numeric, round(v_val - 6.66, 2), 'three partial returns: the last passes the remaining amount');
  return next is((select stock_value_base from public.item_costs where item_id = z), v_val, 'the value is back to the original amount exactly');
  return query select * from tests.stk_ties(c, 'sale return: ');
  -- an issue ignores a cost it is given
  perform tests.stk_doc(c, b, w, j, 10, 5);
  v_val := tests.stk_avg(j);
  o := tests.stk_doc(c, b, w, j, -2, 99, null, 'purchase_return');
  return next is((o ->> 'cost_base')::numeric, v_val, 'an issue is costed at the average and ignores the cost passed');
end $$;

-- ------------------------------------------------------------------ 22 ZERO_COST on an issue
create or replace function tests.test_stk_22_zero_cost_on_issue()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk22@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'ZC1'); j uuid := tests.stk_item(c, u, p, 'ZC2'); k uuid := tests.stk_item(c, u, p, 'ZC3');
  m jsonb;
begin
  m := tests.stk_move(c, b, w, i, null, -1);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK,ZERO_COST', 'an issue of an item that never had a cost warns ZERO_COST (and NEGATIVE_STOCK)');
  perform tests.stk_move(c, b, w, j, null, 5, null);
  m := tests.stk_move(c, b, w, j, null, -1);
  return next is(tests.stk_codes(m), 'ZERO_COST', 'an item whose only receipts had no cost: ZERO_COST on the issue');
  perform tests.stk_move(c, b, w, k, null, 5, 0);
  m := tests.stk_move(c, b, w, k, null, -1);
  return next is(tests.stk_codes(m), '', 'an explicit 0 cost is a cost: no warning');
  perform tests.stk_move(c, b, w, k, null, 5, 7);
  m := tests.stk_move(c, b, w, k, null, -1);
  return next is(tests.stk_codes(m), '', 'an item with a cost: no warning');
end $$;

-- ------------------------------------------------------------------ 23 FEFO and the block policy
create or replace function tests.test_stk_23_fefo_block_policy()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk23@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'FB1', true); j uuid := tests.stk_item(c, u, p, 'FB2', true);
  v_today date := tests.jv_today();
  bo uuid := tests.stk_batch(c, i, 'OLD', v_today - 5); bf uuid := tests.stk_batch(c, i, 'FRESH', v_today + 60);
  jo uuid := tests.stk_batch(c, j, 'OLD2', v_today - 5); jf uuid := tests.stk_batch(c, j, 'FRESH2', v_today + 60);
  e jsonb;
begin
  perform tests.stk_move(c, b, w, i, bo, 3, 5);
  perform tests.stk_move(c, b, w, i, bf, 4, 5);
  perform tests.stk_move(c, b, w, j, jf, 4, 5);
  -- warn (the default): FEFO order, the expired batch first and flagged
  return next is((select string_agg(batch_id::text || ':' || trim_scale(base_qty)::text || ':' || expired::text, ',' order by ord) from (
                    select batch_id, base_qty, expired, row_number() over () as ord from private.allocate_fefo(c, w, i, 5, v_today)) q),
                 bo::text || ':3:true,' || bf::text || ':2:false', 'warn: FEFO order, the expired batch first and flagged');
  -- block: expired batches are skipped, the sale comes from fresh stock
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  return next is((select string_agg(batch_id::text || ':' || trim_scale(base_qty)::text || ':' || expired::text, ',') from private.allocate_fefo(c, w, i, 3, v_today)),
                 bf::text || ':3:false', 'block: 3 come from the fresh batch only');
  e := tests.inv_err(format($q$select * from private.allocate_fefo(%L, %L, %L, 5, %L::date)$q$, c, w, i, v_today));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'block: 5 asked, 4 fresh, and expired stock exists => EXPIRED_BATCH');
  return next is(e -> 'detail', jsonb_build_object('item_id', i, 'requested', 5, 'fresh', 4, 'expired', 3), '... naming the item, the quantities asked, fresh and expired');
  -- block, no expired stock on hand: a shortage goes negative on the fresh batch (D2 holds)
  return next is((select string_agg(batch_id::text || ':' || trim_scale(base_qty)::text, ',') from private.allocate_fefo(c, w, j, 6, v_today)),
                 jf::text || ':6', 'block, nothing expired in stock: the shortage goes to the fresh batch (negative, as D2 allows)');
  -- the date is validated
  return next is(tests.inv_verrs(format($q$select * from private.allocate_fefo(%L, %L, %L, 1, null)$q$, c, w, i)),
                 '[{"field":"at","code":"invalid"}]'::jsonb, 'allocate_fefo: a null date is invalid');
end $$;

-- ------------------------------------------------------------------ 24 a closed period refuses the move whose cost-difference entry cannot post
create or replace function tests.test_stk_24_closed_period()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk24@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid;
  i uuid := tests.stk_item(c, u, (r ->> 'piece')::uuid, 'CP1'); j uuid := tests.stk_item(c, u, (r ->> 'piece')::uuid, 'CP2');
  v_period uuid := (select id from public.fiscal_periods where company_id = c and start_date <= tests.jv_today() and end_date >= tests.jv_today());
  e jsonb; v_moves bigint; v_entries bigint;
begin
  perform tests.stk_doc(c, b, w, i, 10, 100);
  perform tests.stk_doc(c, b, w, i, -15);
  select count(*) into v_moves from public.stock_moves where company_id = c;
  select count(*) into v_entries from public.journal_entries where company_id = c;
  perform tests.set_claims(u);
  perform public.fiscal_period_close(c, v_period);
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 10, 130)$q$, c, b, w, i));
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a closed period: the receipt that needs a cost-difference entry is refused with PERIOD_CLOSED');
  return next is(e -> 'detail' ->> 'date', tests.jv_today()::text, '... naming the date');
  return next is((select count(*) from public.stock_moves where company_id = c), v_moves, 'no move was written');
  return next is((select count(*) from public.journal_entries where company_id = c), v_entries, 'no entry was written');
  return next is(tests.stk_qty(c, i), -5::numeric, 'the balance is unchanged');
  return next is((select stock_value_base from public.item_costs where item_id = i), -500::numeric, 'the value is unchanged (-5 x 100)');
  return next is(tests.stk_avg(i), 100::numeric, 'the average is unchanged');
  -- a move that needs no entry does not look at the period (the document's own entry carries that check)
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 4, 7)$q$, c, b, w, j));
  return next is(e, null::jsonb, 'a receipt with no cost-difference entry is not refused by the engine');
  -- reopened: the same call works
  perform tests.set_claims(u);
  perform public.fiscal_period_reopen(c, v_period, 'test');
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 10, 130)$q$, c, b, w, i));
  return next is(e, null::jsonb, 'after the period is reopened the move is accepted');
  return next is(tests.stk_qty(c, i), 5::numeric, '... balance 5');
end $$;

-- ------------------------------------------------------------------ 25 goods in transit for a long stretch, other moves of the item in between
create or replace function tests.test_stk_25_in_transit_long_stretch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk25@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_w2 uuid; i uuid := tests.stk_item(c, u, p, 'LT1'); x uuid; o jsonb;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  perform tests.stk_doc(c, b, w, i, 10, 12.345);
  x := tests.stk_send(c, b, w, t, i, 6);
  return next is((select amt_sent from tests.stk_transfers where id = x), 74.07::numeric, 'send 6 of 10 at 12.345: 74.07 goes to goods_in_transit');
  return next is(tests.stk_git_ledger(c), 74.07::numeric, '... the account holds it');
  return next is((select stock_value_base from public.item_costs where item_id = i), 49.38::numeric, '... the item value is what stays on hand (49.38)');
  return query select * from tests.stk_ties(c, 'sent: ');
  -- days pass: sales and purchases of the same item at other costs
  perform tests.stk_doc(c, b, w, i, -3);
  perform tests.stk_doc(c, b, w, i, 5, 20.17);
  perform tests.stk_doc(c, b, w, i, -2);
  perform tests.stk_doc(c, b, w, i, 3, 9.99);
  return next is(tests.stk_git_ledger(c), 74.07::numeric, 'other moves in between do not touch goods_in_transit');
  return query select * from tests.stk_ties(c, 'in between: ');
  -- partial receipt, then a sale, a second receipt
  o := tests.stk_recv(x, b, v_w2, t, 2);
  return next is((o ->> 'cost_amount')::numeric, 24.69::numeric, 'receive 2 of 6: the prorated 24.69, at the cost sent (not at today''s average)');
  return next is(tests.stk_git_ledger(c), 49.38::numeric, '... goods_in_transit holds the rest, 49.38');
  return query select * from tests.stk_ties(c, 'partial: ');
  perform tests.stk_doc(c, b, w, i, -4);
  o := tests.stk_recv(x, b, v_w2, t, 3);
  return next is((o ->> 'cost_amount')::numeric, 37.04::numeric, 'receive 3 of 6: 37.04 (74.07 x 3 / 6 rounded)');
  return next is(tests.stk_git_ledger(c), 12.34::numeric, '... goods_in_transit holds 12.34');
  return query select * from tests.stk_ties(c, 'second receipt: ');
  -- the last piece is a shortage: the write-off takes the remainder, the account returns to exactly 0
  return next is(tests.stk_short(x, b, t, 1), 12.34::numeric, 'the shortage of the last piece takes the remainder 12.34');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit is exactly 0');
  return next is((select coalesce(sum(qty), 0) from public.stock_balances where company_id = c and warehouse_id = t), 0::numeric, 'the transit warehouse is empty');
  return query select * from tests.stk_ties(c, 'shortage: ');
end $$;

-- ------------------------------------------------------------------ 26 a receipt into NEGATIVE destination stock (a transfer receipt is a plain receipt)
create or replace function tests.test_stk_26_transfer_receipt_into_negative_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk26@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_w2 uuid; i uuid := tests.stk_item(c, u, p, 'NG1'); x uuid; o jsonb;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  perform tests.stk_doc(c, b, w, i, 10, 3.3333333333);          -- 33.33, average 3.333
  x := tests.stk_send(c, b, w, t, i, 8);                         -- 26.66 to goods_in_transit, 6.67 on hand, average 3.335
  perform tests.stk_doc(c, b, w, i, -5);                         -- crosses zero: Q = -3, value -10.01
  return next is(tests.stk_qty(c, i), -3::numeric, 'the stock on hand is -3 while the goods are in transit');
  return next is((select stock_value_base from public.item_costs where item_id = i), -10.01::numeric, '... value -10.01');
  o := tests.stk_recv(x, b, v_w2, t, 8);
  return next is((o ->> 'cost_amount')::numeric, 26.66::numeric, 'the receipt carries the sent amount 26.66');
  return next is(tests.stk_qty(c, i), 5::numeric, '... Q is 5');
  return next is((select stock_value_base from public.item_costs where item_id = i), 16.66::numeric, 'the value is round(5 x 26.66 / 8, 2) = 16.66');
  return next is(tests.stk_avg(i), 3.3325::numeric, '... the average is the receipt cost 26.66 / 8');
  return next is(tests.stk_diff_lines(c, (o ->> 'move_id')::uuid), 'inventory:0.01:0.00,cogs:0.00:0.01',
                 'the balancing cost-difference entry is 0.01 (Dr inventory / Cr cogs): 16.66 - (-10.01 + 26.66)');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit is exactly 0');
  return query select * from tests.stk_ties(c, 'negative destination: ');
end $$;

-- ------------------------------------------------------------------ 27 p_cost_amount: validation and semantics
create or replace function tests.test_stk_27_cost_amount_parameter()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk27@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'CA1'); m jsonb;
begin
  perform tests.stk_doc(c, b, w, i, 4, 5);
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, 5, 'sale', null, 5)$q$, c, b, w, i)),
                 '[{"field":"cost_amount","code":"conflict"}]'::jsonb, 'p_cost_amount on an issue together with a unit cost is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, null, null, -1)$q$, c, b, w, i)),
                 '[{"field":"cost_amount","code":"invalid"}]'::jsonb, 'a negative amount is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, null, null, 1.005)$q$, c, b, w, i)),
                 '[{"field":"cost_amount","code":"invalid"}]'::jsonb, 'an amount beyond money scale (3 decimals) is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, null, null, 1000000000000000000)$q$, c, b, w, i)),
                 '[{"field":"cost_amount","code":"invalid"}]'::jsonb, 'an amount of 10^18 or more is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 5, null, null, 5)$q$, c, b, w, i)),
                 '[{"field":"cost_amount","code":"conflict"}]'::jsonb, 'p_cost_amount and p_unit_cost_base are mutually exclusive');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'transfer_in', null, 5)$q$, c, b, t, i)),
                 '[{"field":"cost_amount","code":"transit"}]'::jsonb, 'an amount for a transit-warehouse move is refused (it is quantity only)');
  return next is((select count(*)::int from public.stock_moves where company_id = c), 1, 'refused calls leave no move behind');
  m := tests.stk_doc(c, b, w, i, 3, null, null, 'transfer_in', 10.01);
  return next is((m ->> 'cost_amount')::numeric, 10.01::numeric, 'cost_amount is the amount given, exactly');
  return next is((m ->> 'cost_base')::numeric, round(10.01 / 3, 10), 'the unit cost is amount / quantity (10 decimals)');
  return next is((select stock_value_base from public.item_costs where item_id = i), 30.01::numeric, 'the value is 20.00 + 10.01');
  return next is(tests.stk_avg(i), round(30.01 / 7, 10), '... the average is V / Q');
  return next is((select last_cost_base from public.item_costs where item_id = i), 5::numeric, 'an amount-priced receipt does not change the last purchase cost');
  m := tests.stk_doc(c, b, w, i, 2, null, null, 'sale_return', 0);
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'a zero amount is allowed (cost_amount 0)');
  return next is(tests.stk_codes(m), '', '... without a ZERO_COST warning (it was given explicitly)');
  return query select * from tests.stk_ties(c, 'amount: ');
end $$;

-- ------------------------------------------------------------------ 28 the last unit out (value 0 at Q = 0), the quantity range, errors without cost figures
create or replace function tests.test_stk_28_last_unit_range_and_errors()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk28@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'BG1'); j uuid := tests.stk_item(c, u, p, 'BG2'); k uuid := tests.stk_item(c, u, p, 'BG3');
  o jsonb; e jsonb; v_a numeric; v_v numeric;
begin
  -- Task EN (O11): an issue to exactly zero costs round(Q x A, 2) like every issue, and the engine posts the rest of the value to
  -- `rounding`: here V (12345.67) is not round(Q x A, 2) (12345.66, A has 10 decimals). (It used to take the whole value.)
  perform tests.stk_doc(c, b, w, i, 300000000, null, null, 'purchase_receipt', 12345.67);
  v_a := tests.stk_avg(i);
  return next ok(round(300000000 * v_a, 2) <> 12345.67, 'precondition: round(Q x A, 2) = ' || round(300000000 * v_a, 2) || ' is not the value 12345.67');
  o := tests.stk_doc(c, b, w, i, -300000000);
  return next is((o ->> 'cost_amount')::numeric, -12345.66::numeric, 'issue to exactly 0: cost_amount is round(Q x A, 2), no longer the whole remaining value');
  return next is((o ->> 'rounding_amount')::numeric, 0.01::numeric, '... and the engine posts the 0.01 that is left to rounding');
  return next is((select stock_value_base from public.item_costs where item_id = i), 0::numeric, '... the value is 0 (Q = 0)');
  return query select * from tests.stk_ties(c, 'whole value: ');
  -- beyond the supported range (Q > 1e8) invariant 2 weakens to |V - Q x A| <= 0.005 + Q x 5e-11; invariants 1 and 3 stay exact
  perform tests.stk_doc(c, b, w, j, 10000000000, null, null, 'purchase_receipt', 1761728.37);
  select avg_cost_base, stock_value_base into v_a, v_v from public.item_costs where item_id = j;
  return next ok(abs(v_v - 10000000000 * v_a) > 0.01, 'at Q = 1e10 the gap |V - Q x A| = ' || abs(v_v - 10000000000 * v_a) || ' exceeds 0.01 (outside the supported range)');
  return next ok(abs(v_v - 10000000000 * v_a) <= 0.005 + 10000000000 * 0.00000000005, '... but stays within the documented bound 0.005 + Q x 5e-11');
  perform tests.stk_doc(c, b, w, j, -9999999999.5);
  perform tests.stk_doc(c, b, w, j, -0.5);
  return next is((select stock_value_base from public.item_costs where item_id = j), 0::numeric, 'emptied again: value exactly 0');
  return next is(tests.stk_ledger(c), tests.stk_value(c), 'invariant 1 holds exactly at any size');
  -- an amount that cannot be stored: a validation error that prints no cost figure
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, 99999999999999, 99999999999999, null, null, null)$q$, c, b, w, k));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'a receipt whose amount overflows money scale is a validation error');
  return next is(e -> 'detail', '{"errors":[{"field":"cost_amount","code":"overflow"}]}'::jsonb, '... naming the field only, no cost figure');
  return next is((select count(*)::int from public.stock_moves where item_id = k), 0, '... and nothing was written');
  -- a negative value with stock on hand never reaches the average CHECK (raw 23514 prints the row): the average is clamped at 0
  perform tests.stk_move(c, b, w, k, null, 2, 0.01);
  update public.item_costs set stock_value_base = -0.01 where item_id = k;
  o := tests.stk_move(c, b, w, k, null, 1, null, null, null, 0);
  return next is((select avg_cost_base from public.item_costs where item_id = k), 0::numeric, 'a negative value with Q > 0 gives an average of 0, not a CHECK violation');
end $$;

-- ------------------------------------------------------------------ 29 cost visibility follows role overrides (grant and revoke of inventory.cost.view)
create or replace function tests.test_stk_29_cost_view_role_overrides()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk29@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'RO1');
  u_acct uuid := tests.create_user('stk29acct@x.test'); u_cash uuid := tests.create_user('stk29cash@x.test');
begin
  perform tests.as_postgres();
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.add_member(c, u_cash, 'cashier');
  perform tests.stk_doc(c, b, w, i, 5, 10);
  perform tests.as_user(u_acct);
  return next is((select count(*)::int from public.item_costs) + (select count(*)::int from public.stock_move_costs) + (select count(*)::int from public.v_stock_moves_costed),
                 3, 'an accountant (cost.view by role) sees the cost rows');
  perform tests.as_user(u_cash);
  return next is((select count(*)::int from public.item_costs) + (select count(*)::int from public.stock_move_costs) + (select count(*)::int from public.v_stock_moves_costed),
                 0, 'a cashier sees none');
  -- the owner revokes it from the accountant and grants it to the cashier
  perform tests.set_claims(u);
  perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  perform public.role_override_set(c, 'cashier', 'inventory.cost.view', true);
  perform tests.as_user(u_acct);
  return next is((select count(*)::int from public.item_costs) + (select count(*)::int from public.stock_move_costs) + (select count(*)::int from public.v_stock_moves_costed),
                 0, 'after the revoke the accountant sees no cost row, in the tables or the view');
  perform tests.as_user(u_cash);
  return next is((select count(*)::int from public.item_costs) + (select count(*)::int from public.stock_move_costs) + (select count(*)::int from public.v_stock_moves_costed),
                 3, 'after the grant the cashier sees them');
  -- quantities are unaffected
  return next is((select count(*)::int from public.stock_balances), 1, 'quantities stay visible to both');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 30 an exact issue: opening_reversal (Task 4, R29)
create or replace function tests.test_stk_30_exact_issue()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk30@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'EX1'); j uuid := tests.stk_item(c, u, p, 'EX2'); k uuid := tests.stk_item(c, u, p, 'EX3');
  n uuid := tests.stk_item(c, u, p, 'EX4'); o jsonb; o2 jsonb; v_cnt bigint; v_snap text; m jsonb; v_a0 numeric; v_v0 numeric; v_l0 numeric; v_w2 uuid;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  -- on top of existing stock: 7.5 @ 4.1234, then an opening receipt of 3.25 for 13.37
  perform tests.stk_doc(c, b, w, i, 7.5, 4.1234);
  v_a0 := tests.stk_avg(i); v_v0 := (select stock_value_base from public.item_costs where item_id = i);
  v_l0 := (select last_cost_base from public.item_costs where item_id = i);
  o := tests.stk_doc(c, b, w, i, 3.25, null, null, 'opening', 13.37);
  return next isnt(tests.stk_avg(i), v_a0, 'the receipt changed the average');
  m := tests.stk_undo(c, b, w, i, 3.25, o);
  return next is((m ->> 'cost_amount')::numeric, -13.37::numeric, 'an exact issue returns -amount');
  return next is((select stock_value_base from public.item_costs where item_id = i), v_v0, 'the value is back to what it was');
  return next is(tests.stk_qty(c, i), 7.5::numeric, 'the quantity is back');
  return next is(tests.stk_avg(i), v_a0, 'the average is back to the prior one (10 decimals)');
  return next is((select last_cost_base from public.item_costs where item_id = i), v_l0, 'the last cost is back');
  return next is((select unit_cost_base from public.stock_move_costs where move_id = (m ->> 'move_id')::uuid), round(13.37 / 3.25, 10), 'the move cost is amount / quantity');
  return next is(tests.stk_codes(m), '', 'no warning');
  return query select * from tests.stk_ties(c, 'exact issue on top: ');

  -- N1: into EMPTY stock, a typo of 1250 for 12.50 and its undo: the item is as if never opened (average 0, no last cost)
  o := tests.stk_doc(c, b, w, k, 10, 1250, null, 'opening');
  return next is(tests.stk_avg(k), 1250::numeric, 'N1: the opening set the average');
  m := tests.stk_undo(c, b, w, k, 10, o);
  return next is((select stock_value_base from public.item_costs where item_id = k), 0::numeric, 'N1: empty stock: value 0');
  return next is(tests.stk_qty(c, k), 0::numeric, 'N1: quantity 0');
  return next is(tests.stk_avg(k), 0::numeric, 'N1: the average is 0 again, not 1250');
  return next is((select last_cost_base from public.item_costs where item_id = k), null::numeric, 'N1: no last cost again');
  m := tests.stk_move(c, b, w, k, null, 2, null, 'count_adjust');
  return next is(tests.stk_codes(m), 'ZERO_COST', 'N1: the next cost-less gain is ZERO_COST');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'N1: ... and costs nothing (not 1250 each)');
  return query select * from tests.stk_ties(c, 'exact issue to empty: ');

  -- N1: an awkward prior average (a receipt into negative stock leaves A = c = 10.004 with V = 30.01, not V / Q)
  perform tests.stk_doc(c, b, w, j, -4);
  perform tests.stk_doc(c, b, w, j, 7, 10.004);
  return next is(tests.stk_avg(j), 10.004::numeric, 'setup: the average is 10.004');
  o := tests.stk_doc(c, b, w, j, 7, 13.3333, null, 'opening');
  m := tests.stk_undo(c, b, w, j, 7, o);
  return next is(tests.stk_qty(c, j), 3::numeric, 'N1: quantity 3 again');
  return next is((select stock_value_base from public.item_costs where item_id = j), 30.01::numeric, 'N1: value 30.01 again');
  return next is(tests.stk_avg(j), 10.004::numeric, 'N1: the average is 10.004 exactly, not 30.01 / 3');
  return next is((select last_cost_base from public.item_costs where item_id = j), 10.004::numeric, 'N1: the last cost is 10.004, not 13.3333');
  return query select * from tests.stk_ties(c, 'awkward average: ');

  -- the same item in two warehouses, undone newest first: back to the state before the first
  perform tests.stk_doc(c, b, w, n, 5, 3.3333);
  v_a0 := tests.stk_avg(n); v_v0 := (select stock_value_base from public.item_costs where item_id = n);
  v_l0 := (select last_cost_base from public.item_costs where item_id = n);
  o := tests.stk_doc(c, b, w, n, 2.5, null, null, 'opening', 8.41);
  o2 := tests.stk_doc(c, b, v_w2, n, 4.125, null, null, 'opening', 17.77);
  perform tests.stk_undo(c, b, v_w2, n, 4.125, o2);
  perform tests.stk_undo(c, b, w, n, 2.5, o);
  return next is(tests.stk_avg(n), v_a0, 'two warehouses, newest first: the average is back');
  return next is((select stock_value_base from public.item_costs where item_id = n), v_v0, '... the value');
  return next is((select last_cost_base from public.item_costs where item_id = n), v_l0, '... the last cost');
  return next is(tests.stk_qty(c, n), 5::numeric, '... the quantity');
  return query select * from tests.stk_ties(c, 'two warehouses: ');

  -- refusals (m2): the exact amount belongs to opening_reversal alone
  perform tests.stk_doc(c, b, w, j, 3, 5);
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'sale', null, 5.99)$q$, c, b, w, j)),
    '[{"field":"cost_amount","code":"not_inbound"}]'::jsonb, 'a sale with an exact amount: not_inbound');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'write_off', null, 0)$q$, c, b, w, j)),
    '[{"field":"cost_amount","code":"not_inbound"}]'::jsonb, 'a write_off with amount 0: not_inbound');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'purchase_return', null, 1)$q$, c, b, w, j)),
    '[{"field":"cost_amount","code":"not_inbound"}]'::jsonb, 'a purchase_return with an exact amount: not_inbound');
  o := tests.stk_doc(c, b, w, j, 2, 3, null, 'opening');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, null, %L)$q$, c, b, w, j, o ->> 'move_id')),
    '[{"field":"cost_amount","code":"required"}]'::jsonb, 'an opening_reversal without an amount: required');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, 6)$q$, c, b, w, j)),
    '[{"field":"source_line_id","code":"invalid"}]'::jsonb, 'an opening_reversal without the move it reverses: source_line_id/invalid');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, 6, %L)$q$, c, b, w, j, gen_random_uuid())),
    '[{"field":"source_line_id","code":"not_found"}]'::jsonb, 'an unknown move: not_found');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'opening_reversal', null, 6, %L)$q$, c, b, w, j, o ->> 'move_id')),
    '[{"field":"base_qty","code":"conflict"}]'::jsonb, 'a quantity that is not the reversed move''s: base_qty/conflict (the engine owns the quantity)');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, 6, %L)$q$, c, b, w, i, o ->> 'move_id')),
    '[{"field":"source_line_id","code":"not_found"}]'::jsonb, 'a move of another item: not_found');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, 6, %L)$q$, c, b, v_w2, j, o ->> 'move_id')),
    '[{"field":"source_line_id","code":"not_found"}]'::jsonb, 'a move of another warehouse: not_found');
  m := tests.stk_doc(c, b, w, j, 1, 3, null, 'purchase_receipt');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'opening_reversal', null, 3, %L)$q$, c, b, w, j, m ->> 'move_id')),
    '[{"field":"source_line_id","code":"not_found"}]'::jsonb, 'a receipt that is not an opening move: not_found');
  -- cost refusals with a valid reference
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, 100000, %L)$q$, c, b, w, j, o ->> 'move_id')),
    '[{"field":"cost_amount","code":"conflict"}]'::jsonb, 'an amount that is not the reversed move''s: cost_amount/conflict (the engine owns the amount)');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, null, 'opening_reversal', null, 0.01, %L)$q$, c, b, w, j, o ->> 'move_id')),
    '[{"field":"cost_amount","code":"conflict"}]'::jsonb, 'a smaller amount too (it would break V = Q x A)');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -2, 2, 'opening_reversal', null, 6, %L)$q$, c, b, w, j, o ->> 'move_id')),
    '[{"field":"cost_amount","code":"conflict"}]'::jsonb, 'with p_unit_cost_base: conflict');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'transfer_out', null, 1)$q$, c, b, t, j)),
    '[{"field":"cost_amount","code":"not_inbound"}]'::jsonb, 'transfer_out with an amount: not_inbound');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'opening_reversal', null, 1)$q$, c, b, w, j)),
    '[{"field":"base_qty","code":"wrong_direction"}]'::jsonb, 'opening_reversal is an issue only');
  -- Q would go negative: the opening was followed by a sale
  o := tests.stk_doc(c, b, w, i, 3, 2, null, 'opening');
  perform tests.stk_doc(c, b, w, i, - (tests.stk_qty(c, i) - 1));
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -3, null, 'opening_reversal', null, 6, %L)$q$, c, b, w, i, o ->> 'move_id')),
    '[{"field":"cost_amount","code":"invalid"}]'::jsonb, 'Q would go negative: refused');
  -- order (m-a): of two live openings of one item only the NEWEST may be reversed; refused with nothing written
  o := tests.stk_doc(c, b, w, n, 1.5, 4, null, 'opening');
  o2 := tests.stk_doc(c, b, v_w2, n, 2.25, 3.17, null, 'opening');
  v_cnt := (select count(*) from public.stock_moves where company_id = c);
  v_snap := tests.stk_avg(n)::text || '/' || (select stock_value_base from public.item_costs where item_id = n)::text || '/' || tests.stk_qty(c, n)::text;
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1.5, null, 'opening_reversal', null, 6, %L)$q$, c, b, w, n, o ->> 'move_id')),
    '[{"field":"source_line_id","code":"not_newest"}]'::jsonb, 'the older opening reversed first: source_line_id/not_newest');
  return next is((select count(*) from public.stock_moves where company_id = c), v_cnt, '... nothing was written');
  return next is(tests.stk_avg(n)::text || '/' || (select stock_value_base from public.item_costs where item_id = n)::text || '/' || tests.stk_qty(c, n)::text, v_snap, '... and the item is unchanged');
  perform tests.stk_undo(c, b, v_w2, n, 2.25, o2);
  perform tests.stk_undo(c, b, w, n, 1.5, o);
  return next is(tests.stk_qty(c, n), 5::numeric, 'newest first works (and the older one is then the newest)');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1.5, null, 'opening_reversal', null, 6, %L)$q$, c, b, w, n, o ->> 'move_id')),
    '[{"field":"source_line_id","code":"conflict"}]'::jsonb, 'an already reversed opening: conflict');
  -- the database itself allows one reversal per opening move (partial unique index)
  return next ok((select count(*) = 1 from pg_indexes where schemaname = 'public' and tablename = 'stock_moves'
                     and indexname = 'stock_moves_reversal_line_uidx' and indexdef ~ 'UNIQUE' and indexdef ~ 'source_line_id' and indexdef ~ 'opening_reversal'),
    'a partial unique index on (company_id, source_line_id) for opening_reversal exists');
  -- a move that was reversed is not reversed twice
  o := tests.stk_doc(c, b, w, j, 4, 2, null, 'opening');
  perform tests.stk_undo(c, b, w, j, 4, o);
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -4, null, 'opening_reversal', null, 8, %L)$q$, c, b, w, j, o ->> 'move_id')),
    '[{"field":"source_line_id","code":"conflict"}]'::jsonb, 'a second reversal of the same move: conflict');
  -- m-3: that answer comes from the check under the item lock; the insert opens no subtransaction per reversal (no exception block)
  return next ok((select prosrc from pg_proc where pronamespace = 'private'::regnamespace and proname = 'apply_stock_move') !~* 'unique_violation',
    'the engine has no per-reversal exception block (the unique index stays the database guarantee)');
  return query select * from tests.stk_ties(c, 'exact issue refusals: ');
end $$;

-- ------------------------------------------------------------------ 31 Task EN (O11): value is zero at zero quantity, the fraction goes to 5515
-- Every ordinary issue costs round(q x A, 2) (the calling document's expense line), also the one that empties the stock; what is
-- left of the item's value (or missing from it) is posted by the ENGINE to `rounding` (5515) in a stock_rounding entry.
-- NOTE on the numbers: with the average re-derived after every issue (A = V / Q, decision C) V = round(Q x A, 2) holds for every
-- quantity of the supported range (|Q| < 1e8), so a residual shows only where A's 10 decimals can no longer carry V to the cent:
-- from Q = 3e8 (3e8 for 1.00: A = 0.0000000033, Q x A = 0.99). The cases below use that size; the 3-for-10.00 case is in 07/31.
create or replace function tests.test_stk_31_rounding_residual_at_zero()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk31@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'RZ1'); j uuid := tests.stk_item(c, u, p, 'RZ2'); k uuid := tests.stk_item(c, u, p, 'RZ3');
  n uuid := tests.stk_item(c, u, p, 'RZ4'); q uuid := tests.stk_item(c, u, p, 'RZ5'); z uuid := tests.stk_item(c, u, p, 'RZ6');
  y uuid := tests.stk_item(c, u, p, 'RZ7'); h uuid := tests.stk_item(c, u, p, 'RZ8');
  m jsonb; o jsonb; v_move uuid; v_entry public.journal_entries%rowtype; v_w2 uuid; x uuid; e jsonb; v_cnt bigint; v_ent bigint;
  v_period uuid := (select id from public.fiscal_periods where company_id = c and start_date <= tests.jv_today() and end_date >= tests.jv_today());
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;

  -- (a) value left over: 3e8 received for 1.00 (A = 0.0000000033), all sold
  perform tests.stk_doc(c, b, w, i, 300000000, null, null, 'purchase_receipt', 1.00);
  return next is(tests.stk_avg(i), 0.0000000033::numeric, 'setup: V = 1.00, A = 0.0000000033, so round(Q x A, 2) = 0.99 is not V');
  m := tests.stk_doc(c, b, w, i, -300000000);
  v_move := (m ->> 'move_id')::uuid;
  return next is((m ->> 'cost_amount')::numeric, -0.99::numeric, 'issue to exactly 0: cost_amount = -round(q x A, 2) (no longer the whole value)');
  return next is((m ->> 'rounding_amount')::numeric, 0.01::numeric, 'the result exposes the residual: V - round(q x A, 2) = 0.01');
  return next is(tests.stk_rnd_lines(c, v_move), 'rounding:0.01:0.00,inventory:0.00:0.01', 'residual > 0: Dr rounding / Cr inventory');
  select * into v_entry from public.journal_entries where company_id = c and source_type = 'stock_rounding' and source_id = v_move;
  return next is(v_entry.branch_id, b, 'the entry is on the branch of the move');
  return next is(v_entry.entry_date, tests.jv_today(), '... dated as the move');
  return next is(v_entry.status, 'posted', '... posted');
  return next is((select (to_jsonb(cc) ->> 'rounding_amount')::numeric from public.stock_move_costs cc where move_id = v_move), 0.01::numeric, 'the cost row records the residual');
  return next is((select journal_entry_id from public.stock_move_costs where move_id = v_move), v_entry.id, '... and links the entry');
  return next is((select cost_diff_amount from public.stock_move_costs where move_id = v_move), 0::numeric, '... a cost difference is not recorded');
  return next is((select stock_value_base from public.item_costs where item_id = i), 0::numeric, 'the value is exactly 0 at Q = 0');
  return next is(tests.stk_key_balance(c, 'cogs'), 0.99::numeric, 'the document expense line (cogs) is round(q x A, 2) = 0.99');
  return next is(tests.stk_key_balance(c, 'rounding'), 0.01::numeric, 'the rounding account holds the 0.01');
  return next is(tests.stk_ledger(c), 0::numeric, 'the inventory account is 0');
  return query select * from tests.stk_ties(c, '(a) ');

  -- (b) a negative residual: 3e8 for 2.00 (A = 0.0000000067, round(Q x A, 2) = 2.01 > V)
  perform tests.stk_doc(c, b, w, j, 300000000, null, null, 'purchase_receipt', 2.00);
  return next is(tests.stk_avg(j), 0.0000000067::numeric, 'setup: V = 2.00, A = 0.0000000067, round(Q x A, 2) = 2.01');
  m := tests.stk_doc(c, b, w, j, -300000000);
  v_move := (m ->> 'move_id')::uuid;
  return next is((m ->> 'cost_amount')::numeric, -2.01::numeric, 'negative residual: the document expense is round(q x A, 2) = 2.01');
  return next is((m ->> 'rounding_amount')::numeric, -0.01::numeric, '... the residual is -0.01');
  return next is(tests.stk_rnd_lines(c, v_move), 'inventory:0.01:0.00,rounding:0.00:0.01', 'residual < 0: Dr inventory / Cr rounding');
  return next is((select stock_value_base from public.item_costs where item_id = j), 0::numeric, 'the value is exactly 0');
  return next is(tests.stk_key_balance(c, 'rounding'), 0::numeric, 'the rounding account: +0.01 and -0.01 net to 0');
  return query select * from tests.stk_ties(c, '(b) ');

  -- (c) an issue that crosses zero: the positive part is round(Q x A, 2), the negative part round((n - Q) x A, 2)
  perform tests.stk_doc(c, b, w, k, 300000000, null, null, 'purchase_receipt', 1.00);
  m := tests.stk_doc(c, b, w, k, -400000000);
  v_move := (m ->> 'move_id')::uuid;
  return next is((m ->> 'cost_amount')::numeric, -1.32::numeric, 'crossing zero: cost_amount = -(0.99 + 0.33)');
  return next is((m ->> 'rounding_amount')::numeric, 0.01::numeric, '... the residual of the positive part is 0.01');
  return next is(tests.stk_rnd_lines(c, v_move), 'rounding:0.01:0.00,inventory:0.00:0.01', '... Dr rounding / Cr inventory');
  return next is((select stock_value_base from public.item_costs where item_id = k), -0.33::numeric, 'the value is minus the negative part (-0.33)');
  return next is(tests.stk_qty(c, k), -100000000::numeric, 'the quantity is -1e8');
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'with the NEGATIVE_STOCK warning');
  return query select * from tests.stk_ties(c, '(c) ');

  -- (d) the average is re-derived after an issue, so the next one can leave a negative residual: 3e8 for 1.00, 1e8 out, 2e8 out
  perform tests.stk_doc(c, b, w, q, 300000000, null, null, 'purchase_receipt', 1.00);
  m := tests.stk_doc(c, b, w, q, -100000000);
  return next is((m ->> 'cost_amount')::numeric, -0.33::numeric, 'an issue that leaves stock: -round(q x A, 2), as before');
  return next is((m ->> 'rounding_amount')::numeric, 0::numeric, '... and no residual');
  return next is((select journal_entry_id from public.stock_move_costs where move_id = (m ->> 'move_id')::uuid), null::uuid, '... no entry');
  return next is((select stock_value_base from public.item_costs where item_id = q), 0.67::numeric, 'value 0.67');
  m := tests.stk_doc(c, b, w, q, -200000000);
  return next is((m ->> 'cost_amount')::numeric, -0.68::numeric, 'the last 2e8 cost round(2e8 x 0.0000000034, 2) = 0.68');
  return next is((m ->> 'rounding_amount')::numeric, -0.01::numeric, '... the residual is 0.67 - 0.68 = -0.01');
  return next is((select stock_value_base from public.item_costs where item_id = q), 0::numeric, 'value 0');
  return query select * from tests.stk_ties(c, '(d) ');

  -- (e) no residual in the supported range: 3 received for 10.00, sold one by one. The brief's expectation (3.33 x 3 and 0.01 to
  -- rounding) needs the average to stay 3.3333333333 after an issue; the engine re-derives it (6.67 / 2 = 3.335), which keeps
  -- |V - Q x A| <= 0.01 for ever; the three sales cost 3.33, 3.34, 3.33 = 10.00 and nothing is left to round.
  perform tests.stk_doc(c, b, w, n, 3, 3.3333333333);
  m := tests.stk_doc(c, b, w, n, -1);
  m := tests.stk_doc(c, b, w, n, -1);
  m := tests.stk_doc(c, b, w, n, -1);
  return next is((m ->> 'cost_amount')::numeric, -3.33::numeric, 'the last of three: -3.33');
  return next is((m ->> 'rounding_amount')::numeric, 0::numeric, '... no residual (the key is present, 0)');
  return next is((select count(*)::int from public.journal_entries e join public.stock_moves sm on sm.company_id = e.company_id and sm.id = e.source_id
                   where e.company_id = c and e.source_type = 'stock_rounding' and sm.item_id = n), 0, 'no stock_rounding entry when the residual is zero');
  return next is((select count(*)::int from public.stock_move_costs where company_id = c and journal_entry_id is not null
                     and move_id in (select id from public.stock_moves where item_id = n)), 0, '... and no link on the cost rows');
  return query select * from tests.stk_ties(c, '(e) ');

  -- (f) transfer_out to zero is a plain issue on the source branch; the in-transit amount is the cost_amount
  perform tests.stk_doc(c, b, w, z, 300000000, null, null, 'purchase_receipt', 1.00);
  x := tests.stk_send(c, b, w, t, z, 300000000);
  return next is((select amt_sent from tests.stk_transfers where id = x), 0.99::numeric, 'transfer_out to zero: the amount in transit is round(q x A, 2) = 0.99');
  return next is(tests.stk_git_ledger(c), 0.99::numeric, '... goods_in_transit holds it');
  return next is((select stock_value_base from public.item_costs where item_id = z), 0::numeric, 'the source value is 0');
  return next is(tests.stk_rnd_lines(c, (select sm.id from public.stock_moves sm where sm.item_id = z and sm.move_type = 'transfer_out')),
                 'rounding:0.01:0.00,inventory:0.00:0.01', 'the engine posted the 0.01 residual of the sending leg');
  return query select * from tests.stk_ties(c, '(f) sent: ');
  m := tests.stk_recv(x, b, v_w2, t, 300000000);
  return next is((m ->> 'cost_amount')::numeric, 0.99::numeric, 'the receipt takes the 0.99');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit nets to 0');
  return query select * from tests.stk_ties(c, '(f) received: ');

  -- (g) opening_reversal keeps its exact-amount contract: no residual, value 0
  o := tests.stk_doc(c, b, w, y, 300000000, null, null, 'opening', 1.00);
  m := tests.stk_undo(c, b, w, y, 300000000, o);
  return next is((m ->> 'cost_amount')::numeric, -1.00::numeric, 'opening_reversal: the exact amount, not round(q x A, 2)');
  return next is((m ->> 'rounding_amount')::numeric, 0::numeric, '... no residual');
  return next is(tests.stk_rnd_lines(c, (m ->> 'move_id')::uuid), '', '... no stock_rounding entry');
  return next is((select stock_value_base from public.item_costs where item_id = y), 0::numeric, '... and the value is 0');
  return query select * from tests.stk_ties(c, '(g) ');

  -- (h) a closed period refuses the whole move: nothing written
  perform tests.stk_doc(c, b, w, h, 300000000, null, null, 'purchase_receipt', 1.00);
  select count(*) into v_cnt from public.stock_moves where company_id = c;
  select count(*) into v_ent from public.journal_entries where company_id = c;
  perform tests.set_claims(u);
  perform public.fiscal_period_close(c, v_period);
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, -300000000)$q$, c, b, w, h));
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a closed period: the issue that needs a rounding entry is refused with PERIOD_CLOSED');
  return next is((select count(*) from public.stock_moves where company_id = c), v_cnt, '... no move was written');
  return next is((select count(*) from public.journal_entries where company_id = c), v_ent, '... no entry was written');
  return next is(tests.stk_qty(c, h), 300000000::numeric, '... the balance is unchanged');
  return next is((select stock_value_base from public.item_costs where item_id = h), 1.00::numeric, '... and so is the value');
  perform tests.set_claims(u);
  perform public.fiscal_period_reopen(c, v_period, 'test');

  -- the rounding account is exactly the sum of the residuals, whatever happened
  return next is(tests.stk_rnd_ledger(c), tests.stk_rnd_sum(c), 'the rounding entries add up to the residuals');
  return next is(tests.stk_rnd_sum(c), 0.01::numeric, '... 0.01 (a) - 0.01 (b) + 0.01 (c) - 0.01 (d) + 0.01 (f)');
end $$;

-- ------------------------------------------------------------------ 32 Task EN (O11): the rounding entry is a restricted entry; no cost in audit
create or replace function tests.test_stk_32_rounding_entry_restricted_and_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk32@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'RC1');
  u_acct uuid := tests.create_user('stk32acct@x.test'); m jsonb; v_rounding uuid; g jsonb; go jsonb;
begin
  perform tests.as_postgres();
  perform tests.add_member(c, u_acct, 'accountant');
  perform tests.stk_doc(c, b, w, i, 300000000, null, null, 'purchase_receipt', 1.00);
  m := tests.stk_doc(c, b, w, i, -300000000);
  v_rounding := (select id from public.accounts where company_id = c and system_key = 'rounding');
  -- the owner reads the entry and the ledger of 5515
  perform tests.set_claims(u);
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_rounding'), 1, 'the owner reads the stock_rounding entry');
  go := public.report_general_ledger(c, jsonb_build_object('account_id', v_rounding));
  return next is(jsonb_array_length(go -> 'rows'), 1, 'the owner''s ledger of the rounding account lists the line');
  return next ok(not (go ? 'restricted_lines_omitted'), '... without an omission flag');
  -- an accountant holding no inventory.cost.view
  perform tests.set_claims(u);
  perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  perform tests.as_user(u_acct);
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'stock_rounding'), 0, 'without inventory.cost.view the entry is not readable');
  return next is((select count(*)::int from public.journal_lines l join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                   where l.company_id = c and e.source_type = 'stock_rounding'), 0, '... nor its lines');
  return next is((select count(*)::int from public.stock_move_costs), 0, '... nor the cost rows that carry the amount');
  g := public.report_general_ledger(c, jsonb_build_object('account_id', v_rounding));
  return next is(jsonb_array_length(g -> 'rows'), 0, 'the ledger of the rounding account omits the line');
  return next is(g -> 'restricted_lines_omitted', 'true'::jsonb, '... and says so');
  return next ok(position('0.01' in g::text) = 0, '... the amount is nowhere in the result');
  -- the audit log: no cost key on any stock row, the new key included
  perform tests.as_postgres();
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_move_costs') > 0, 'the cost rows are audited');
  return next is((select count(*)::int from audit.log
                   where company_id = c and table_name in ('stock_move_costs', 'item_costs')
                     and (coalesce(new_data, '{}'::jsonb) ?| array['rounding_amount', 'cost_amount', 'cost_diff_amount', 'stock_value_base']
                          or coalesce(old_data, '{}'::jsonb) ?| array['rounding_amount', 'cost_amount', 'cost_diff_amount', 'stock_value_base'])), 0,
    'no audit row holds rounding_amount or any other cost key');
  return next is(private.audit_strip('{"rounding_amount": 0.01, "qty": 1}'::jsonb), '{"qty": 1}'::jsonb, 'audit_strip drops rounding_amount');
  return next ok(position('rounding_amount' in (select pg_get_viewdef('public.v_stock_moves_costed'::regclass))) > 0, 'the costed view carries rounding_amount (behind the permission)');
end $$;

-- ------------------------------------------------------------------ 33 Task EN (O10): allow_negative_stock = false refuses an outbound move below zero
create or replace function tests.test_stk_33_negative_stock_setting()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk33@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i1 uuid := tests.stk_item(c, u, p, 'NG1'); i2 uuid := tests.stk_item(c, u, p, 'NG2'); i3 uuid := tests.stk_item(c, u, p, 'NG3');
  i4 uuid := tests.stk_item(c, u, p, 'NG4'); i5 uuid := tests.stk_item(c, u, p, 'NG5'); jt uuid := tests.stk_item(c, u, p, 'NG6', true);
  v_w2 uuid; m jsonb; e jsonb; o jsonb; ty text; v_cnt bigint; v_ent bigint; v_val numeric; ba uuid; bb uuid;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  -- the setting absent = allowed (today's behaviour); explicit true the same
  perform tests.stk_doc(c, b, w, i1, 5, 10);
  m := tests.stk_move(c, b, w, i1, null, -6);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'setting absent: the sale below zero is allowed with the NEGATIVE_STOCK warning');
  perform tests.stk_neg_off(c, 'true');
  perform tests.stk_doc(c, b, w, i2, 5, 10);
  m := tests.stk_move(c, b, w, i2, null, -6);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'setting true: unchanged');

  -- false: refused, with quantities only
  perform tests.stk_neg_off(c);
  perform tests.stk_doc(c, b, w, i3, 5, 10);
  select count(*) into v_cnt from public.stock_moves where company_id = c;
  select count(*) into v_ent from public.journal_entries where company_id = c;
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, -6)$q$, c, b, w, i3));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'false: a sale of 6 from 5 is refused with INSUFFICIENT_STOCK');
  return next is(e -> 'detail', jsonb_build_object('item_id', i3, 'warehouse_id', w, 'available', 5, 'requested', 6), '... the detail is item, warehouse, available and requested');
  return next is((select array_agg(k order by k collate "C") from jsonb_object_keys(e -> 'detail') k), array['available', 'item_id', 'requested', 'warehouse_id'],
                 '... quantities only: no cost key, no batch key for an item without batches');
  return next is((select count(*) from public.stock_moves where company_id = c), v_cnt, 'nothing was written (moves)');
  return next is((select count(*) from public.journal_entries where company_id = c), v_ent, '... (entries)');
  return next is(tests.stk_qty(c, i3), 5::numeric, '... the balance is unchanged');
  return next is((select stock_value_base from public.item_costs where item_id = i3), 50::numeric, '... and so is the value');
  -- exactly what is there is allowed, and takes the stock to zero
  m := tests.stk_doc(c, b, w, i3, -5);
  return next is(tests.stk_codes(m), '', 'selling exactly the balance is allowed, without a warning');
  return next is(tests.stk_qty(c, i3), 0::numeric, '... balance 0');
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1)$q$, c, b, w, i3));
  return next is(e -> 'detail', jsonb_build_object('item_id', i3, 'warehouse_id', w, 'available', 0, 'requested', 1), 'from an empty stock: available 0');
  -- every outbound document type
  foreach ty in array array['write_off', 'purchase_return', 'transfer_out', 'sale'] loop
    e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, %L)$q$, c, b, w, i3, ty));
    return next is(e ->> 'code', 'INSUFFICIENT_STOCK', ty || ' is refused as well');
  end loop;
  -- a count states what is physically there: exempt
  m := tests.stk_move(c, b, w, i3, null, -2, null, 'count_adjust');
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'count_adjust is exempt (it warns, as before)');
  return next is(tests.stk_qty(c, i3), -2::numeric, '... balance -2');
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1)$q$, c, b, w, i3));
  return next is(e -> 'detail' ->> 'available', '0', 'a negative balance: available is 0, never negative');
  -- opening_reversal is exempt: W holds 5 from the opening, 3 moved to W2, the undo takes 5 out of W (balance -3), the company total allows it
  o := tests.stk_doc(c, b, w, i4, 5, 10, null, 'opening');
  perform tests.stk_doc(c, b, w, i4, -3, null, null, 'transfer_out');
  perform tests.stk_doc(c, b, v_w2, i4, 3, null, null, 'transfer_in', 30);
  m := tests.stk_undo(c, b, w, i4, 5, o);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'opening_reversal is exempt from the check');
  return next is((select qty from public.stock_balances where item_id = i4 and warehouse_id = w), -3::numeric, '... the warehouse balance is -3');
  -- the transit warehouse is quantity only and unaffected
  m := tests.stk_move(c, b, t, i4, null, -1, null, 'transfer_out');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'a move out of the transit warehouse is not refused');
  -- the balance is kept per warehouse: 10 in W2 do not cover W
  perform tests.stk_doc(c, b, v_w2, i5, 10, 4);
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1)$q$, c, b, w, i5));
  return next is(e -> 'detail', jsonb_build_object('item_id', i5, 'warehouse_id', w, 'available', 0, 'requested', 1), 'warehouse level: 10 elsewhere do not cover this warehouse');
  m := tests.stk_doc(c, b, v_w2, i5, -10);
  return next is((m ->> 'cost_amount')::numeric, -40::numeric, '... and the warehouse that has them sells all 10');
  -- ... and per batch for a batch-tracked item
  ba := tests.stk_batch(c, jt, 'BA'); bb := tests.stk_batch(c, jt, 'BB');
  perform tests.stk_doc(c, b, w, jt, 3, 5, ba);
  perform tests.stk_doc(c, b, w, jt, 2, 5, bb);
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -4)$q$, c, b, w, jt, ba));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'batch level: 4 from a batch of 3 is refused although the warehouse holds 5');
  return next is(e -> 'detail', jsonb_build_object('item_id', jt, 'warehouse_id', w, 'batch_id', ba, 'available', 3, 'requested', 4), '... the detail names the batch');
  perform tests.stk_doc(c, b, w, jt, -3, null, ba);
  perform tests.stk_doc(c, b, w, jt, -2, null, bb);
  return next is(tests.stk_qty(c, jt), 0::numeric, 'each batch sold to its balance');
  -- back to true: allowed again
  perform tests.stk_neg_off(c, 'true');
  m := tests.stk_move(c, b, w, i3, null, -1);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'true again: the sale is allowed with the warning');
  perform tests.as_postgres();
  update public.companies set settings = settings - 'allow_negative_stock' where id = c;
  m := tests.stk_move(c, b, w, i3, null, -1);
  return next is(tests.stk_codes(m), 'NEGATIVE_STOCK', 'key removed: allowed');
end $$;

-- ------------------------------------------------------------------ 34 Task EN (O10): FEFO with the setting off and expired_batch_policy = block
-- INSUFFICIENT_STOCK wins over EXPIRED_BATCH: if the warehouse's positive stock, expired batches included, cannot cover the quantity,
-- the answer is INSUFFICIENT_STOCK; EXPIRED_BATCH is only for "the stock is there but part of it is expired".
create or replace function tests.test_stk_34_fefo_with_negative_stock_off()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk34@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  f uuid := tests.stk_item(c, u, p, 'FN1', true); g uuid := tests.stk_item(c, u, p, 'FN2', true);
  v_today date := tests.jv_today();
  bo uuid := tests.stk_batch(c, f, 'OLD', v_today - 5); bf uuid := tests.stk_batch(c, f, 'FRESH', v_today + 60);
  gf uuid := tests.stk_batch(c, g, 'GFRESH', v_today + 60);
  e jsonb;
begin
  perform tests.stk_move(c, b, w, f, bo, 3, 5);
  perform tests.stk_move(c, b, w, f, bf, 4, 5);
  perform tests.stk_move(c, b, w, g, gf, 4, 5);
  perform tests.stk_neg_off(c);
  -- warn (default policy): the stock that exists is allocated, a shortage is refused
  return next is((select count(*)::int from private.allocate_fefo(c, w, f, 7, v_today)), 2, 'warn: 7 asked, 7 on hand (expired included): allocated over two batches');
  e := tests.inv_err(format($q$select * from private.allocate_fefo(%L, %L, %L, 8, %L::date)$q$, c, w, f, v_today));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'warn: 8 asked, 7 on hand: INSUFFICIENT_STOCK (no negative shortage on the last batch)');
  return next is(e -> 'detail', jsonb_build_object('item_id', f, 'warehouse_id', w, 'available', 7, 'requested', 8), '... item, warehouse, total available and requested');
  -- block
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  return next is((select string_agg(batch_id::text || ':' || trim_scale(base_qty)::text, ',') from private.allocate_fefo(c, w, f, 3, v_today)),
                 bf::text || ':3', 'block: 3 are covered by the fresh batch');
  e := tests.inv_err(format($q$select * from private.allocate_fefo(%L, %L, %L, 5, %L::date)$q$, c, w, f, v_today));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'block: 5 asked, 4 fresh, 3 expired: the stock is there but expired => EXPIRED_BATCH');
  e := tests.inv_err(format($q$select * from private.allocate_fefo(%L, %L, %L, 8, %L::date)$q$, c, w, f, v_today));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'block: 8 asked, 7 on hand even with the expired batch: INSUFFICIENT_STOCK wins');
  return next is(e -> 'detail', jsonb_build_object('item_id', f, 'warehouse_id', w, 'available', 7, 'requested', 8), '... available counts every positive balance');
  e := tests.inv_err(format($q$select * from private.allocate_fefo(%L, %L, %L, 6, %L::date)$q$, c, w, g, v_today));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'block, nothing expired in stock: a shortage is INSUFFICIENT_STOCK (it went negative before)');
  -- the engine itself, one batch: the quantity is judged first
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -5)$q$, c, b, w, f, bo));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'engine: 5 from the expired batch of 3: INSUFFICIENT_STOCK before EXPIRED_BATCH');
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -2)$q$, c, b, w, f, bo));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'engine: 2 from the expired batch: EXPIRED_BATCH');
  -- the setting on (absent): both behaviours as they were
  update public.companies set settings = settings - 'allow_negative_stock' where id = c;
  e := tests.inv_err(format($q$select * from private.allocate_fefo(%L, %L, %L, 8, %L::date)$q$, c, w, f, v_today));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'setting absent, block: 8 asked: EXPIRED_BATCH, as before');
  return next is((select string_agg(batch_id::text || ':' || trim_scale(base_qty)::text, ',') from private.allocate_fefo(c, w, g, 6, v_today)),
                 gf::text || ':6', 'setting absent, block, nothing expired: the shortage goes negative on the fresh batch, as before');
end $$;

-- ------------------------------------------------------------------ 35 Task EN (O10): who writes the setting, and how
create or replace function tests.test_stk_35_negative_stock_setting_rpc()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk35@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  u_mgr uuid := tests.create_user('stk35mgr@x.test'); u_cash uuid := tests.create_user('stk35cash@x.test');
  r2 jsonb := tests.stk_new('stk35b@x.test'); u_other uuid := (r2 ->> 'user')::uuid;
  v jsonb; e jsonb;
begin
  perform tests.as_postgres();
  perform tests.add_member(c, u_mgr, 'branch_manager');
  perform tests.add_member(c, u_cash, 'cashier');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'settings.manage', true);
  perform tests.set_claims(u);
  perform public.company_update_settings(c, '{"print_lang":"en"}'::jsonb);
  v := public.company_update_settings(c, '{"allow_negative_stock": false}'::jsonb);
  return next is(v -> 'settings' -> 'allow_negative_stock', 'false'::jsonb, 'the owner sets allow_negative_stock = false');
  return next is(v -> 'settings' ->> 'print_lang', 'en', '... the other keys are kept');
  return next is((select settings -> 'allow_negative_stock' from public.companies where id = c), 'false'::jsonb, '... and it is persisted');
  v := public.company_update_settings(c, '{"allow_negative_stock": true}'::jsonb);
  return next is(v -> 'settings' -> 'allow_negative_stock', 'true'::jsonb, 'and back to true');
  foreach e in array array['"no"'::jsonb, '0'::jsonb, 'null'::jsonb, '[]'::jsonb, '"false"'::jsonb] loop
    return next is(tests.inv_verrs(format($q$select public.company_update_settings(%L, jsonb_build_object('allow_negative_stock', %L::jsonb))$q$, c, e::text)),
      '[{"field":"allow_negative_stock","code":"invalid"}]'::jsonb, 'only a boolean is valid: ' || e::text);
  end loop;
  return next is((select settings -> 'allow_negative_stock' from public.companies where id = c), 'true'::jsonb, 'a refused value changes nothing');
  -- the audit log has the change (the companies row is audited), made by the owner
  perform tests.as_postgres();
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'companies' and user_id = u
                    and new_data -> 'settings' ->> 'allow_negative_stock' = 'false') >= 1, 'the change is audited (companies row, the owner as user)');
  -- a non-owner who holds settings.manage by override may change other settings but not this one
  perform tests.set_claims(u_mgr);
  v := public.company_update_settings(c, '{"print_lang":"ar"}'::jsonb);
  return next is(v -> 'settings' ->> 'print_lang', 'ar', 'a manager with settings.manage changes other settings');
  return next is(tests.inv_err(format($q$select public.company_update_settings(%L, '{"allow_negative_stock": false}'::jsonb)$q$, c)),
    jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'owner')), 'but not allow_negative_stock: owner only');
  return next is(tests.inv_err(format($q$select public.company_update_settings(%L, '{"print_lang":"en","allow_negative_stock": false}'::jsonb)$q$, c)) ->> 'code',
    'INSUFFICIENT_PERMISSION', '... not even together with another key');
  return next is((select settings ->> 'print_lang' from public.companies where id = c), 'ar', '... and nothing of that call was applied');
  perform tests.set_claims(u_cash);
  return next is(tests.inv_err(format($q$select public.company_update_settings(%L, '{"allow_negative_stock": false}'::jsonb)$q$, c)),
    jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'settings.manage')), 'a cashier: settings.manage is missing');
  -- members read it like any company setting
  return next is((select settings -> 'allow_negative_stock' from public.companies where id = c), 'true'::jsonb, 'a member reads the setting through the companies row');
  perform tests.set_claims(u_other);
  return next is(tests.inv_err(format($q$select public.company_update_settings(%L, '{"allow_negative_stock": false}'::jsonb)$q$, c)) ->> 'code',
    'NOT_A_MEMBER', 'another company''s owner: NOT_A_MEMBER');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 36 Task EN (O11): a scripted run at large quantities; every step ties
-- 80 cycles of receive 3e8 (amounts 1.00 .. ~9), sell 1e8, sell 1e8 and sell the rest, with a transfer or a crossing every few cycles:
-- the books (inventory ledger = sum of values; goods in transit; rounding entries = residuals) tie after EVERY step and the
-- documents' expense lines are always round(q x A, 2).
create or replace function tests.test_stk_36_scripted_run_large_quantity()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk36@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'SL1'); v_w2 uuid; n int; m jsonb; x uuid; v_amt numeric; v_exp_bad int := 0; v_bad int := 0;
  v_nonzero int := 0; v_pos int := 0; v_neg int := 0; v_rnd_bad int := 0; v_a numeric;
begin
  perform tests.as_postgres();
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind) values (c, b, 'W2', 'مخزن 2', 'normal') returning id into v_w2;
  for n in 1..80 loop
    v_amt := round(1 + (n % 7) * 0.37 + n / 97.0, 2);
    perform tests.stk_doc(c, b, w, i, 300000000, null, null, 'purchase_receipt', v_amt);
    v_a := tests.stk_avg(i);
    m := tests.stk_doc(c, b, w, i, -100000000);
    if (m ->> 'cost_amount')::numeric <> - round(100000000 * v_a, 2) then v_exp_bad := v_exp_bad + 1; end if;
    if tests.stk_ledger(c) <> tests.stk_value(c) then v_bad := v_bad + 1; end if;
    if n % 4 = 0 then                              -- a transfer of the middle third out and back
      x := tests.stk_send(c, b, w, t, i, 100000000);
      m := tests.stk_recv(x, b, v_w2, t, 100000000);
      if tests.stk_ledger(c) <> tests.stk_value(c) or tests.stk_git_ledger(c) <> tests.stk_git_open(c) then v_bad := v_bad + 1; end if;
    else
      m := tests.stk_doc(c, b, w, i, -100000000);
    end if;
    v_a := tests.stk_avg(i);
    -- the rest of the item, from wherever it is: an issue to exactly zero, or across it
    m := tests.stk_doc(c, b, case when n % 4 = 0 then v_w2 else w end, i, case when n % 5 = 0 then - tests.stk_qty(c, i) - 1 else - tests.stk_qty(c, i) end);
    if (m ->> 'rounding_amount')::numeric <> 0 then
      v_nonzero := v_nonzero + 1;
      if (m ->> 'rounding_amount')::numeric > 0 then v_pos := v_pos + 1; else v_neg := v_neg + 1; end if;
    end if;
    if tests.stk_ledger(c) <> tests.stk_value(c) then v_bad := v_bad + 1; end if;
    if tests.stk_rnd_ledger(c) <> tests.stk_rnd_sum(c) then v_rnd_bad := v_rnd_bad + 1; end if;
    -- cover the one that went negative, so the next cycle starts from zero
    if tests.stk_qty(c, i) < 0 then
      perform tests.stk_doc(c, b, w, i, - tests.stk_qty(c, i), 1.5);
    end if;
    if tests.stk_ledger(c) <> tests.stk_value(c) then v_bad := v_bad + 1; end if;
  end loop;
  return next is(v_exp_bad, 0, 'every ordinary issue cost exactly round(q x A, 2)');
  return next is(v_bad, 0, 'the inventory ledger equalled the stock value after every step');
  return next is(v_rnd_bad, 0, 'the rounding entries equalled the residuals after every cycle');
  return next ok(v_nonzero > 10, 'the run produced ' || v_nonzero || ' residuals (' || v_pos || ' positive, ' || v_neg || ' negative)');
  return query select * from tests.stk_ties(c, 'run: ');
end $$;

-- ------------------------------------------------------------------ 37 (Task 5 carry) the transit warehouse: three move types, no unit cost
-- The transit warehouse holds goods that are in transit, quantity only. It accepts transfer_in, transfer_out and write_off (the
-- shortage of a transfer) and nothing else; a non-null p_unit_cost_base is refused (unit_cost_base/transit, like p_cost_amount
-- is refused with cost_amount/transit). Nothing is written by a refused move.
create or replace function tests.test_stk_37_transit_accepts_three_move_types_and_no_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk37@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'TR37'); v_type text; m jsonb; v_moves int;
begin
  perform tests.stk_doc(c, b, w, i, 10, 7.77);
  v_moves := (select count(*)::int from public.stock_moves where company_id = c);
  -- the inbound types other than transfer_in, and count_adjust either way
  foreach v_type in array array['purchase_receipt', 'sale_return', 'opening'] loop
    return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, %L)$q$, c, b, t, i, v_type)),
                   '[{"field":"move_type","code":"transit"}]'::jsonb, v_type || ' into the transit warehouse is refused (move_type/transit)');
  end loop;
  foreach v_type in array array['sale', 'purchase_return'] loop
    return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, %L)$q$, c, b, t, i, v_type)),
                   '[{"field":"move_type","code":"transit"}]'::jsonb, v_type || ' out of the transit warehouse is refused (move_type/transit)');
  end loop;
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'count_adjust')$q$, c, b, t, i)),
                 '[{"field":"move_type","code":"transit"}]'::jsonb, 'count_adjust into the transit warehouse is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'count_adjust')$q$, c, b, t, i)),
                 '[{"field":"move_type","code":"transit"}]'::jsonb, '... and out of it');
  -- a unit cost, zero included, on the three accepted types
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, 0, 'transfer_in')$q$, c, b, t, i)),
                 '[{"field":"unit_cost_base","code":"transit"}]'::jsonb, 'an explicit zero cost into the transit warehouse is refused as well');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, 3, 'transfer_out')$q$, c, b, t, i)),
                 '[{"field":"unit_cost_base","code":"transit"}]'::jsonb, 'a cost with a transfer_out of the transit warehouse is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, 3, 'write_off')$q$, c, b, t, i)),
                 '[{"field":"unit_cost_base","code":"transit"}]'::jsonb, 'a cost with a write_off of the transit warehouse is refused');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'transfer_in', null, 5)$q$, c, b, t, i)),
                 '[{"field":"cost_amount","code":"transit"}]'::jsonb, 'the exact amount is still refused (cost_amount/transit)');
  return next is((select count(*)::int from public.stock_moves where company_id = c), v_moves, 'the refused moves wrote nothing');
  -- the three accepted types, no cost: quantity only
  m := tests.stk_move(c, b, t, i, null, 4, null, 'transfer_in');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'transfer_in into transit: accepted, cost_amount 0');
  m := tests.stk_move(c, b, t, i, null, -3, null, 'transfer_out');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'transfer_out of transit: accepted, cost_amount 0');
  m := tests.stk_move(c, b, t, i, null, -1, null, 'write_off');
  return next is((m ->> 'cost_amount')::numeric, 0::numeric, 'write_off of transit (the shortage of a transfer): accepted, cost_amount 0');
  return next is((select stock_value_base from public.item_costs where item_id = i), 77.7::numeric, 'the item value is untouched by the transit moves');
  -- a normal warehouse still takes every type and a unit cost
  m := tests.stk_move(c, b, w, i, null, 1, 7.77, 'purchase_receipt');
  return next is((m ->> 'cost_amount')::numeric, 7.77::numeric, 'a normal warehouse still takes a purchase receipt with a cost');
end $$;

-- ------------------------------------------------------------------ T003 Task 7 round 2: write_off_reversal (an inbound type restoring a write-off at its exact amount)
create or replace function tests.test_stk_write_off_reversal_type()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.stk_new('stk40@x.test'); c uuid := (r ->> 'company')::uuid; b uuid := (r ->> 'branch')::uuid;
  w uuid := (r ->> 'wh')::uuid; t uuid := (r ->> 'transit')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  i uuid := tests.stk_item(c, u, p, 'WR40'); o jsonb; m jsonb; v_va numeric;
begin
  perform tests.stk_doc(c, b, w, i, 7, 12.3456);
  perform tests.stk_doc(c, b, w, i, 5.5, 20.1234);
  o := tests.stk_doc(c, b, w, i, -2.5, null, null, 'write_off');
  return next is((o ->> 'cost_amount')::numeric, -39.42::numeric, 'setup: a write-off of 2.5 costs 39.42');
  perform tests.stk_doc(c, b, w, i, -5);
  v_va := (select stock_value_base from public.item_costs where item_id = i);
  m := tests.stk_doc(c, b, w, i, 2.5, null, null, 'write_off_reversal', 39.42);
  return next is((m ->> 'cost_amount')::numeric, 39.42::numeric, 'write_off_reversal is an inbound type taking the exact original amount');
  return next is((select stock_value_base from public.item_costs where item_id = i), v_va + 39.42, '... the value grows by exactly that amount');
  return next is((select move_type from public.stock_moves where id = (m ->> 'move_id')::uuid), 'write_off_reversal', '... stored as write_off_reversal');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, -1, null, 'write_off_reversal')$q$, c, b, w, i)),
                 '[{"field":"base_qty","code":"wrong_direction"},{"field":"cost_amount","code":"required"}]'::jsonb, 'an outbound write_off_reversal is refused (base_qty/wrong_direction; with no amount also cost_amount/required)');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'write_off_reversal')$q$, c, b, w, i)),
                 '[{"field":"cost_amount","code":"required"}]'::jsonb, 'a write_off_reversal WITHOUT p_cost_amount is refused (cost_amount/required): the exact amount is the contract');
  return next is(tests.inv_verrs(format($q$select tests.stk_move(%L, %L, %L, %L, null, 1, null, 'write_off_reversal', null, 1.00)$q$, c, b, t, i)),
                 '[{"field":"cost_amount","code":"transit"},{"field":"move_type","code":"transit"}]'::jsonb, 'into the transit warehouse it is refused like the other non-transfer types (move_type/transit; a given amount is refused there too: cost_amount/transit)');
  return query select * from tests.stk_ties(c, 'write_off_reversal: ');
end $$;
