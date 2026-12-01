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
--     private.audit_strip now also drops the four cost keys (same signature; it already dropped pin_hash and friends).
--  C. Weighted average over the WHOLE company (every warehouse, the transit one included). Q = quantity of the item in all
--     balances before the move, A = item_costs.avg_cost_base, q = the move's quantity, c = its cost.
--       receipt, Q >= 0:  A' = (Q x A + q x c) / (Q + q)            (Q = 0 gives c)
--       receipt, Q < 0:   cover = min(q, -Q) units were issued earlier at A and are now known to cost c: the engine posts a cost
--                         difference (c - A) x cover, rounded to 2 decimals, through private.post_journal (source_type
--                         'stock_cost_diff', source_id = the move) on the branch of the move: Dr cogs / Cr inventory when c > A,
--                         the reverse when c < A; no entry when the rounded amount is 0. Only q - cover enters the average:
--                         if q > -Q then A' = c, otherwise A' = A (the units still missing keep their old cost).
--       issue:            costed at A, A unchanged; the balance may go negative (warning NEGATIVE_STOCK).
--     The receipt document posts Dr inventory (q x c) itself; with the cost-difference entry the account inventory always
--     equals the sum of qty x average cost (database.md §9.3), also after a negative balance.
--     A receipt without a cost (null) takes the current average (transfers, count gains); with no cost row it costs 0 and the
--     result carries ZERO_COST. A cost-less receipt does not change last_cost_base.
--  D. Lock order: documents lock their own header row first, then private.lock_items(items) in ascending id (select ... for
--     update on public.items), then the engine takes the item_costs row (for update), the balance rows, and post_journal takes the
--     period (for share), and the sequence row last. No T002 RPC ever waits for an item or a stock row while holding
--     accounting locks, so no cycle exists.
--  E. Expired batches: an issue of type sale or transfer_out from a batch whose expiry_date is before the move's date (company
--     timezone) warns EXPIRED_BATCH, or is refused with EXPIRED_BATCH when companies.settings.expired_batch_policy = 'block'
--     (anything else = warn). Write-offs, count adjustments and returns are never blocked.
--  F. Every table has company_id, composite foreign keys (company_id, x), indexes leading with every foreign key, RLS enabled
--     and forced, a select policy, the audit trigger and no write grant. stock_moves and stock_move_costs never change
--     (guard trigger).
-- No onboarding change and nothing to backfill: item_costs rows are created by the first move of an item, warehouses already
-- exist, expired_batch_policy defaults to warn when absent.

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
                                                    'transfer_in', 'count_adjust', 'opening', 'write_off')),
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

-- ================================================================ stock_move_costs (the cost of a move, protected)
create table public.stock_move_costs (
  move_id          uuid primary key,
  company_id       uuid not null references public.companies (id) on delete restrict,
  unit_cost_base   numeric(30, 10) not null check (unit_cost_base >= 0),
  cost_diff_amount numeric(20, 2) not null default 0,    -- the cost-difference entry's amount: + Dr cogs, - Dr inventory
  journal_entry_id uuid,
  unique (company_id, move_id),
  foreign key (company_id, move_id) references public.stock_moves (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  check ((cost_diff_amount = 0) = (journal_entry_id is null))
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
                    and private.can_access_branch(w.company_id, w.branch_id)));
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
       c.unit_cost_base, c.cost_diff_amount, c.journal_entry_id
  from public.stock_moves m
  join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
 where private.has_permission(m.company_id, 'inventory.cost.view');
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
                                   'avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount')
                 and e.key not like '%\_hash'), '{}'::jsonb) end;
$$;
revoke execute on function private.audit_strip(jsonb) from public, anon, authenticated;

-- ================================================================ private.lock_items
-- Locks the item rows in ascending id order. Every document that moves more than one item calls it before its first move, so two
-- documents with the items [A, B] and [B, A] queue instead of deadlocking.
create or replace function private.lock_items(p_items uuid[])
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if p_items is null or cardinality(p_items) = 0 then
    return;
  end if;
  perform 1 from public.items i where i.id = any (p_items) order by i.id for update;
end $$;

