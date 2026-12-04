-- T003 Task 3: the stock engine (PRD 03 §8-9, TRD 02 §2, database.md §3).
-- Adds batches, stock_balances, stock_moves, stock_move_costs, item_costs, item_warehouse_settings, the view
-- v_stock_moves_costed and the private functions apply_stock_move, allocate_fefo and lock_items. No public RPC: every stock
-- document (opening stock, transfers, counts, write-offs, sales, purchases) calls the engine inside its own transaction.
-- Decisions:
--  A. Quantities are numeric(20,6) in the item's BASE unit (base_qty = qty x item_units.factor, computed by the caller).
--     Costs (average, last, per move) are numeric(30,10): the weighted average (Q x A + q x c) / (Q + q) is rounded once per
--     move to 10 decimals, so the rounding error of one step is at most 5e-11 per unit and a stock of a million units is off
--     by at most 5e-5 SDG per step, far below the 0.01 the books round to. (TRD 02 said numeric(20,6); six decimals would let
--     a cheap item with a large balance drift by cents.)
--  B. COST CONFIDENTIALITY (owner decision): cost is visible only to members holding inventory.cost.view, everywhere.
--     Row-level security cannot hide a column, and a security_invoker view cannot read a column its caller may not select, so
--     stock_moves carries NO cost column. The cost of a move lives in stock_move_costs (RLS: inventory.cost.view AND the move is
--     visible, i.e. branch scope); item_costs has the same permission policy; the view v_stock_moves_costed joins the two with
--     security_invoker = on and also tests the permission itself. A member without the permission still reads stock_moves and
--     stock_balances (quantities) and gets zero rows from the cost tables and the view. The audit trigger would copy cost
--     values into audit.log, which audit_log_list (audit.view) serves to people without inventory.cost.view, so
--     private.audit_strip now also drops the nine cost keys (same signature; it already dropped pin_hash and friends): avg_cost_base,
--     last_cost_base, unit_cost_base, cost_diff_amount, stock_value_base, cost_amount, avg_cost_before, last_cost_before and
--     (Task EN) rounding_amount.
--  C. Weighted average over the WHOLE company, and the money value that makes the books tie (rulings R17, R19). Per item the
--     engine keeps Q (the quantity in the NORMAL warehouses; the transit warehouse is not part of it), A = item_costs.avg_cost_base
--     (10 decimals) and V = item_costs.stock_value_base (the item's exact ledger value, 2 decimals, company-wide). Every move
--     returns cost_amount: the amount the calling document MUST post to the `inventory` key for that move (positive = debit, a
--     receipt; negative = credit, an issue). If every document posts exactly its cost_amount, the balance of `inventory` in the
--     posted journals equals the sum of item_costs.stock_value_base to the cent; no tolerance is involved. n = |q|, c = the cost.
--     TRANSIT (R19; Task 5 carry: the transit warehouse accepts ONLY transfer_in, transfer_out and write_off, and refuses any
--     non-null p_unit_cost_base with unit_cost_base/transit, any other type with move_type/transit): goods in transit are NOT in V and NOT in Q. A move into or out of the transit warehouse is QUANTITY ONLY:
--     cost_amount 0, V, A, Q and last cost untouched, no journal entry, and the document posts nothing to `inventory` for it
--     (the cost row keeps the current average for information). A transfer is therefore two engine pairs, in separate
--     transactions when send and receive are separate documents:
--       SEND     transfer_out (source warehouse: a plain issue, amount X) + transfer_in (transit warehouse: quantity only);
--                the document posts  Dr goods_in_transit / Cr inventory  X.
--       RECEIVE  transfer_out (transit: quantity only) + transfer_in (destination: a plain receipt priced with p_cost_amount =
--                the prorated part of X); the document posts  Dr inventory / Cr goods_in_transit  for exactly that amount. The
--                LAST receipt, or the shortage write-off (a write_off out of the transit warehouse, Dr loss / Cr
--                goods_in_transit), takes the remainder, so goods_in_transit nets to exactly 0 per transfer line.
--     This holds whenever send and receive are separate transactions, same-branch transfers included.
--       receipt, Q >= 0:  cost_amount = round(q x c, 2) (or p_cost_amount exactly); V += cost_amount; A = round(V / (Q + q), 10)
--       receipt, Q < 0:   the document still posts round(q x c, 2) (or p_cost_amount). Target value after the move: remainder
--                         r = Q + q > 0 => round(r x c, 2) and A = c; r = 0 => 0 and A unchanged; r < 0 => round(r x A, 2) and
--                         A unchanged. The engine posts the BALANCING cost-difference entry target - (V + cost_amount) through
--                         private.post_journal (source_type 'stock_cost_diff', source_id = the move, the branch of the move):
--                         Dr cogs / Cr inventory when that is negative, the reverse when positive, none at 0. It absorbs
--                         every cent of rounding accumulated while the stock was negative.
--       issue, Q > 0 and Q - n > 0:  cost_amount = -round(n x A, 2); V += cost_amount; A = round(V / (Q - n), 10)
--                         (every issue, transfer_out included: there is no special case)
--       issue, Q - n = 0: cost_amount = -round(n x A, 2) like every issue (Task EN, owner decision O11, replaces "the whole V");
--                         the residual R = V - round(n x A, 2) is posted by the ENGINE (decision G) and V becomes exactly 0; A unchanged
--       issue across zero (Q > 0, Q - n < 0): the positive part is round(Q x A, 2), the negative part round((n - Q) x A, 2),
--                         cost_amount = -(both); R = V - round(Q x A, 2) is posted by the engine; V = -(negative part); A unchanged
--       issue, Q <= 0:    cost_amount = -round(n x A, 2); V += cost_amount; A unchanged
--     Invariants: (1) the inventory ledger = sum of stock_value_base exactly (documents post cost_amount, the engine posts its own
--     cost-difference and rounding entries), in transit or not,
--     and goods_in_transit = the sum of the open in-transit amounts; (2) Q >= 0 => |V - Q x A| <= 0.01 FOR |Q| < 1e8 (the
--     supported range; beyond it the bound is 0.005 + Q x 5e-11 because A has 10 decimals, invariants 1 and 3 stay exact);
--     (3) Q = 0 => V = 0. An issue costs at A and ignores p_unit_cost_base. A receipt without a cost (null) takes the current
--     average (count gains); with no cost known it costs 0 and warns ZERO_COST, and so does an issue of an item that never had a
--     cost. A receipt priced by p_cost_amount or without a cost does not change last_cost_base.
--     p_cost_amount (inbound only, >= 0 at money scale, excluding p_unit_cost_base, refused for the transit warehouse): the
--     caller states the exact amount; cost_amount = it, c = round(p_cost_amount / q, 10) feeds the average and the negative-stock
--     targets. It is how a transfer receipt takes its share of the amount sent and how a return takes back the original amount.
--     EXACT ISSUE (Task 4, R29): the exact amount on an ISSUE belongs to ONE move type, 'opening_reversal' (issue only), the exact
--     undo of an 'opening' receipt; every other issue type refuses p_cost_amount (cost_amount/not_inbound), and opening_reversal
--     requires it (cost_amount/required, and source_line_id/invalid without the reference). The reference p_source_line_id is the
--     'opening' move being undone: same company, item, warehouse and batch (source_line_id/not_found), not reversed before
--     (source_line_id/conflict; a partial unique index makes that a database rule too). THE ENGINE OWNS THE REVERSAL (fix round 3):
--     the quantity must be the reversed move's (base_qty/conflict) and p_cost_amount its cost_amount (cost_amount/conflict), and the
--     move must be the NEWEST live opening move of the item, live = not yet reversed (source_line_id/not_newest), so no caller can
--     break (V, Q, A) by amount or by order. cost_amount = -p_cost_amount exactly, V -= it; refused with cost_amount/invalid when V
--     would go negative, Q would go negative, or Q would reach exactly 0 with V <> 0. The average and the last cost are NOT
--     recomputed: they are RESTORED to what stock_move_costs.avg_cost_before / last_cost_before recorded for the reversed move,
--     i.e. the state of the item just before that receipt. That is exact when the reversals run newest first and nothing else
--     moved the item in between, which is the caller's rule (opening_stock_undo): so after the pair, (V, Q, A, last cost) are what
--     they were before the receipt, whether or not A was V / Q. Every non-transit move records avg_cost_before and
--     last_cost_before on its cost row (cost data, stripped from audit rows with the other cost keys).
--     WRITE_OFF_REVERSAL (Task 7 round 2, owner decision O15): an INBOUND type, the exact undo of a 'write_off' made by a stock write-off
--     document. Like sale_return it is a receipt priced with p_cost_amount = the written-off line's exact original cost_amount; it
--     is refused for the transit warehouse (move_type/transit), in the wrong direction (base_qty/wrong_direction)
--     and WITHOUT p_cost_amount (cost_amount/required, fix round 1 m-1: the exact amount is the contract, never the current average). The batch may be expired:
--     inbound moves never check expiry.
--     REVERSAL CONTRACT: moves never change. A document that cancels a move makes the opposite move. An inbound reversal of an
--     issue (sale_return) passes p_cost_amount = the original issue's |cost_amount| (or its prorated part; for the last partial
--     return the remaining amount, so the parts add up exactly): the value then goes back by exactly what was posted. An
--     outbound reversal of a receipt (purchase_return, cancelling a receipt; not the opening_reversal above) is an issue at the CURRENT average: the document
--     posts the difference to the original amount to its variance account itself.
--  G. VALUE IS ZERO AT ZERO QUANTITY, THE FRACTION GOES TO 5515 (Task EN, owner decision O11). The calling document's expense line is
--     always round(q x A, 2). When an issue leaves Q = 0, or crosses zero, the engine itself posts the residual R (above) through
--     private.post_journal by account key: source_type 'stock_rounding', source_id = the move, the branch and the date of the move,
--     in the move's transaction: R > 0 (value left over) Dr rounding / Cr inventory, R < 0 (the rounded amount exceeds the value) Dr
--     inventory / Cr rounding, none at 0. stock_move_costs.rounding_amount = R and journal_entry_id link it (a move carries a cost
--     difference or a rounding entry, never both: one is for receipts, the other for issues); the result carries rounding_amount.
--     A closed period refuses the whole move (PERIOD_CLOSED). 'opening_reversal' keeps its exact amounts: no residual. Both amounts
--     are cost data (audit_strip drops rounding_amount; the entry has an inventory line, so it is a restricted entry of Task CC).
--     When it shows: the average is re-derived after every issue (A = V / (Q - n)), so V = round(Q x A, 2) holds for |Q| < 1e8 and
--     the residual is 0 there; it appears when A's 10 decimals cannot carry V to the cent (quantities of about 3e8 and more), and
--     in any state where A is not V / Q. The rule is exact in all of them.
--  H. NEGATIVE STOCK SETTING (Task EN, owner decision O10): companies.settings.allow_negative_stock (boolean; absent = true, no
--     backfill). When false, an outbound move from a normal warehouse that would make the balance of (warehouse, item[, batch])
--     negative is refused with INSUFFICIENT_STOCK {item_id, warehouse_id, batch_id?, available, requested} (quantities, never cost;
--     available = max(balance, 0)), nothing written. count_adjust (a count states what is physically there), opening_reversal and
--     the transit warehouse are exempt. The check runs under the item lock the engine already holds, before any other check of the
--     issue (so INSUFFICIENT_STOCK wins over EXPIRED_BATCH). allocate_fefo refuses a quantity the warehouse's positive stock, expired
--     batches included, cannot cover with INSUFFICIENT_STOCK {item_id, warehouse_id, available, requested}; EXPIRED_BATCH is for
--     "the stock is there but expired". The setting is written by company_update_settings (redefined below), owner only.
--     No error of the engine carries a cost figure: an amount, cost or average that cannot be stored is refused with
--     VALIDATION_FAILED {field: cost_amount, code: overflow} and the average is clamped at 0 (never a CHECK violation).
--  D. Lock order: documents lock their own header row first, then private.lock_items(items) in ascending id (select ... for
--     no key update on public.items), then the engine takes the item row itself (for no key update, re-entrant: a no-op after
--     lock_items; ruling R18, so a single-item document cannot race item_upsert), then the item_costs row (for update), the
--     balance rows, the period (for share) and the sequence row last (post_journal). FOR NO KEY UPDATE, not FOR UPDATE: a
--     document that inserted a row referencing the item first (a batch, a line) holds FOR KEY SHARE on it, which FOR UPDATE would
--     deadlock against another such document (ruling R18 follow-up I-N1); NO KEY UPDATE does not conflict with KEY SHARE, but it
--     conflicts with itself and with the FOR UPDATE that item_upsert, barcode_generate and branch_price_set take on the item
--     row, so the track_batches / base unit / kind guard of item_upsert is still serialised against the engine. No T002 RPC
--     ever waits for an item or a stock row while holding accounting locks, so no cycle exists.
--  E. Expired batches: an issue of type sale or transfer_out from a batch whose expiry_date is before the move's date (company
--     timezone) warns EXPIRED_BATCH, or is refused with EXPIRED_BATCH when companies.settings.expired_batch_policy = 'block'
--     (anything else = warn). Write-offs, count adjustments and returns are never blocked. allocate_fefo under 'block' skips
--     expired batches and allocates from fresh stock (see there).
--  F. Every table has company_id, composite foreign keys (company_id, x), indexes leading with every foreign key, RLS enabled
--     and forced, a select policy, the audit trigger and no write grant. stock_moves and stock_move_costs never change
--     (guard trigger).
-- No onboarding change and nothing to backfill: item_costs rows are created by the first move of an item, warehouses already
-- exist, expired_batch_policy defaults to warn when absent, allow_negative_stock defaults to true when absent (Task EN adds no
-- onboarding data, so there is no BACKFILL block; existing companies behave as before until the owner turns the setting off).

