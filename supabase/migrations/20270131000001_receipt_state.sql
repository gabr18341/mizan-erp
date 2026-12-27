-- T013 file 1 of PR 2: the system account 1144 «مشتريات في الطريق» (key purchases_in_transit), and where a purchase that is received later keeps what is still on the way,
-- in quantities and in money. Nothing writes any of it yet and no existing row changes but the new account: safe alone.
-- Decisions:
--  A. Purchases on the way have an account of their own (the accountant, 27 Dec); 1142 stays our own transfers'. Control and cost-sensitive as 1143 is: no manual line, no
--     opening row, hidden from who may not see cost. The key is pinned to its account (account_mapping_set refuses both directions: system_only).
--  B. The account is found by its KEY, never by its number: a company's own account of the code 1144 is never touched, ours takes the first free code of 1144 .. 1149; with
--     none free the file stops and names the company. BACKFILL T13-1144 only inserts what is absent; the last file of the release runs it once more.
--  C. purchase_invoices.receipt_mode: 'immediate' (every existing row: the goods came in with the invoice) or 'later'. transit_account_id is the account of the key at the
--     post: every later entry of the invoice reads it there, so nothing done to a mapping afterwards can split a balance.
--  D. Quantity and money are apart: purchase_line_receipts (who receives goods reads it) and purchase_line_costs (cost view only). One row for a line of a POSTED later
--     invoice; ordered = received + short + open always. Cancelling the invoice takes the rows away, so whatever is open here is awaited. short_qty stays 0 until claims.
--  E. The balance of 1144 = the sum of goods_transit + expense_transit, to the cent and always: nothing else posts to it.
--  F. purchase_order_lines.in_transit_qty: invoiced by later invoices and not received. For an order line that a later invoice names, it and received_qty are computed from
--     the invoices' lines, never added to: 4 + 4 + 4 pieces of a carton of 12 are 1.000000 and not 0.999999. Other order lines keep the increment of today.
set local lock_timeout = '5s';

-- ================================================================ the key
alter table public.accounts drop constraint accounts_system_key_check;
alter table public.accounts add constraint accounts_system_key_check check (system_key in (
    'cash', 'bank_default', 'ar', 'ap', 'inventory', 'cogs', 'sales', 'sales_returns', 'sales_discount',
    'tax_output', 'tax_input', 'fx_gain', 'fx_loss', 'rounding', 'cash_over_short', 'inventory_loss',
    'inventory_adjust', 'goods_in_transit', 'salaries_expense', 'salaries_payable', 'employee_advances',
    'opening_balance', 'retained_earnings', 'current_year_earnings', 'interbranch', 'inventory_undelivered', 'purchases_in_transit'));

-- ================================================================ the chart template (docs/accounting/chart-of-accounts.csv; a node test keeps the two identical)
insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive) values
  ('supermarket', '1144', '114', 'مشتريات في الطريق', 'Purchases in Transit', 'asset', false, 'debit', 'purchases_in_transit', true, true),
  ('wholesale', '1144', '114', 'مشتريات في الطريق', 'Purchases in Transit', 'asset', false, 'debit', 'purchases_in_transit', true, true);

-- ================================================================ existing companies
-- ==== BEGIN BACKFILL T13-1144 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'purchases_in_transit'
            where g.code = '114' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'purchases_in_transit' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1144', '1145', '1146', '1147', '1148', '1149']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T13: company % has no free code from 1144 to 1149 for the purchases in transit', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'purchases_in_transit'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'purchases_in_transit', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T13-1144 ====

