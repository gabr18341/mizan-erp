-- T012 file 2 of 7: where a line's warehouse, a reservation and a delivery note live; the permission inventory.delivery.post. Nothing writes the new tables
-- yet and no existing row changes, so this file is safe alone.
-- Decisions:
--  A. A line's warehouse: sales_invoice_lines.warehouse_id, null = the invoice's warehouse (every existing line). The one read rule is
--     coalesce(line.warehouse_id, invoice.warehouse_id). The same on quote lines (null = the branch's sales warehouse at conversion) and return lines.
--  B. sales_invoices.delivery_mode: every existing invoice is 'immediate' and delivered.
--  C. PHYSICAL stock stays in stock_balances / stock_moves. RESERVED (sold, not delivered) is stock_reserved, one row per (warehouse, item), without a
--     batch: a batch is chosen at delivery. AVAILABLE = physical - reserved. Per invoice line: sales_line_reservations. The history: the immutable ledger
--     stock_reservation_moves (reserve, deliver, undeliver, release); its sum is stock_reserved, as the sum of stock_moves is stock_balances.
--  D. Cost is in tables of its own (sales_line_reservation_costs, stock_reservation_move_costs) behind inventory.cost.view: row security cannot hide a
--     column (decision B of the stock engine). sales_line_reservation_costs.cost_amount is the line's cost of sales, frozen at posting; reserved_value
--     is the part of it still on account 1143, so the sum of reserved_value is the credit balance of 1143.
--  E. A delivery note (DN-<branch>-000001) is one invoice in one warehouse. kind 'later': it moved the goods and posted. kind 'immediate': the numbered
--     paper of an invoice that delivered at once; the moves and entries stay the invoice's. No draft; a posted note changes once, to 'reversed'.
--  F. sales_invoice_deliveries: how far a 'later' invoice is delivered, for the list and its filter; recomputed from the lines, never incremented.
-- Every write goes through the functions of the following files: no write grant here.
set local lock_timeout = '5s';

-- ================================================================ existing tables
alter table public.sales_invoices add column delivery_mode text not null default 'immediate' check (delivery_mode in ('immediate', 'later'));
alter table public.sales_invoice_lines add column warehouse_id uuid,
  add foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict;
create index sales_invoice_lines_warehouse_idx on public.sales_invoice_lines (company_id, warehouse_id);
alter table public.sales_quote_lines add column warehouse_id uuid,
  add foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict;
create index sales_quote_lines_warehouse_idx on public.sales_quote_lines (company_id, warehouse_id);
alter table public.sales_return_lines add column warehouse_id uuid,
  add foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict;
create index sales_return_lines_warehouse_idx on public.sales_return_lines (company_id, warehouse_id);
alter table public.sales_returns add column undelivered boolean not null default false,
  add constraint sales_returns_undelivered_check check (not undelivered or original_invoice_id is not null);
comment on column public.sales_invoice_lines.warehouse_id is 'T012: the warehouse the line is sold from; null = the invoice''s';
comment on column public.sales_returns.undelivered is 'T012: a credit note for goods that were never delivered: it frees the reservation and moves no stock';

-- the two physical moves of a delivery; validated in file 3 (add ... not valid holds its lock for a moment only)
alter table public.stock_moves drop constraint stock_moves_move_type_check;
alter table public.stock_moves add constraint stock_moves_move_type_check
  check (move_type in ('purchase_receipt', 'purchase_return', 'sale', 'sale_return', 'transfer_out', 'transfer_in', 'count_adjust', 'opening', 'write_off',
                       'opening_reversal', 'write_off_reversal', 'manual_issue', 'manual_receipt', 'delivery', 'delivery_reversal')) not valid;

-- ================================================================ what is reserved
create table public.stock_reserved (
  company_id   uuid not null references public.companies (id) on delete restrict,
  warehouse_id uuid not null,
  item_id      uuid not null,
  qty          numeric(20, 6) not null default 0 check (qty >= 0),      -- base unit
  updated_at   timestamptz not null default now(),
  primary key (warehouse_id, item_id),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict
);
create index stock_reserved_item_idx on public.stock_reserved (company_id, item_id);
create index stock_reserved_warehouse_idx on public.stock_reserved (company_id, warehouse_id, item_id);

-- one row per stock line of a posted 'later' invoice
create table public.sales_line_reservations (
  line_id       uuid primary key,
  company_id    uuid not null references public.companies (id) on delete restrict,
  invoice_id    uuid not null,
  branch_id     uuid not null,
  warehouse_id  uuid not null,
  item_id       uuid not null,
  sold_qty      numeric(20, 6) not null check (sold_qty > 0),           -- base unit, as the three below
  delivered_qty numeric(20, 6) not null default 0 check (delivered_qty >= 0),   -- by the notes that stand
  cancelled_qty numeric(20, 6) not null default 0 check (cancelled_qty >= 0),   -- the rest cancelled, or the whole invoice
  reserved_qty  numeric(20, 6) generated always as (sold_qty - delivered_qty - cancelled_qty) stored check (reserved_qty >= 0),
  updated_at    timestamptz not null default now(),
  unique (company_id, line_id),
  foreign key (company_id, line_id) references public.sales_invoice_lines (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict
);
create index sales_line_reservations_invoice_idx on public.sales_line_reservations (company_id, invoice_id);
create index sales_line_reservations_branch_idx on public.sales_line_reservations (company_id, branch_id);
create index sales_line_reservations_warehouse_idx on public.sales_line_reservations (company_id, warehouse_id, item_id);
create index sales_line_reservations_item_idx on public.sales_line_reservations (company_id, item_id);
create index sales_line_reservations_open_idx on public.sales_line_reservations (company_id, warehouse_id, item_id) where reserved_qty > 0;

create table public.sales_line_reservation_costs (
  line_id        uuid primary key,
  company_id     uuid not null references public.companies (id) on delete restrict,
  cost_amount    numeric(20, 2) not null check (cost_amount >= 0),       -- the line's cost of sales, frozen when the invoice was posted
  reserved_value numeric(20, 2) not null check (reserved_value >= 0),    -- the part of it still on 1143
  unique (company_id, line_id),
  foreign key (company_id, line_id) references public.sales_line_reservations (company_id, line_id) on delete restrict
);

create table public.stock_reservation_moves (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  branch_id      uuid not null,
  warehouse_id   uuid not null,
  item_id        uuid not null,
  invoice_id     uuid not null,
  line_id        uuid not null,
  move_date      timestamptz not null,
  kind           text not null check (kind in ('reserve', 'deliver', 'undeliver', 'release')),
  qty            numeric(20, 6) not null,                                -- what is reserved: + more, - less (base unit)
  source_type    text not null check (source_type ~ '^[a-z][a-z_]{0,39}$'),
  source_id      uuid not null,
  source_line_id uuid,
  stock_move_id  uuid,                                                   -- the goods of a delivery or its reversal
  created_at     timestamptz not null default now(),
  created_by     uuid,
  unique (company_id, id),
  check (case when kind in ('reserve', 'undeliver') then qty > 0 else qty < 0 end),
  check ((kind in ('deliver', 'undeliver')) = (stock_move_id is not null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.sales_line_reservations (company_id, line_id) on delete restrict,
  foreign key (company_id, stock_move_id) references public.stock_moves (company_id, id) on delete restrict
);
create index stock_reservation_moves_branch_idx on public.stock_reservation_moves (company_id, branch_id);
create index stock_reservation_moves_warehouse_idx on public.stock_reservation_moves (company_id, warehouse_id, item_id);
create index stock_reservation_moves_item_idx on public.stock_reservation_moves (company_id, item_id, created_at, id);
create index stock_reservation_moves_invoice_idx on public.stock_reservation_moves (company_id, invoice_id);
create index stock_reservation_moves_line_idx on public.stock_reservation_moves (company_id, line_id);
create index stock_reservation_moves_source_idx on public.stock_reservation_moves (company_id, source_type, source_id);
create index stock_reservation_moves_stock_move_idx on public.stock_reservation_moves (company_id, stock_move_id);

create table public.stock_reservation_move_costs (
  move_id          uuid primary key,
  company_id       uuid not null references public.companies (id) on delete restrict,
  reserved_value   numeric(20, 2) not null,                              -- what 1143 moved: + credit (reserve, undeliver), - debit
  -- the item's average and value (reserve, release only; a delivery leaves them): the meaning of each is that of stock_move_costs
  unit_cost_base   numeric(30, 10) not null default 0 check (unit_cost_base >= 0),
  cost_amount      numeric(20, 2) not null default 0,
  cost_diff_amount numeric(20, 2) not null default 0,
  rounding_amount  numeric(20, 2) not null default 0,
  avg_cost_before  numeric(30, 10),
  last_cost_before numeric(30, 10),
  neg_qty          numeric(20, 6) check (neg_qty is null or neg_qty >= 0),
  covered_qty      numeric(20, 6) check (covered_qty is null or covered_qty >= 0),
  reverses_move_id uuid,
  journal_entry_id uuid,
  unique (company_id, move_id),
  foreign key (company_id, move_id) references public.stock_reservation_moves (company_id, id) on delete restrict,
  foreign key (company_id, reverses_move_id) references public.stock_reservation_moves (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  check ((cost_diff_amount = 0 and rounding_amount = 0) = (journal_entry_id is null)),
  check (cost_diff_amount = 0 or rounding_amount = 0)
);
create index stock_reservation_move_costs_reverses_idx on public.stock_reservation_move_costs (company_id, reverses_move_id);
create index stock_reservation_move_costs_entry_idx on public.stock_reservation_move_costs (company_id, journal_entry_id);

-- ================================================================ the delivery notes
create table public.delivery_notes (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  number            text not null,
  kind              text not null check (kind in ('later', 'immediate')),
  invoice_id        uuid not null,
  warehouse_id      uuid not null,
  customer_id       uuid not null,
  note_date         date not null,
  receiver_name     text check (receiver_name is null or char_length(receiver_name) between 1 and 120),
  notes             text check (notes is null or char_length(notes) <= 400),
  status            text not null default 'posted' check (status in ('posted', 'reversed')),
  client_request_id uuid,
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  journal_entry_id  uuid,                                                -- 1143 to 1141; null: an immediate note, or goods that cost nothing
  created_at        timestamptz not null default now(),
  created_by        uuid,
  reversed_at       timestamptz,
  reversed_by       uuid,
  reverse_date      date,
  reverse_reason    text check (reverse_reason is null or char_length(reverse_reason) <= 400),
  reverse_request_id uuid,
  reversal_entry_id uuid,
  unique (company_id, id),
  unique (company_id, number),
  check (kind = 'immediate' or (client_request_id is not null and request_hash is not null)),
  check (kind = 'later' or journal_entry_id is null),
  check ((status = 'reversed') = (reversed_at is not null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, customer_id) references public.customers (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index delivery_notes_request_uidx on public.delivery_notes (company_id, client_request_id) where client_request_id is not null;
create unique index delivery_notes_immediate_uidx on public.delivery_notes (company_id, invoice_id, warehouse_id) where kind = 'immediate';
create index delivery_notes_branch_idx on public.delivery_notes (company_id, branch_id, created_at desc);
create index delivery_notes_invoice_idx on public.delivery_notes (company_id, invoice_id);
create index delivery_notes_warehouse_idx on public.delivery_notes (company_id, warehouse_id);
create index delivery_notes_customer_idx on public.delivery_notes (company_id, customer_id);
create index delivery_notes_entry_idx on public.delivery_notes (company_id, journal_entry_id);
create index delivery_notes_reversal_idx on public.delivery_notes (company_id, reversal_entry_id);

create table public.delivery_note_lines (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  note_id         uuid not null,
  line_no         int not null check (line_no >= 1),
  invoice_line_id uuid not null,
  item_id         uuid not null,
  batch_id        uuid,
  factor          numeric(20, 6) not null check (factor > 0),            -- of the invoice line's unit
  base_qty        numeric(20, 6) not null check (base_qty > 0),
  remaining_base  numeric(20, 6) not null check (remaining_base >= 0),   -- of the invoice line after this note (printed)
  stock_move_id   uuid,                                                  -- null on an immediate note: the invoice moved the goods
  unique (company_id, id),
  unique (company_id, note_id, line_no),
  foreign key (company_id, note_id) references public.delivery_notes (company_id, id) on delete restrict,
  foreign key (company_id, invoice_line_id) references public.sales_invoice_lines (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict,
  foreign key (company_id, stock_move_id) references public.stock_moves (company_id, id) on delete restrict
);
create index delivery_note_lines_invoice_line_idx on public.delivery_note_lines (company_id, invoice_line_id);
create index delivery_note_lines_item_idx on public.delivery_note_lines (company_id, item_id, batch_id);
create index delivery_note_lines_move_idx on public.delivery_note_lines (company_id, stock_move_id);

create table public.sales_invoice_deliveries (
  invoice_id    uuid primary key,
  company_id    uuid not null references public.companies (id) on delete restrict,
  branch_id     uuid not null,
  status        text not null check (status in ('none', 'partial', 'done')),
  sold_qty      numeric(20, 6) not null,                                 -- in the units of the lines, added up: «12 of 20»
  delivered_qty numeric(20, 6) not null,
  cancelled_qty numeric(20, 6) not null,
  updated_at    timestamptz not null default now(),
  unique (company_id, invoice_id),
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index sales_invoice_deliveries_branch_idx on public.sales_invoice_deliveries (company_id, branch_id, status);

-- ================================================================ what never changes
create trigger stock_reservation_moves_guard before update or delete on public.stock_reservation_moves
  for each row execute function private.stock_ledger_guard();
create trigger stock_reservation_move_costs_guard before update or delete on public.stock_reservation_move_costs
  for each row execute function private.stock_ledger_guard();
create or replace function private.delivery_note_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  c_may constant text[] := array['status', 'reversed_at', 'reversed_by', 'reverse_date', 'reverse_reason', 'reverse_request_id', 'reversal_entry_id'];
begin
  if tg_table_name = 'delivery_notes' and tg_op = 'UPDATE' and old.status = 'posted' and new.status = 'reversed'
     and to_jsonb(new) - c_may = to_jsonb(old) - c_may then
    return new;
  end if;
  raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
    detail = jsonb_build_object('table', tg_table_name, 'reason', 'posted_is_immutable')::text;
end $$;
revoke execute on function private.delivery_note_guard() from public, anon, authenticated;
create trigger delivery_notes_guard before update or delete on public.delivery_notes for each row execute function private.delivery_note_guard();
create trigger delivery_note_lines_guard before update or delete on public.delivery_note_lines for each row execute function private.delivery_note_guard();

-- ================================================================ row security, grants, audit
do $$
declare
  t text;
begin
  foreach t in array array['stock_reserved', 'sales_line_reservations', 'sales_line_reservation_costs', 'stock_reservation_moves', 'stock_reservation_move_costs',
                           'delivery_notes', 'delivery_note_lines', 'sales_invoice_deliveries'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()', 'audit_' || t, t);
    execute format('create policy mfa_aal2 on public.%I as restrictive for select to authenticated using ((select private.mfa_satisfied()))', t);
  end loop;
  -- the documents: who works in the branch and either reads its sales invoices (the rule of sales_invoices_select) or delivers
  foreach t in array array['sales_line_reservations', 'stock_reservation_moves', 'delivery_notes', 'sales_invoice_deliveries'] loop
    execute format($p$create policy %I on public.%I for select to authenticated
      using ((select private.can_access_branch(company_id, branch_id))
             and ((select private.has_permission(company_id, 'inventory.delivery.post')) or (select private.has_permission(company_id, 'sales.invoice.create'))
                  or (select private.has_permission(company_id, 'sales.invoice.post')) or (select private.has_permission(company_id, 'sales.invoice.cancel'))
                  or (select private.has_permission(company_id, 'sales.receipt.post')) or (select private.has_permission(company_id, 'pos.use'))
                  or (select private.has_permission(company_id, 'reports.profit.view'))))$p$, t || '_select', t);
  end loop;
end $$;
-- the reserved quantity of a warehouse: like its balance
create policy stock_reserved_select on public.stock_reserved for select to authenticated
  using (exists (select 1 from public.warehouses w
                  where w.company_id = stock_reserved.company_id and w.id = stock_reserved.warehouse_id
                    and (select private.can_access_branch(w.company_id, w.branch_id))));
create policy delivery_note_lines_select on public.delivery_note_lines for select to authenticated
  using (exists (select 1 from public.delivery_notes n where n.company_id = delivery_note_lines.company_id and n.id = delivery_note_lines.note_id));
create policy sales_line_reservation_costs_select on public.sales_line_reservation_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.sales_line_reservations s where s.company_id = sales_line_reservation_costs.company_id and s.line_id = sales_line_reservation_costs.line_id));
create policy stock_reservation_move_costs_select on public.stock_reservation_move_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.stock_reservation_moves m where m.company_id = stock_reservation_move_costs.company_id and m.id = stock_reservation_move_costs.move_id));

-- ================================================================ the permission
insert into public.role_permissions (role_code, permission) values
  ('owner', 'inventory.delivery.post'), ('branch_manager', 'inventory.delivery.post'), ('storekeeper', 'inventory.delivery.post')
on conflict do nothing;

-- ================================================================ public.role_override_set (latest earlier body: 20270120000004_pur_invoices.sql)
create or replace function public.role_override_set(
  p_company_id uuid, p_role text, p_permission text, p_granted boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_caller uuid;
  v_errors jsonb := '[]'::jsonb;
begin
  v_caller := private.authorize(p_company_id, 'settings.manage');
  if not exists (select 1 from public.company_members m
                  where m.id = v_caller and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  if p_permission is null
     or p_permission not in ('pos.price.override', 'sales.discount.approve', 'inventory.cost.view',
                             'inventory.items.manage', 'inventory.prices.manage',
                             'inventory.voucher.post', 'sales.return.approve',
                             'purchases.rate.override'/*T12>*/, 'inventory.delivery.post'/*<T12*/) then   -- SV-a: any role but the owner; S24: the approval of a return without an invoice; T5-4: the purchase rate
    v_errors := v_errors || jsonb_build_object('field', 'permission', 'code', 'invalid');
  end if;
  if p_role is null or p_role = 'owner' or not exists (select 1 from public.roles r where r.code = p_role) then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  elsif p_permission in ('inventory.items.manage', 'inventory.prices.manage') and p_role <> 'branch_manager' then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  end if;
  if p_granted is null then
    v_errors := v_errors || jsonb_build_object('field', 'granted', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.company_role_overrides (company_id, role_code, permission, granted, updated_by)
  values (p_company_id, p_role, p_permission, p_granted, auth.uid())
  on conflict (company_id, role_code, permission)
  do update set granted = excluded.granted, updated_at = now(), updated_by = auth.uid();

  return jsonb_build_object('role', p_role, 'permission', p_permission, 'granted', p_granted);
end $$;

-- ================================================================ private.audit_strip (latest earlier body: 20261218000004_inv_stock_engine.sql)
create or replace function private.audit_strip(p_row jsonb)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p_row is null then null else
    coalesce((select jsonb_object_agg(e.key, e.value)
                from jsonb_each(p_row) e
               where e.key not in ('pin_hash', 'pin_failed_count', 'pin_locked_until',
                                   'avg_cost_base', 'last_cost_base', 'unit_cost_base', 'cost_diff_amount',
                                   'stock_value_base', 'cost_amount', 'avg_cost_before', 'last_cost_before', 'rounding_amount'/*T12>*/, 'reserved_value'/*<T12*/)
                 and e.key not like '%\_hash'), '{}'::jsonb) end;
$$;