-- ================================================================ batches
create table public.batches (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  item_id         uuid not null,
  batch_no        text not null check (btrim(batch_no) <> '' and char_length(batch_no) <= 60),
  expiry_date     date,
  production_date date,
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  unique (company_id, id),
  unique (company_id, item_id, id),
  unique (company_id, item_id, batch_no),
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  check (production_date is null or expiry_date is null or production_date <= expiry_date)
);
-- FEFO: the batches of an item by expiry
create index batches_expiry_idx on public.batches (company_id, item_id, expiry_date);

-- ================================================================ item_costs (company-wide weighted average, protected)
create table public.item_costs (
  item_id        uuid primary key,
  company_id     uuid not null references public.companies (id) on delete restrict,
  avg_cost_base  numeric(30, 10) not null default 0 check (avg_cost_base >= 0),
  last_cost_base numeric(30, 10) check (last_cost_base is null or last_cost_base >= 0),
  stock_value_base numeric(20, 2) not null default 0,    -- the item's exact ledger value, company-wide (decision C); may be negative
  updated_at     timestamptz not null default now(),
  unique (company_id, item_id),
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict
);

-- ================================================================ item_warehouse_settings
create table public.item_warehouse_settings (
  company_id   uuid not null references public.companies (id) on delete restrict,
  item_id      uuid not null,
  warehouse_id uuid not null,
  min_stock    numeric(20, 6) not null check (min_stock >= 0),
  created_at   timestamptz not null default now(),
  created_by   uuid,
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  primary key (company_id, item_id, warehouse_id),
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict
);
create index item_warehouse_settings_warehouse_idx on public.item_warehouse_settings (company_id, warehouse_id);