-- ================================================================ public.account_mapping_set (latest earlier body: 20270126000001_delivery_account.sql)
create or replace function public.account_mapping_set(
  p_company_id uuid, p_key text, p_account_id uuid, p_branch_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_acc public.accounts%rowtype;
  v_id uuid;
  v_party boolean;   -- CA
  v_w boolean;       -- CA: the wholesale template row 1133
  v_member uuid;     -- O7
begin
  v_member := private.authorize(p_company_id, 'accounting.accounts.manage', p_branch_id);

  -- the valid keys are the system keys, which every company has
  if p_key is null
     or not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.system_key = p_key) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'key', 'code', 'invalid')))::text;
  end if;

  -- CC (R23): mapping a cost key needs inventory.cost.view too: the mapping decides which accounts are cost-sensitive
  if p_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  -- O7 (owner decision, final fix wave): re-mapping a party / stock key (ar, ap, inventory) moves where every customer, supplier and
  -- stock balance is kept: the owner only, at company and at branch level. Every other key keeps accounting.accounts.manage.
  if p_key in ('ar', 'ap', 'inventory')
     and not exists (select 1 from public.company_members m where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  -- CA: row lock (was share): the history check below and the flag must not race a concurrent account_deactivate
  -- (row lock: it either finishes first or sees this mapping) or another mapping of the same account
  select * into v_acc from public.accounts a where a.id = p_account_id and a.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_acc.is_group or not v_acc.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', case when v_acc.is_group then 'group' else 'inactive' end)))::text;
  end if;
  -- Task 7b: the inter-branch account is the engine's own: key interbranch stays on it and it serves no other key
  if (p_key = 'interbranch') <> (v_acc.system_key is not distinct from 'interbranch') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'system_only')))::text;
  end if;

/*T12>*/  -- the goods sold and not delivered are the engine's own account too: the key stays on it and it serves no other key
  if (p_key = 'inventory_undelivered') <> (v_acc.system_key is not distinct from 'inventory_undelivered') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'system_only')))::text;
  end if;/*<T12*/