-- ================================================================ private.apply_stock_move
-- One move of one item: the move, the balance, the cost, and (receipt after a negative balance) the cost-difference entry, in the
-- caller's transaction. The caller has authorized the user, locked the items (private.lock_items) and writes the document's
-- own journal entry. p_base_qty > 0 is a receipt, < 0 an issue (base unit, at most 6 decimals); p_unit_cost_base is the cost of
-- a receipt (null = the current average) and is ignored for an issue. Returns {move_id, cost_base, warnings: [{code, detail}]}.
-- Errors: VALIDATION_FAILED {errors:[{field, code}]} (fields: company_id, branch_id, warehouse_id, item_id, batch_id, base_qty,
-- unit_cost_base, move_type, source_type, source_id, at), EXPIRED_BATCH {batch_id, expiry_date}, and whatever post_journal raises.
create or replace function private.apply_stock_move(
  p_company uuid, p_branch uuid, p_warehouse uuid, p_item uuid, p_batch uuid, p_base_qty numeric,
  p_unit_cost_base numeric, p_move_type text, p_source_type text, p_source_id uuid, p_source_line_id uuid, p_at timestamptz)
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
  v_q numeric;
  v_a numeric;
  v_c numeric;
  v_avg numeric;
  v_cover numeric;
  v_diff numeric := 0;
  v_entry uuid;
  v_new boolean;
  v_rows int;
  v_move uuid := gen_random_uuid();
  v_bal numeric;
  v_warnings jsonb := '[]'::jsonb;
  v_policy text;
  v_cost_null boolean := p_unit_cost_base is null;
begin
  -- ---------------------------------------------------------------- shape
  if p_company is null then
    v_errors := v_errors || jsonb_build_object('field', 'company_id', 'code', 'invalid');
  end if;
  if p_base_qty is null or p_base_qty = 0 or p_base_qty <> round(p_base_qty, 6) or abs(p_base_qty) >= 100000000000000 then
    v_errors := v_errors || jsonb_build_object('field', 'base_qty', 'code', 'invalid');
  end if;
  if p_move_type is null or p_move_type not in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'transfer_out',
                                                'transfer_in', 'count_adjust', 'opening', 'write_off') then
    v_errors := v_errors || jsonb_build_object('field', 'move_type', 'code', 'invalid');
  elsif p_base_qty is not null and p_base_qty <> 0
        and ((p_move_type in ('sale', 'purchase_return', 'transfer_out', 'write_off') and p_base_qty > 0)
             or (p_move_type in ('purchase_receipt', 'sale_return', 'transfer_in', 'opening') and p_base_qty < 0)) then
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
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the rows it refers to (all of this company)
  select * into v_item from public.items i where i.company_id = p_company and i.id = p_item;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'item_id', 'code', 'not_found');
  elsif v_item.kind <> 'stock' then
    v_errors := v_errors || jsonb_build_object('field', 'item_id', 'code', 'not_stock');
  end if;
  select * into v_wh from public.warehouses w where w.company_id = p_company and w.id = p_warehouse;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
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

  select c.timezone into v_tz from public.companies c where c.id = p_company;
  v_date := (p_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
  v_in := p_base_qty > 0;

  -- ---------------------------------------------------------------- expired batch (issues for sale or transfer only)
  if not v_in and p_move_type in ('sale', 'transfer_out') and v_batch.id is not null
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
  insert into public.item_costs (company_id, item_id) values (p_company, p_item) on conflict (item_id) do nothing;
  get diagnostics v_rows = row_count;
  v_new := v_rows = 1;
  select * into v_cost from public.item_costs ic where ic.item_id = p_item and ic.company_id = p_company for update;
  v_a := v_cost.avg_cost_base;
  select coalesce(sum(sb.qty), 0) into v_q from public.stock_balances sb where sb.company_id = p_company and sb.item_id = p_item;

  -- ---------------------------------------------------------------- the cost of this move and the new average
  if not v_in then
    v_c := v_a;
    v_avg := v_a;
  else
    v_c := p_unit_cost_base;
    if v_c is null then
      v_c := v_a;
      if v_c = 0 then
        v_warnings := v_warnings || jsonb_build_object('code', 'ZERO_COST', 'detail', jsonb_build_object('item_id', p_item));
      end if;
    end if;
    v_c := round(v_c, 10);
    if v_q >= 0 then
      v_avg := round((v_q * v_a + p_base_qty * v_c) / (v_q + p_base_qty), 10);
    else
      v_cover := least(p_base_qty, - v_q);
      v_diff := private.round_money((v_c - v_a) * v_cover, 2);
      v_avg := case when p_base_qty > v_cover then v_c else v_a end;
    end if;
  end if;

  -- ---------------------------------------------------------------- balance and move
  insert into public.stock_balances as sb (company_id, warehouse_id, item_id, batch_id, qty)
  values (p_company, p_warehouse, p_item, p_batch, p_base_qty)
  on conflict (warehouse_id, item_id, batch_id)
  do update set qty = sb.qty + excluded.qty, updated_at = now()
  returning sb.qty into v_bal;

  insert into public.stock_moves (id, company_id, branch_id, warehouse_id, item_id, batch_id, move_date, qty, move_type,
                                  source_type, source_id, source_line_id, created_by)
  values (v_move, p_company, p_branch, p_warehouse, p_item, p_batch, p_at, p_base_qty, p_move_type,
          p_source_type, p_source_id, p_source_line_id, auth.uid());

  update public.item_costs ic
     set avg_cost_base = v_avg,
         last_cost_base = case when v_in and not v_cost_null then v_c else ic.last_cost_base end,
         updated_at = now()
   where ic.item_id = p_item and ic.company_id = p_company;

  -- ---------------------------------------------------------------- cost-difference entry (receipt after a negative balance)
  if v_diff <> 0 then
    v_entry := private.post_journal(p_company, p_branch, v_date, 'stock_cost_diff', v_move,
      'فرق تكلفة استلام بعد رصيد سالب',
      case when v_diff > 0
           then jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'debit', v_diff),
                                  jsonb_build_object('account_key', 'inventory', 'credit', v_diff))
           else jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', - v_diff),
                                  jsonb_build_object('account_key', 'cogs', 'credit', - v_diff)) end);
  end if;

  insert into public.stock_move_costs (move_id, company_id, unit_cost_base, cost_diff_amount, journal_entry_id)
  values (v_move, p_company, v_c, v_diff, v_entry);

  if not v_in and v_bal < 0 then
    v_warnings := v_warnings || jsonb_build_object('code', 'NEGATIVE_STOCK',
      'detail', jsonb_build_object('item_id', p_item, 'warehouse_id', p_warehouse, 'batch_id', p_batch, 'balance', v_bal));
  end if;

  return jsonb_build_object('move_id', v_move, 'cost_base', v_c, 'warnings', v_warnings);