-- ================================================================ stock_balances
create table public.stock_balances (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  warehouse_id uuid not null,
  item_id      uuid not null,
  batch_id     uuid,                                     -- null for an item that does not track batches
  qty          numeric(20, 6) not null default 0,        -- base unit; may be negative (D2)
  updated_at   timestamptz not null default now(),
  unique nulls not distinct (warehouse_id, item_id, batch_id),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict
);
create index stock_balances_warehouse_item_idx on public.stock_balances (company_id, warehouse_id, item_id);
create index stock_balances_item_batch_idx on public.stock_balances (company_id, item_id, batch_id);

-- ================================================================ stock_moves (no cost column: see decision B)
create table public.stock_moves (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  branch_id      uuid not null,
  warehouse_id   uuid not null,
  item_id        uuid not null,
  batch_id       uuid,
  move_date      timestamptz not null,
  qty            numeric(20, 6) not null check (qty <> 0),   -- + in, - out, base unit
  move_type      text not null check (move_type in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'transfer_out',
                                                    'transfer_in', 'count_adjust', 'opening', 'write_off', 'opening_reversal', 'write_off_reversal')),
  source_type    text not null check (source_type ~ '^[a-z][a-z_]{0,39}$'),
  source_id      uuid not null,
  source_line_id uuid,
  created_at     timestamptz not null default now(),
  created_by     uuid,
  unique (company_id, id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict
);
create index stock_moves_item_date_idx on public.stock_moves (company_id, item_id, move_date);
create index stock_moves_item_batch_idx on public.stock_moves (company_id, item_id, batch_id);
create index stock_moves_warehouse_idx on public.stock_moves (company_id, warehouse_id, item_id, move_date);
create index stock_moves_branch_idx on public.stock_moves (company_id, branch_id, move_date);
create index stock_moves_source_idx on public.stock_moves (company_id, source_type, source_id);
-- Task 4 (fix round 3, P1): an opening move is reversed at most once, and the engine asks "is this move reversed?" for every reversal:
-- a partial UNIQUE index makes the answer an index probe at any history size and the rule a database guarantee. The second index
-- serves "is there a newer live opening move of this item?" (openings only, so it stays tiny).
create unique index stock_moves_reversal_line_uidx on public.stock_moves (company_id, source_line_id) where move_type = 'opening_reversal';
create index stock_moves_opening_item_idx on public.stock_moves (company_id, item_id, created_at) where move_type = 'opening';
-- Task 4 (fix round 4, I-1): "did anything move these items after the document?" (opening_stock_undo) reads by creation order, so it
-- needs created_at in the index: with it the probe reads only the moves created after the document, never the item's history.
create index stock_moves_item_created_idx on public.stock_moves (company_id, item_id, created_at);

-- ================================================================ stock_move_costs (the cost of a move, protected)
create table public.stock_move_costs (
  move_id          uuid primary key,
  company_id       uuid not null references public.companies (id) on delete restrict,
  unit_cost_base   numeric(30, 10) not null check (unit_cost_base >= 0),
  cost_amount      numeric(20, 2) not null default 0,    -- what the document posts to inventory for this move: + Dr, - Cr
  cost_diff_amount numeric(20, 2) not null default 0,    -- the cost-difference entry's amount: + Dr cogs, - Dr inventory
  rounding_amount  numeric(20, 2) not null default 0,    -- the rounding entry's amount (Task EN): + Dr rounding / Cr inventory, - Dr inventory / Cr rounding
  avg_cost_before  numeric(30, 10),                      -- the item's average and last cost just BEFORE this move (null: transit move);
  last_cost_before numeric(30, 10),                      -- an opening_reversal restores them (R29)
  journal_entry_id uuid,
  unique (company_id, move_id),
  foreign key (company_id, move_id) references public.stock_moves (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  check ((cost_diff_amount = 0 and rounding_amount = 0) = (journal_entry_id is null)),
  check (cost_diff_amount = 0 or rounding_amount = 0)    -- a receipt has a cost difference, an issue a rounding entry
);
create index stock_move_costs_entry_idx on public.stock_move_costs (company_id, journal_entry_id);

-- ================================================================ immutability of the stock ledger
create or replace function private.stock_ledger_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  raise exception using errcode = 'P0001', message = 'STOCK_MOVE_IMMUTABLE',
    detail = jsonb_build_object('table', tg_table_name)::text;
end $$;
create trigger stock_moves_guard before update or delete on public.stock_moves
  for each row execute function private.stock_ledger_guard();
create trigger stock_move_costs_guard before update or delete on public.stock_move_costs
  for each row execute function private.stock_ledger_guard();

-- ================================================================ RLS, grants, audit
do $$
declare
  t text;
begin
  foreach t in array array['batches', 'item_costs', 'item_warehouse_settings', 'stock_balances', 'stock_moves',
                           'stock_move_costs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I '
                   'for each row execute function private.audit_trigger()', 'audit_' || t, t);
  end loop;
end $$;

-- batches and per-warehouse minimums: company-wide, like the catalog
create policy batches_select on public.batches for select to authenticated
  using ((select private.is_member(company_id)));
create policy item_warehouse_settings_select on public.item_warehouse_settings for select to authenticated
  using ((select private.is_member(company_id)));
-- quantities: the member must be able to access the warehouse's branch (the transit warehouse has none: any member)
create policy stock_balances_select on public.stock_balances for select to authenticated
  using (exists (select 1 from public.warehouses w
                  where w.company_id = stock_balances.company_id and w.id = stock_balances.warehouse_id
                    and (select private.can_access_branch(w.company_id, w.branch_id))));
create policy stock_moves_select on public.stock_moves for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)));
-- costs: the permission, plus (for a move's cost) the right to see the move
create policy item_costs_select on public.item_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view')));
create policy stock_move_costs_select on public.stock_move_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.stock_moves m
                      where m.company_id = stock_move_costs.company_id and m.id = stock_move_costs.move_id));