/*T13-2>*/  -- the purchases on the way: the engine's own account, as the two above
  if (p_key = 'purchases_in_transit') <> (v_acc.system_key is not distinct from 'purchases_in_transit') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'system_only')))::text;
  end if;/*<T13-2*/
  -- CA (owner decision 2026-12-01, rulings R11 / R12): the control rule follows the ROLE. The keys that carry a party (ar, ap)
  -- or stock (inventory) go to a control account: an existing one, or a plain leaf with no history at all, which becomes one
  -- here; every other key stays off control accounts. The previously mapped account keeps its flag.
  v_party := p_key in ('ar', 'ap', 'inventory');
  -- the wholesale template row 1133, identified exactly as the backfill does
  v_w := not v_acc.is_group and exists (select 1
                          from public.companies c
                          join private.coa_templates t on t.activity_type = 'wholesale' and t.code = v_acc.code and t.is_control
                          join public.accounts p on p.company_id = v_acc.company_id and p.id = v_acc.parent_id and p.code = t.parent_code
                         where c.id = v_acc.company_id and c.activity_type = 'wholesale');
  if not v_party and v_acc.is_control/*T12>*/ and p_key <> 'inventory_undelivered'/*<T12*//*T13-2>*/ and p_key <> 'purchases_in_transit'/*<T13-2*/ then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'control_account')))::text;
  end if;
  if v_party then
    if
       -- the side of the template rows: ar / inventory asset debit, ap liability credit
       v_acc.type is distinct from (case when p_key = 'ap' then 'liability' else 'asset' end)
       or v_acc.normal_balance is distinct from (case when p_key = 'ap' then 'credit' else 'debit' end)
       -- one control account serves one role: no other key (company or any branch level) already points at it
       or exists (select 1 from public.account_mappings m
                   where m.company_id = p_company_id and m.account_id = p_account_id and m.key <> p_key)
       -- R13: an account that is ALREADY control is accepted only for its own role: its system key, a mapping of this very key
       -- (company or any branch), 1133 for ar, or an account that is still empty (no system key, no mapping, no lines)
       or (v_acc.is_control and not (
         v_acc.system_key is not distinct from p_key
         or exists (select 1 from public.account_mappings m
                     where m.company_id = p_company_id and m.account_id = p_account_id and m.key = p_key)
         or (v_w and p_key = 'ar')
         or (not v_w and v_acc.system_key is null
             and not exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = p_account_id)
             and not exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = p_account_id)
             and not exists (select 1 from public.journal_entries e, jsonb_array_elements(coalesce(e.draft_lines, '[]'::jsonb)) dl
                              where e.company_id = p_company_id and jsonb_typeof(dl) = 'object' and jsonb_typeof(dl -> 'account_id') = 'string'
                                and replace(replace(replace(lower(dl ->> 'account_id'), '-', ''), '{', ''), '}', '')
                                    = replace(p_account_id::text, '-', ''))
             and not exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.status = 'draft' and v.counter_account_id = p_account_id))))
       or (not v_acc.is_control and (
         -- a tax account
         exists (select 1 from public.taxes t where t.company_id = p_company_id and p_account_id in (t.account_in, t.account_out))
         -- history: any journal line (posted or reversed), any DRAFT line (kept in journal_entries.draft_lines, whose account_id
         -- is compared in its hyphen-less lower-case form: uuid input also accepts braces and no hyphens), a draft voucher's
         -- counter account, a cash / bank box, or an account that already has another role (a system key). Every opening row is a
         -- journal line of an opening entry, so opening_import_batches adds nothing.
         or exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = p_account_id)
         or exists (select 1 from public.journal_entries e, jsonb_array_elements(coalesce(e.draft_lines, '[]'::jsonb)) dl
                     where e.company_id = p_company_id and jsonb_typeof(dl) = 'object' and jsonb_typeof(dl -> 'account_id') = 'string'
                       and replace(replace(replace(lower(dl ->> 'account_id'), '-', ''), '{', ''), '}', '')
                           = replace(p_account_id::text, '-', ''))
         or exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.status = 'draft' and v.counter_account_id = p_account_id)
         or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = p_account_id)
         or v_acc.system_key is not null)) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'account_id', 'code', 'control_account_required')))::text;
    end if;
    if not v_acc.is_control then
      update public.accounts a set is_control = true, updated_at = now(), updated_by = auth.uid()
       where a.id = p_account_id and a.company_id = p_company_id;
      perform private.audit_event(p_company_id, 'control_flag_set', 'accounts', p_account_id, v_acc.code,
        jsonb_build_object('key', p_key, 'account_id', p_account_id, 'branch_id', p_branch_id));
    end if;
  end if;

  -- CC (R23): a cost key's target must fit the role. The flag is sticky, so a slip (the cash box as the loss account) would hide every
  -- cash entry from restricted callers for good. inventory keeps the rules above (type, side, control, no cash box, no other system
  -- key); the other four go to an expense account (goods_in_transit: an asset account), never to a cash box, to an account that
  -- carries another system key or to one that another key is mapped to (company or branch level).
  if p_key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit')
     and (v_acc.type is distinct from (case when p_key = 'goods_in_transit' then 'asset' else 'expense' end)
          or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = p_account_id)
          or (v_acc.system_key is not null and v_acc.system_key <> p_key)
          or exists (select 1 from public.account_mappings m
                      where m.company_id = p_company_id and m.account_id = p_account_id and m.key <> p_key)
          or exists (select 1 from public.taxes t   -- fix round 3: a tax input / output account is no cost account
                      where t.company_id = p_company_id and p_account_id in (t.account_in, t.account_out))) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))::text;
  end if;
  -- CC (fix round 3): the inventory key never goes to a tax account either (the four keys above are covered in their condition)
  if p_key = 'inventory'
     and exists (select 1 from public.taxes t where t.company_id = p_company_id and p_account_id in (t.account_in, t.account_out)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))::text;
  end if;
  -- CC (fix round 3, the other direction): no other key goes to a cost-sensitive account. A salary or FX-loss mapping onto 5113 would
  -- hide every such entry from restricted callers and post it into the stock-loss account. The five cost keys have their own rules above.
  if p_key not in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and v_acc.is_cost_sensitive/*T12>*/ and p_key <> 'inventory_undelivered'/*<T12*//*T13-2>*/ and p_key <> 'purchases_in_transit'/*<T13-2*/ then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))::text;
  end if;
  -- CC (owner decision O5, ruling R20): the account a cost key points at is cost-sensitive from now on. The flag is sticky (the
  -- previous target keeps it) and is set only here, by the template and by the backfill: account_upsert never reads it. The row
  -- is already locked above (for update).
  if p_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and not v_acc.is_cost_sensitive then
    update public.accounts a set is_cost_sensitive = true, updated_at = now(), updated_by = auth.uid()
     where a.id = p_account_id and a.company_id = p_company_id;
    perform private.audit_event(p_company_id, 'cost_flag_set', 'accounts', p_account_id, v_acc.code,
      jsonb_build_object('key', p_key, 'account_id', p_account_id, 'branch_id', p_branch_id));
  end if;

  if p_branch_id is null then
    insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
    values (p_company_id, null, p_key, p_account_id, auth.uid())
    on conflict (company_id, key) where branch_id is null
    do update set account_id = excluded.account_id, updated_at = now(), updated_by = auth.uid()
    returning id into v_id;
  else
    insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
    values (p_company_id, p_branch_id, p_key, p_account_id, auth.uid())
    on conflict (company_id, branch_id, key) where branch_id is not null
    do update set account_id = excluded.account_id, updated_at = now(), updated_by = auth.uid()
    returning id into v_id;
  end if;

  return jsonb_build_object('id', v_id, 'key', p_key, 'branch_id', p_branch_id, 'account_id', p_account_id);