end $$;

-- ================================================================ private.allocate_fefo
-- Splits an issue of p_base_qty (> 0, base unit) over the item's batches in the warehouse: the earliest expiry first (no expiry
-- last), from positive balances only. What the stock cannot cover goes to the last batch of the split (which turns negative);
-- with no positive balance at all, to the batch that comes last in FEFO order (one with a balance row in the warehouse first,
-- else any batch of the item); an item with no batch at all => VALIDATION_FAILED batch/no_batch. expired = the batch's
-- expiry_date is before p_at. An item that does not track batches gives one row without a batch. Reads only.
create or replace function private.allocate_fefo(
  p_company uuid, p_warehouse uuid, p_item uuid, p_base_qty numeric, p_at date)
returns table (batch_id uuid, base_qty numeric, expired boolean)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_item public.items%rowtype;
  v_ids uuid[] := '{}';
  v_qty numeric[] := '{}';
  v_exp boolean[] := '{}';
  v_left numeric;
  v_take numeric;
  v_last uuid;
  v_last_exp date;
  r record;
begin
  if p_base_qty is null or p_base_qty <= 0 or p_base_qty <> round(p_base_qty, 6) or p_base_qty >= 100000000000000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'base_qty', 'code', 'invalid')))::text;
  end if;
  select * into v_item from public.items i where i.company_id = p_company and i.id = p_item;
  if not found or v_item.kind <> 'stock' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'item_id', 'code', 'not_found')))::text;
  end if;
  if not exists (select 1 from public.warehouses w where w.company_id = p_company and w.id = p_warehouse) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'not_found')))::text;
  end if;

  if not v_item.track_batches then
    return query select null::uuid, p_base_qty, false;
    return;
  end if;

  v_left := p_base_qty;
  for r in
    select b.id, b.expiry_date, sb.qty
      from public.batches b
      join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
                                   and sb.warehouse_id = p_warehouse
     where b.company_id = p_company and b.item_id = p_item and sb.qty > 0
     order by b.expiry_date asc nulls last, b.created_at, b.id
  loop
    v_take := least(v_left, r.qty);
    v_ids := v_ids || r.id;
    v_qty := v_qty || v_take;
    v_exp := v_exp || (r.expiry_date is not null and r.expiry_date < p_at);
    v_last := r.id;
    v_left := v_left - v_take;
    exit when v_left = 0;
  end loop;

  if v_left > 0 then
    if v_last is null then
      select b.id, b.expiry_date into v_last, v_last_exp
        from public.batches b
       where b.company_id = p_company and b.item_id = p_item
       order by exists (select 1 from public.stock_balances sb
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

revoke execute on function private.stock_ledger_guard(), private.lock_items(uuid[]),
  private.apply_stock_move(uuid, uuid, uuid, uuid, uuid, numeric, numeric, text, text, uuid, uuid, timestamptz),
  private.allocate_fefo(uuid, uuid, uuid, numeric, date) from public, anon, authenticated;