-- ================================================================ v_stock_moves_costed
-- security_invoker: the caller's own RLS applies to both tables; the permission is tested here as well. An inner join, so a move
-- without a cost row (none exists) would not show.
create view public.v_stock_moves_costed with (security_invoker = on) as
select m.id, m.company_id, m.branch_id, m.warehouse_id, m.item_id, m.batch_id, m.move_date, m.qty, m.move_type,
       m.source_type, m.source_id, m.source_line_id,
       c.unit_cost_base, c.cost_amount, c.cost_diff_amount, c.rounding_amount, c.journal_entry_id
  from public.stock_moves m
  join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
 where (select private.has_permission(m.company_id, 'inventory.cost.view'));
revoke all on public.v_stock_moves_costed from public, anon, authenticated;
grant select on public.v_stock_moves_costed to authenticated;

-- ================================================================ audit: no cost value reaches the audit log
create or replace function private.audit_strip(p_row jsonb)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p_row is null then null else
    coalesce((select jsonb_object_agg(e.key, e.value)
                from jsonb_each(p_row) e
               where e.key not in ('pin_hash', 'pin_failed_count', 'pin_locked_until',
                                   'avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount',
                                   'stock_value_base', 'cost_amount', 'avg_cost_before', 'last_cost_before', 'rounding_amount')
                 and e.key not like '%\_hash'), '{}'::jsonb) end;
$$;
revoke execute on function private.audit_strip(jsonb) from public, anon, authenticated;

-- ================================================================ private.lock_items
-- Locks the item rows (FOR NO KEY UPDATE: it does not conflict with the KEY SHARE that rows referencing the item take, see
-- decision D) in ascending id order. Every document that moves more than one item calls it before its first move, so two
-- documents with the items [A, B] and [B, A] queue instead of deadlocking.
create or replace function private.lock_items(p_items uuid[])
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_items is null or cardinality(p_items) = 0 then
    return;
  end if;
  perform 1 from public.items i where i.id = any (p_items) order by i.id for no key update;
end $$;