end $$;

-- ================================================================ existing tables
alter table public.purchase_invoices
  add column receipt_mode text not null default 'immediate' check (receipt_mode in ('immediate', 'later')),
  add column expected_arrival_date date,
  add column transit_account_id uuid,
  add constraint purchase_invoices_receipt_rule check (receipt_mode = 'later' or (expected_arrival_date is null and transit_account_id is null)),
  add constraint purchase_invoices_transit_rule check (receipt_mode <> 'later' or number is null or transit_account_id is not null),
  add foreign key (company_id, transit_account_id) references public.accounts (company_id, id) on delete restrict;
create index purchase_invoices_transit_idx on public.purchase_invoices (company_id, transit_account_id);
comment on column public.purchase_invoices.receipt_mode is 'T013: immediate = the goods came in with the invoice; later = by receipt notes, from the account transit_account_id';
comment on column public.purchase_invoices.expected_arrival_date is 'T013: information only; nothing is computed from it';
alter table public.purchase_order_lines add column in_transit_qty numeric(20, 6) not null default 0 check (in_transit_qty >= 0);
comment on column public.purchase_order_lines.in_transit_qty is 'T013: invoiced by later invoices and not received, in the line''s unit; awaited = qty - received_qty - in_transit_qty';

-- ================================================================ what is on the way
create table public.purchase_line_receipts (
  line_id       uuid primary key,
  company_id    uuid not null references public.companies (id) on delete restrict,
  invoice_id    uuid not null,
  branch_id     uuid not null,
  warehouse_id  uuid not null,
  item_id       uuid not null,
  ordered_qty   numeric(20, 6) not null check (ordered_qty > 0),         -- all in base units
  received_qty  numeric(20, 6) not null default 0 check (received_qty >= 0),   -- by the notes that stand; a return to the supplier does not lower it
  short_qty     numeric(20, 6) not null default 0 check (short_qty >= 0),      -- closed by a claim (the next part of T013)
  open_qty      numeric(20, 6) generated always as (ordered_qty - received_qty - short_qty) stored check (open_qty >= 0),
  weight_kg     numeric(20, 6) check (weight_kg > 0),                          -- of an import (a later part)
  created_at    timestamptz not null default now(),
  created_by    uuid,
  updated_at    timestamptz not null default now(),
  unique (company_id, line_id),
  foreign key (company_id, line_id) references public.purchase_invoice_lines (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.purchase_invoices (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict
);
create index purchase_line_receipts_invoice_idx on public.purchase_line_receipts (company_id, invoice_id);
create index purchase_line_receipts_branch_idx on public.purchase_line_receipts (company_id, branch_id);
create index purchase_line_receipts_warehouse_idx on public.purchase_line_receipts (company_id, warehouse_id);
create index purchase_line_receipts_item_idx on public.purchase_line_receipts (company_id, item_id);
create index purchase_line_receipts_open_wh_idx on public.purchase_line_receipts (company_id, warehouse_id, item_id) where open_qty > 0;
create index purchase_line_receipts_open_item_idx on public.purchase_line_receipts (company_id, item_id) where open_qty > 0;

create table public.purchase_line_costs (
  line_id         uuid primary key,
  company_id      uuid not null references public.companies (id) on delete restrict,
  goods_total     numeric(20, 2) not null check (goods_total >= 0),            -- SDG: the line's net at the invoice's rate
  goods_transit   numeric(20, 2) not null check (goods_transit >= 0),
  expense_total   numeric(20, 2) not null default 0 check (expense_total >= 0),
  expense_transit numeric(20, 2) not null default 0 check (expense_transit >= 0),
  cost_version    int not null default 0,                                      -- rises when something other than a receipt changes the line's cost
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  constraint purchase_line_costs_goods_rule check (goods_transit <= goods_total),
  constraint purchase_line_costs_expense_rule check (expense_transit <= expense_total),
  foreign key (company_id, line_id) references public.purchase_line_receipts (company_id, line_id) on delete restrict
);
create index purchase_line_costs_line_idx on public.purchase_line_costs (company_id, line_id);

create table public.purchase_invoice_receipts (
  invoice_id    uuid primary key,
  company_id    uuid not null references public.companies (id) on delete restrict,
  branch_id     uuid not null,
  status        text not null check (status in ('none', 'partial', 'done')),
  ordered_qty   numeric(20, 6) not null check (ordered_qty > 0),               -- each line in its own unit: «40 of 100»
  received_qty  numeric(20, 6) not null default 0 check (received_qty >= 0),
  short_qty     numeric(20, 6) not null default 0 check (short_qty >= 0),
  created_at    timestamptz not null default now(),
  created_by    uuid,
  updated_at    timestamptz not null default now(),
  foreign key (company_id, invoice_id) references public.purchase_invoices (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index purchase_invoice_receipts_invoice_idx on public.purchase_invoice_receipts (company_id, invoice_id);
create index purchase_invoice_receipts_status_idx on public.purchase_invoice_receipts (company_id, branch_id, status);

-- what a receipt note's line took off 1144, part by part, and the version of the line's cost it took it at
create table public.receipt_note_line_costs (
  note_line_id   uuid primary key,
  company_id     uuid not null references public.companies (id) on delete restrict,
  goods_amount   numeric(20, 2) not null check (goods_amount >= 0),
  expense_amount numeric(20, 2) not null check (expense_amount >= 0),
  cost_version   int not null,
  created_at     timestamptz not null default now(),
  created_by     uuid,
  foreign key (company_id, note_line_id) references public.receipt_note_lines (company_id, id) on delete restrict
);
create index receipt_note_line_costs_line_idx on public.receipt_note_line_costs (company_id, note_line_id);
create trigger receipt_note_line_costs_guard before update or delete on public.receipt_note_line_costs for each row execute function private.purchase_document_guard();

-- ================================================================ row security, grants, audit
do $$
declare
  t text;
begin
  foreach t in array array['purchase_line_receipts', 'purchase_line_costs', 'purchase_invoice_receipts', 'receipt_note_line_costs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()', 'audit_' || t, t);
    execute format('create policy mfa_aal2 on public.%I as restrictive for select to authenticated using ((select private.mfa_satisfied()))', t);
  end loop;
  -- the quantities: who receives goods in the branch, or who may read the purchase itself (as receipt_notes)
  foreach t in array array['purchase_line_receipts', 'purchase_invoice_receipts'] loop
    execute format($p$create policy %I on public.%I for select to authenticated
      using ((select private.can_access_branch(company_id, branch_id))
             and ((select private.has_permission(company_id, 'inventory.receipt.post'))
                  or ((select private.has_permission(company_id, 'inventory.cost.view'))
                      and ((select private.has_permission(company_id, 'purchases.invoice.post')) or (select private.has_permission(company_id, 'purchases.order.create'))
                           or (select private.has_permission(company_id, 'purchases.return.post'))))))$p$, t || '_select', t);
  end loop;
end $$;
-- the money: cost view, and the quantity's own row
create policy purchase_line_costs_select on public.purchase_line_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.purchase_line_receipts r where r.company_id = purchase_line_costs.company_id and r.line_id = purchase_line_costs.line_id));
create policy receipt_note_line_costs_select on public.receipt_note_line_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.receipt_note_lines l where l.company_id = receipt_note_line_costs.company_id and l.id = receipt_note_line_costs.note_line_id));

-- ================================================================ private.order_line_refresh
-- The order lines that this invoice names and a later invoice names: received and in transit computed from all their posted invoice lines, and the status of their orders by
-- the rule of the immediate post. Where no later invoice names the line nothing is written. The caller holds the orders' rows.
create or replace function private.order_line_refresh(p_company uuid, p_invoice uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_ids uuid[];
begin
  select array_agg(distinct l.order_line_id) into v_ids
    from public.purchase_invoice_lines l
   where l.company_id = p_company and l.invoice_id = p_invoice and l.order_line_id is not null
     and exists (select 1 from public.purchase_invoice_lines x join public.purchase_invoices i on i.company_id = x.company_id and i.id = x.invoice_id
                  where x.company_id = p_company and x.order_line_id = l.order_line_id and i.receipt_mode = 'later' and i.status <> 'draft');
  if v_ids is null then
    return;
  end if;
  update public.purchase_order_lines ol
     set received_qty = q.received, in_transit_qty = q.transit
    from (select o.id, round(coalesce(sum(case when i.receipt_mode = 'later' then r.received_qty else l.base_qty end), 0) / o.factor, 6) as received,
                 round(coalesce(sum(r.open_qty), 0) / o.factor, 6) as transit
            from public.purchase_order_lines o
            left join (public.purchase_invoice_lines l join public.purchase_invoices i on i.company_id = l.company_id and i.id = l.invoice_id and i.status = 'posted')
                   on l.company_id = o.company_id and l.order_line_id = o.id
            left join public.purchase_line_receipts r on r.company_id = l.company_id and r.line_id = l.id
           where o.company_id = p_company and o.id = any (v_ids)
           group by o.id, o.factor) q
   where ol.company_id = p_company and ol.id = q.id and (ol.received_qty, ol.in_transit_qty) is distinct from (q.received, q.transit);
  update public.purchase_orders o
     set status = x.status, updated_at = now(), updated_by = auth.uid()
    from (select ol.order_id, case when bool_and(ol.received_qty >= ol.qty) then 'received' when bool_or(ol.received_qty > 0) then 'partly_received' else 'sent' end as status
            from public.purchase_order_lines ol
           where ol.company_id = p_company and ol.order_id in (select y.order_id from public.purchase_order_lines y where y.company_id = p_company and y.id = any (v_ids))
           group by ol.order_id) x
   where o.company_id = p_company and o.id = x.order_id and o.status in ('draft', 'sent', 'partly_received', 'received') and o.status <> x.status;
end $$;

-- ================================================================ private.purchase_receipt_refresh
-- The invoice's receipt status, computed again from its lines
create or replace function private.purchase_receipt_refresh(p_company uuid, p_invoice uuid)
returns void
language sql security definer set search_path = ''
as $$
  insert into public.purchase_invoice_receipts as x (invoice_id, company_id, branch_id, status, ordered_qty, received_qty, short_qty, created_by)
  select p_invoice, p_company, r.branch_id, case when sum(r.open_qty) = 0 then 'done' when sum(r.received_qty) = 0 then 'none' else 'partial' end,
         sum(l.qty), sum(round(r.received_qty / l.factor, 6)), sum(round(r.short_qty / l.factor, 6)), auth.uid()
    from public.purchase_line_receipts r join public.purchase_invoice_lines l on l.company_id = r.company_id and l.id = r.line_id
   where r.company_id = p_company and r.invoice_id = p_invoice
   group by r.branch_id
  on conflict (invoice_id) do update
    set status = excluded.status, received_qty = excluded.received_qty, short_qty = excluded.short_qty, updated_at = now();
$$;

-- ================================================================ private.purchase_last_value_event
-- For each of these invoice lines, the last day something gave value back to what is on the way: a receipt is not dated before it, or 1144 would be short on the days
-- between. Here a receipt note's reversal; the next parts of T013 add a claim's cancel and an expense.
create or replace function private.purchase_last_value_event(p_company uuid, p_lines uuid[])
returns table (line_id uuid, event_date date, what text)
language sql stable security definer set search_path = ''
as $$
  select l.invoice_line_id, max(n.reverse_date), 'reversal'
    from public.receipt_note_lines l join public.receipt_notes n on n.company_id = l.company_id and n.id = l.note_id
   where l.company_id = p_company and l.invoice_line_id = any (p_lines) and n.kind = 'later' and n.status = 'reversed'
   group by l.invoice_line_id;
$$;

-- ================================================================ private.receipt_reader
-- Who reads what is awaited: who receives goods, or who may read the purchases themselves (the rule of receipt_notes)
create or replace function private.receipt_reader(p_company uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select private.has_permission(p_company, 'inventory.receipt.post')
      or (private.has_permission(p_company, 'inventory.cost.view')
          and (private.has_permission(p_company, 'purchases.invoice.post') or private.has_permission(p_company, 'purchases.order.create')
               or private.has_permission(p_company, 'purchases.return.post')));
$$;
revoke execute on function private.order_line_refresh(uuid, uuid) from public, anon, authenticated;
revoke execute on function private.purchase_receipt_refresh(uuid, uuid) from public, anon, authenticated;
revoke execute on function private.purchase_last_value_event(uuid, uuid[]) from public, anon, authenticated;
revoke execute on function private.receipt_reader(uuid) from public, anon, authenticated;