-- ================================================================ private.apply_stock_move
-- One move of one item: the move, the balance, the cost and value, and (receipt after a negative balance) the balancing
-- cost-difference entry, in the caller's transaction. The caller has authorized the user and writes the document's own journal
-- entry; it locks several items with private.lock_items first (the engine locks this item itself, re-entrantly).
-- p_base_qty > 0 is a receipt, < 0 an issue (base unit, at most 6 decimals); p_unit_cost_base is the cost of a receipt (null = the
-- current average) and is ignored for an issue (a NON-NULL one for the transit warehouse is refused: unit_cost_base/transit); p_cost_amount (appended, default null) is the exact amount of a receipt (>= 0 at money
-- scale, mutually exclusive with p_unit_cost_base, refused for a transit-warehouse move) or, for 'opening_reversal' ONLY, of the
-- issue that undoes an 'opening' receipt (then p_source_line_id = that receipt's move; see EXACT ISSUE). Arithmetic: decision C.
-- CALLER CONTRACT: the document posts EXACTLY result.cost_amount to the `inventory` account key for this move (positive = Dr
-- inventory, negative = Cr inventory) and the matching other side itself; the engine posts only the cost-difference entry (a
-- receipt after a negative balance) and the rounding entry (an issue that leaves Q = 0 or crosses zero).
-- A move into or out of the TRANSIT warehouse is quantity only: cost_amount 0, nothing to post. Transfers (R19, Task 5): SEND =
-- transfer_out of the source (issue, amount X) + transfer_in to transit, posting Dr goods_in_transit / Cr inventory X; RECEIVE =
-- transfer_out of transit + transfer_in to the destination with p_cost_amount = the prorated part of X, posting Dr inventory /
-- Cr goods_in_transit; the last receipt or the shortage write-off takes the remainder so goods_in_transit nets to exactly 0 per
-- transfer line; this holds whenever send and receive are separate transactions, same-branch transfers included.
-- Returns {move_id, cost_base, cost_amount, rounding_amount, warnings: [{code, detail}]}. cost_base, cost_amount and rounding_amount
-- (the residual the engine itself posted to `rounding`, 0 when none; decision G) are cost data: a public RPC that passes them on must
-- drop them for a caller without inventory.cost.view.
-- Errors: VALIDATION_FAILED {errors:[{field, code}]} (fields: company_id, branch_id, warehouse_id, item_id, batch_id, base_qty,
-- unit_cost_base (invalid | transit), move_type (also transit), cost_amount (invalid | conflict | not_inbound | required | transit | overflow), source_line_id (invalid | not_found |
-- conflict | not_newest: opening_reversal only), base_qty also conflict (opening_reversal), move_type, source_type, source_id, at),
-- INSUFFICIENT_STOCK {item_id, warehouse_id, batch_id?, available, requested} (allow_negative_stock = false, decision H),
-- EXPIRED_BATCH {batch_id, expiry_date}, and whatever post_journal raises (PERIOD_CLOSED ...): the whole move is then undone.
create or replace function private.apply_stock_move(
  p_company uuid, p_branch uuid, p_warehouse uuid, p_item uuid, p_batch uuid, p_base_qty numeric,
  p_unit_cost_base numeric, p_move_type text, p_source_type text, p_source_id uuid, p_source_line_id uuid, p_at timestamptz,
  p_cost_amount numeric default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_item public.items%rowtype;
  v_wh public.warehouses%rowtype;
  v_batch public.batches%rowtype;
  v_cost public.item_costs%rowtype;
  v_tz text;
  v_date date;
  v_in boolean;
  v_q numeric;       -- company quantity before the move
  v_a numeric;       -- average before
  v_val numeric;     -- stock value before
  v_c numeric;       -- cost of this move
  v_avg numeric;     -- average after
  v_val_new numeric; -- value after
  v_amt numeric;     -- cost_amount (signed)
  v_n numeric;       -- |q|
  v_neg numeric;
  v_pos numeric;         -- an issue across zero: the amount of the positive part, round(Q x A, 2)
  v_rnd numeric := 0;    -- Task EN (O11): the residual the engine posts to `rounding`: + Dr rounding / Cr inventory, - Dr inventory / Cr rounding
  v_strict boolean := false;   -- Task EN (O10): companies.settings.allow_negative_stock = false
  v_target numeric;
  v_diff numeric := 0;   -- the cost-difference entry on the inventory side: + Dr inventory, - Cr inventory
  v_entry uuid;
  v_move uuid := gen_random_uuid();
  v_bal numeric;
  v_warnings jsonb := '[]'::jsonb;
  v_policy text;
  v_cost_null boolean := p_unit_cost_base is null;
  v_transit boolean := false;   -- the move is into or out of the transit warehouse: quantity only
  v_line public.stock_moves%rowtype;              -- opening_reversal: the move being reversed
  v_line_costs public.stock_move_costs%rowtype;   -- opening_reversal: the cost row of the move being reversed
  v_restore boolean := false;   -- opening_reversal: restore the average and the last cost of before that move
begin
  -- ---------------------------------------------------------------- shape
  if p_company is null then
    v_errors := v_errors || jsonb_build_object('field', 'company_id', 'code', 'invalid');
  end if;
  if p_base_qty is null or p_base_qty = 0 or p_base_qty <> round(p_base_qty, 6) or abs(p_base_qty) >= 100000000000000 then
    v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'invalid');
  end if;
  if p_move_type is null or p_move_type not in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'transfer_out',
                                                'transfer_in', 'count_adjust', 'opening', 'write_off', 'opening_reversal', 'write_off_reversal') then
    v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'invalid');
  elsif p_base_qty is not null and p_base_qty <> 0
        and ((p_move_type in ('sale', 'purchase_return', 'transfer_out', 'write_off', 'opening_reversal') and p_base_qty > 0)
             or (p_move_type in ('purchase_receipt', 'sale_return', 'transfer_in', 'opening', 'write_off_reversal') and p_base_qty < 0)) then
    v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'wrong_direction');
  end if;
  if p_source_type is null or p_source_type !~ '^[a-z][a-z_]{0,39}$' then
    v_errors := v_errors || jsonb_build_object('field', 'source_type', 'code', 'invalid');
  end if;
  if p_source_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'source_id', 'code', 'invalid');
  end if;
  if p_at is null then
    v_errors := v_errors || jsonb_build_object('field', 'at', 'code', 'invalid');
  end if;
  if p_unit_cost_base is not null and (p_unit_cost_base < 0 or p_unit_cost_base >= 1000000000000000000) then
    v_errors := v_errors || jsonb_build_object('field', 'unit_cost_base', 'code', 'invalid');
  end if;
  if p_cost_amount is not null then
    if p_unit_cost_base is not null then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'conflict');
    elsif p_cost_amount < 0 or p_cost_amount <> round(p_cost_amount, 2) or p_cost_amount >= 1000000000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'invalid');
    elsif p_base_qty < 0 and p_move_type is distinct from 'opening_reversal' then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'not_inbound');
    end if;
  end if;
  if p_move_type = 'write_off_reversal' and p_cost_amount is null then
    -- the exact original cost is the contract (like opening_reversal): a reversal without it would be priced at the current average
    v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'required');
  end if;
  if p_move_type = 'opening_reversal' and p_base_qty < 0 then
    if p_cost_amount is null then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'required');
    end if;
    if p_source_line_id is null then
      v_errors := v_errors || jsonb_build_object('field', 'source_line_id', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the rows it refers to (all of this company)
  -- the item row is locked here (R18): what is checked below (kind, batch tracking) cannot change until this transaction ends
  select * into v_item from public.items i where i.company_id = p_company and i.id = p_item for no key update;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'item_id', 'code', 'not_found');
  elsif v_item.kind <> 'stock' then
    v_errors := v_errors || jsonb_build_object('field', 'item_id', 'code', 'not_stock');
  end if;
  select * into v_wh from public.warehouses w where w.company_id = p_company and w.id = p_warehouse;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
  else
    v_transit := v_wh.kind = 'transit';
    if v_transit and p_cost_amount is not null then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'transit');
    end if;
    -- Task 5 carry: the transit warehouse holds goods in transit, quantity only. It takes transfer_in, transfer_out and write_off (the
    -- shortage of a transfer) and nothing else, and no unit cost at all (the engine would ignore it; a caller that passes one is wrong)
    if v_transit and p_move_type in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'count_adjust', 'opening', 'opening_reversal', 'write_off_reversal') then
      v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'transit');
    end if;
    if v_transit and p_unit_cost_base is not null then
      v_errors := v_errors || jsonb_build_object('field', 'unit_cost_base', 'code', 'transit');
    end if;
  end if;
  if not exists (select 1 from public.branches b where b.company_id = p_company and b.id = p_branch) then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
  elsif v_wh.id is not null and v_wh.kind = 'normal' and v_wh.branch_id is distinct from p_branch then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'branch_mismatch');
  end if;
  if v_item.id is not null and v_item.kind = 'stock' then
    if v_item.track_batches and p_batch is null then
      v_errors := v_errors || jsonb_build_object('field', 'batch_id', 'code', 'required');
    elsif not v_item.track_batches and p_batch is not null then
      v_errors := v_errors || jsonb_build_object('field', 'batch_id', 'code', 'not_tracked');
    elsif p_batch is not null then
      select * into v_batch from public.batches b where b.company_id = p_company and b.item_id = p_item and b.id = p_batch;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'batch_id', 'code', 'not_found');
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- the reversed move (opening_reversal): an 'opening' move of this item, warehouse and batch, not reversed yet, with the move's own quantity and
  -- amount, and the newest live opening move of the item (the engine owns the reversal: R29 and fix round 3)
  if p_move_type = 'opening_reversal' then
    select m.* into v_line from public.stock_moves m
     where m.company_id = p_company and m.id = p_source_line_id and m.move_type = 'opening' and m.item_id = p_item
       and m.warehouse_id = p_warehouse and m.batch_id is not distinct from p_batch;
    if not found then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'not_found')))::text;
    end if;
    select c.* into v_line_costs from public.stock_move_costs c where c.company_id = p_company and c.move_id = v_line.id;
    if exists (select 1 from public.stock_moves m where m.company_id = p_company and m.move_type = 'opening_reversal' and m.source_line_id = v_line.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'conflict')))::text;
    end if;
    if v_line.qty <> - p_base_qty then
      v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'conflict');
    end if;
    if p_cost_amount is distinct from v_line_costs.cost_amount then
      v_errors := v_errors || jsonb_build_object('field', 'cost_amount', 'code', 'conflict');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    if exists (select 1 from public.stock_moves m2
                where m2.company_id = p_company and m2.item_id = p_item and m2.move_type = 'opening'
                  and (m2.created_at, m2.id) > (v_line.created_at, v_line.id)
                  and not exists (select 1 from public.stock_moves r
                                   where r.company_id = p_company and r.move_type = 'opening_reversal' and r.source_line_id = m2.id)) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'source_line_id', 'code', 'not_newest')))::text;
    end if;
    v_restore := true;
  end if;

  select c.timezone, coalesce(c.settings -> 'allow_negative_stock' = 'false'::jsonb, false) into v_tz, v_strict
    from public.companies c where c.id = p_company;
  v_date := (p_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
  v_in := p_base_qty > 0;
  v_n := abs(p_base_qty);

  -- ---------------------------------------------------------------- allow_negative_stock = false (Task EN, O10)
  -- Under the item lock taken above, so two sessions selling the last unit queue and the second sees the first one's balance. Quantities
  -- only in the error. A count (count_adjust), the undo of an opening and the transit warehouse are exempt. Judged before the expired
  -- batch rule: a quantity the balance cannot cover is refused as INSUFFICIENT_STOCK whatever the batch's expiry.
  if v_strict and not v_in and not v_transit and p_move_type not in ('count_adjust', 'opening_reversal') then
    select sb.qty into v_bal from public.stock_balances sb
     where sb.company_id = p_company and sb.warehouse_id = p_warehouse and sb.item_id = p_item and sb.batch_id is not distinct from p_batch;
    v_bal := coalesce(v_bal, 0);
    if v_bal - v_n < 0 then
      raise exception using errcode = 'P0001', message = 'INSUFFICIENT_STOCK',
        detail = jsonb_strip_nulls(jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch,
                                                      'available', trim_scale(greatest(v_bal, 0)), 'requested', trim_scale(v_n)))::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- expired batch (issues for sale or transfer only)
  if not v_in and not v_transit and p_move_type in ('sale', 'transfer_out') and v_batch.id is not null
     and v_batch.expiry_date is not null and v_batch.expiry_date < v_date then
    select c.settings ->> 'expired_batch_policy' into v_policy from public.companies c where c.id = p_company;
    if v_policy = 'block' then
      raise exception using errcode = 'P0001', message = 'EXPIRED_BATCH',
        detail = jsonb_build_object('batch_id', v_batch.id, 'expiry_date', v_batch.expiry_date)::text;
    end if;
    v_warnings := v_warnings || jsonb_build_object('code', 'EXPIRED_BATCH',
      'detail', jsonb_build_object('batch_id', v_batch.id, 'expiry_date', v_batch.expiry_date));
  end if;

  -- ---------------------------------------------------------------- the cost row (lock) and the company quantity
  if v_transit then
    -- quantity only (R19): no amount, and V, A, Q and the last cost are not touched; the cost row keeps the average for information
    select ic.avg_cost_base into v_c from public.item_costs ic where ic.item_id = p_item and ic.company_id = p_company;
    v_c := coalesce(v_c, 0);
    v_amt := 0;
  else
    insert into public.item_costs (company_id, item_id) values (p_company, p_item) on conflict (item_id) do nothing;
    select * into v_cost from public.item_costs ic where ic.item_id = p_item and ic.company_id = p_company for update;
    v_a := v_cost.avg_cost_base;
    v_val := v_cost.stock_value_base;
    -- Q: the normal warehouses only; the stock in transit is not part of the cost quantity
    select coalesce(sum(sb.qty), 0) into v_q
      from public.stock_balances sb
      join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
     where sb.company_id = p_company and sb.item_id = p_item and w.kind <> 'transit';

    -- -------------------------------------------------------------- cost, amount and the new average and value (decision C)
    if not v_in then
      v_c := v_a;
      if p_cost_amount is not null then
        -- an EXACT issue (undoing a receipt, Task 4): the amount is the caller's. It must leave a consistent state: the value
        -- stays >= 0, the quantity stays >= 0 and reaching exactly 0 leaves exactly 0 value; otherwise cost_amount/invalid
        v_c := round(p_cost_amount / v_n, 10);
        v_amt := p_cost_amount;
        v_val_new := v_val - v_amt;
        if v_val_new < 0 or v_q - v_n < 0 or (v_q - v_n = 0 and v_val_new <> 0) then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'cost_amount', 'code', 'invalid')))::text;
        end if;
        v_avg := coalesce(v_line_costs.avg_cost_before, v_a);   -- restored, not recomputed (R29)
      else
      if v_a = 0 and v_cost.last_cost_base is null then
        v_warnings := v_warnings || jsonb_build_object('code', 'ZERO_COST', 'detail', jsonb_build_object('item_id', p_item));
      end if;
      if v_q <= 0 then
        v_amt := round(v_n * v_a, 2);
        v_val_new := v_val - v_amt;
        v_avg := v_a;
      elsif v_q - v_n > 0 then
        v_amt := round(v_n * v_a, 2);
        v_val_new := v_val - v_amt;
        v_avg := greatest(round(v_val_new / (v_q - v_n), 10), 0);
      elsif v_q - v_n = 0 then
        -- the last unit out: the document's expense is round(n x A, 2) like any issue, the engine posts what is left of the value
        v_amt := round(v_n * v_a, 2);
        v_rnd := v_val - v_amt;
        v_val_new := 0;
        v_avg := v_a;
      else
        v_neg := round((v_n - v_q) * v_a, 2);
        v_pos := round(v_q * v_a, 2);
        v_amt := v_pos + v_neg;
        v_rnd := v_val - v_pos;
        v_val_new := - v_neg;
        v_avg := v_a;
      end if;
      end if;
      v_amt := - v_amt;
    else
      if p_cost_amount is not null then
        v_c := round(p_cost_amount / p_base_qty, 10);
        v_amt := p_cost_amount;
      else
        v_c := p_unit_cost_base;
        if v_c is null then
          v_c := v_a;
          if v_c = 0 then
            v_warnings := v_warnings || jsonb_build_object('code', 'ZERO_COST', 'detail', jsonb_build_object('item_id', p_item));
          end if;
        end if;
        v_c := round(v_c, 10);
        v_amt := round(p_base_qty * v_c, 2);
      end if;
      if v_q >= 0 then
        v_val_new := v_val + v_amt;
        v_avg := greatest(round(v_val_new / (v_q + p_base_qty), 10), 0);
      else
        if v_q + p_base_qty > 0 then
          v_target := round((v_q + p_base_qty) * v_c, 2);
          v_avg := v_c;
        elsif v_q + p_base_qty = 0 then
          v_target := 0;
          v_avg := v_a;
        else
          v_target := round((v_q + p_base_qty) * v_a, 2);
          v_avg := v_a;
        end if;
        v_diff := v_target - (v_val + v_amt);
        v_val_new := v_target;
      end if;
    end if;
    -- nothing that cannot be stored reaches a column (a raw overflow or CHECK error would print cost figures)
    if abs(v_amt) >= 1000000000000000000 or abs(v_val_new) >= 1000000000000000000 or abs(v_diff) >= 1000000000000000000
       or abs(v_rnd) >= 1000000000000000000 or abs(v_avg) >= 100000000000000000000 or abs(v_c) >= 100000000000000000000 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'cost_amount', 'code', 'overflow')))::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- balance and move
  insert into public.stock_balances as sb (company_id, warehouse_id, item_id, batch_id, qty)
  values (p_company, p_warehouse, p_item, p_batch, p_base_qty)
  on conflict (warehouse_id, item_id, batch_id)
  do update set qty = sb.qty + excluded.qty, updated_at = now()
  returning sb.qty into v_bal;

  -- an opening_reversal needs no exception block: "reversed already?" was answered above under the item lock, which every writer of
  -- a reversal holds; the partial unique index stays the database guarantee (fix round 4, m-3: no subtransaction per reversal)
  insert into public.stock_moves (id, company_id, branch_id, warehouse_id, item_id, batch_id, move_date, qty, move_type,
                                  source_type, source_id, source_line_id, created_by, created_at)
  values (v_move, p_company, p_branch, p_warehouse, p_item, p_batch, p_at, p_base_qty, p_move_type,
          p_source_type, p_source_id, p_source_line_id, auth.uid(), clock_timestamp());   -- clock time: ordered after the item lock (Task 4 undo)

  if not v_transit then
    update public.item_costs ic
       set avg_cost_base = v_avg,
           stock_value_base = v_val_new,
           last_cost_base = case when v_in and not v_cost_null then v_c
                                 when v_restore then v_line_costs.last_cost_before
                                 else ic.last_cost_base end,
           updated_at = now()
     where ic.item_id = p_item and ic.company_id = p_company;
  end if;

  -- ---------------------------------------------------------------- balancing cost-difference entry (receipt after a negative balance)
  if v_diff <> 0 then
    v_entry := private.post_journal(p_company, p_branch, v_date, 'stock_cost_diff', v_move,
      'فرق تكلفة استلام بعد رصيد سالب',
      case when v_diff < 0
           then jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'debit', - v_diff),
                                  jsonb_build_object('account_key', 'inventory', 'credit', - v_diff))
           else jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', v_diff),
                                  jsonb_build_object('account_key', 'cogs', 'credit', v_diff)) end);
  end if;

  -- ---------------------------------------------------------------- rounding entry (an issue that leaves Q = 0 or crosses zero), Task EN
  if v_rnd <> 0 then
    v_entry := private.post_journal(p_company, p_branch, v_date, 'stock_rounding', v_move,
      'فرق تقريب عند نفاد الصنف',
      case when v_rnd > 0
           then jsonb_build_array(jsonb_build_object('account_key', 'rounding', 'debit', v_rnd),
                                  jsonb_build_object('account_key', 'inventory', 'credit', v_rnd))
           else jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', - v_rnd),
                                  jsonb_build_object('account_key', 'rounding', 'credit', - v_rnd)) end);
  end if;

  insert into public.stock_move_costs (move_id, company_id, unit_cost_base, cost_amount, cost_diff_amount, rounding_amount, journal_entry_id,
                                       avg_cost_before, last_cost_before)
  values (v_move, p_company, v_c, v_amt, - v_diff, v_rnd, v_entry,
          case when v_transit then null else v_a end, case when v_transit then null else v_cost.last_cost_base end);

  if not v_in and v_bal < 0 then
    v_warnings := v_warnings || jsonb_build_object('code', 'NEGATIVE_STOCK',
      'detail', jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch, 'balance', v_bal));
  end if;

  return jsonb_build_object('move_id', v_move, 'cost_base', v_c, 'cost_amount', v_amt, 'rounding_amount', v_rnd, 'warnings', v_warnings);
end $$;

-- ================================================================ private.allocate_fefo
-- Splits an issue of p_base_qty (> 0, base unit) over the item's batches in the warehouse: the earliest expiry first (no expiry
-- last), from positive balances only. p_at is the company-local date the sale happens on (the engine judges expiry by the
-- company-timezone date of the move); expired = the batch's expiry_date is before p_at. What the stock cannot cover goes to the
-- last batch of the split (which turns negative); with no positive balance at all, to the batch that comes last in FEFO order (one
-- with a balance row in the warehouse first, else any batch of the item); an item with no batch at all => VALIDATION_FAILED
-- batch/no_batch. An item that does not track batches gives one row without a batch. Reads only.
-- Policy 'warn' (default): expired batches take part in FEFO order (first, as they expire first) and are flagged.
-- Policy 'block' (companies.settings.expired_batch_policy): expired batches are SKIPPED and the issue is allocated from fresh
-- stock only. If the fresh stock does not cover p_base_qty AND expired stock with a positive balance exists in the warehouse
-- (so covering the rest would need it) => EXPIRED_BATCH {item_id, requested, fresh, expired}; if there is no such expired
-- stock, the shortage goes negative to the last fresh batch (D2: a sale is not refused for lack of stock).
-- allow_negative_stock = false (Task EN, decision H): D2 is switched off. What the warehouse's positive stock cannot cover, expired
-- batches included, is refused with INSUFFICIENT_STOCK {item_id, warehouse_id, available, requested} (available = that positive stock)
-- instead of going negative on the last batch, and it is judged BEFORE the expired-batch rule: EXPIRED_BATCH is raised only when
-- the stock is there (available >= requested) and the fresh part alone does not cover it. The transit warehouse is exempt.
create or replace function private.allocate_fefo(
  p_company uuid, p_warehouse uuid, p_item uuid, p_base_qty numeric, p_at date)
returns table (batch_id uuid, base_qty numeric, expired boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_item public.items%rowtype;
  v_wh public.warehouses%rowtype;
  v_strict boolean := false;
  v_avail numeric;
  v_block boolean;
  v_ids uuid[] := '{}';
  v_qty numeric[] := '{}';
  v_exp boolean[] := '{}';
  v_left numeric;
  v_take numeric;
  v_last uuid;
  v_last_exp date;
  v_exp_pos numeric := 0;
  v_is_exp boolean;
  r record;
begin
  if p_base_qty is null or p_base_qty <= 0 or p_base_qty <> round(p_base_qty, 6) or p_base_qty >= 100000000000000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'base_qty', 'code', 'invalid')))::text;
  end if;
  if p_at is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'at', 'code', 'invalid')))::text;
  end if;
  select * into v_item from public.items i where i.company_id = p_company and i.id = p_item;
  if not found or v_item.kind <> 'stock' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'item_id', 'code', 'not_found')))::text;
  end if;
  select * into v_wh from public.warehouses w where w.company_id = p_company and w.id = p_warehouse;
  if not found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'not_found')))::text;
  end if;

  if not v_item.track_batches then
    return query select null::uuid, p_base_qty, false;
    return;
  end if;

  select coalesce((c.settings ->> 'expired_batch_policy') = 'block', false),
         coalesce(c.settings -> 'allow_negative_stock' = 'false'::jsonb, false) and v_wh.kind <> 'transit'
    into v_block, v_strict
    from public.companies c where c.id = p_company;

  v_left := p_base_qty;
  for r in
    select b.id, b.expiry_date, sb.qty
      from public.batches b
      join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
                                   and sb.warehouse_id = p_warehouse
     where b.company_id = p_company and b.item_id = p_item and sb.qty > 0
     order by b.expiry_date asc nulls last, b.created_at, b.id
  loop
    v_is_exp := r.expiry_date is not null and r.expiry_date < p_at;
    if v_block and v_is_exp then
      v_exp_pos := v_exp_pos + r.qty;
      continue;
    end if;
    v_take := least(v_left, r.qty);
    v_ids := v_ids || r.id;
    v_qty := v_qty || v_take;
    v_exp := v_exp || v_is_exp;
    v_last := r.id;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;

  if v_left > 0 then
    if v_strict then
      select coalesce(sum(sb.qty), 0) into v_avail from public.stock_balances sb
       where sb.company_id = p_company and sb.item_id = p_item and sb.warehouse_id = p_warehouse and sb.qty > 0;
      if v_avail < p_base_qty then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_STOCK',
          detail = jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse,
                                      'available', trim_scale(v_avail), 'requested', trim_scale(p_base_qty))::text;
      end if;
    end if;
    if v_block and v_exp_pos > 0 then
      raise exception using errcode = 'P0001', message = 'EXPIRED_BATCH',
        detail = jsonb_build_object('item_id', p_item, 'requested', p_base_qty, 'fresh', p_base_qty - v_left,
                                    'expired', v_exp_pos)::text;
    end if;
    if v_last is null then
      select b.id, b.expiry_date into v_last, v_last_exp
        from public.batches b
       where b.company_id = p_company and b.item_id = p_item
       order by (v_block and b.expiry_date is not null and b.expiry_date < p_at) asc,
                exists (select 1 from public.stock_balances sb
                         where sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
                           and sb.warehouse_id = p_warehouse) desc,
                b.expiry_date desc nulls first, b.created_at desc, b.id desc
       limit 1;
      if v_last is null then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'batch', 'code', 'no_batch')))::text;
      end if;
      v_ids := array[v_last];
      v_qty := array[v_left];
      v_exp := array[v_last_exp is not null and v_last_exp < p_at];
    else
      v_qty[cardinality(v_qty)] := v_qty[cardinality(v_qty)] + v_left;
    end if;
  end if;

  return query select x.b, x.q, x.e from unnest(v_ids, v_qty, v_exp) with ordinality as x(b, q, e, n) order by x.n;
end $$;

-- ================================================================ company_update_settings (Task EN, O10)
-- Same signature and grants (create or replace keeps them), same keys and checks as 20261126100921, plus ONE key:
-- allow_negative_stock (boolean), writable by the owner only (INSUFFICIENT_PERMISSION {permission:'owner'}). The write is audited by the
-- companies row's audit trigger like every other setting. A member reads it with the rest of companies.settings (RLS unchanged).
create or replace function public.company_update_settings(p_company_id uuid, p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_clean jsonb := '{}'::jsonb;
  v_key text;
  v_val jsonb;
  v_ok boolean;
  v_modules constant text[] := array['accounting', 'inventory', 'sales', 'pos', 'purchases', 'hr', 'reports'];
  v_result jsonb;
  v_member uuid;
begin
  v_member := private.authorize(p_company_id, 'settings.manage');

  if p_settings is null or jsonb_typeof(p_settings) <> 'object' or p_settings = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'settings', 'code', 'invalid')))::text;
  end if;

  -- allow_negative_stock changes what every stock document may do: the owner only (settings.manage alone is not enough)
  if p_settings ? 'allow_negative_stock'
     and not exists (select 1 from public.company_members m where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  for v_key, v_val in select e.key, e.value from jsonb_each(p_settings) e loop
    if v_key = 'hidden_modules' then
      if jsonb_typeof(v_val) = 'array'
         and not exists (select 1 from jsonb_array_elements(v_val) x
                          where jsonb_typeof(x) <> 'string' or (x #>> '{}') <> all (v_modules)) then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'price_rounding_step' then
      v_ok := case when jsonb_typeof(v_val) = 'number'
                   then (v_val #>> '{}')::numeric between 0 and 1000000 else false end;
      if v_ok then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'invoice_footer' then
      if jsonb_typeof(v_val) = 'string' and char_length(v_val #>> '{}') <= 500 then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'print_lang' then
      if jsonb_typeof(v_val) = 'string' and (v_val #>> '{}') in ('ar', 'en') then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'allow_negative_stock' then
      if jsonb_typeof(v_val) = 'boolean' then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    elsif v_key = 'logo_path' then
      if jsonb_typeof(v_val) = 'string'
         and left(v_val #>> '{}', char_length(p_company_id::text) + 1) = p_company_id::text || '/'
         and char_length(v_val #>> '{}') <= 300
         and position('..' in (v_val #>> '{}')) = 0 then
        v_clean := v_clean || jsonb_build_object(v_key, v_val);
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  update public.companies c
     set settings = c.settings || v_clean,
         logo_path = case when v_clean ? 'logo_path' then v_clean ->> 'logo_path' else c.logo_path end,
         updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id
  returning c.settings into v_result;

  return jsonb_build_object('settings', v_result);
end $$;

revoke execute on function private.stock_ledger_guard(), private.lock_items(uuid[]),
  private.apply_stock_move(uuid, uuid, uuid, uuid, uuid, numeric, numeric, text, text, uuid, uuid, timestamptz, numeric),
  private.allocate_fefo(uuid, uuid, uuid, numeric, date) from public, anon, authenticated;
