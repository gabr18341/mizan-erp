-- T013 file 1 of PR 3: the system account 1156 «مطالبات على الموردين» (key supplier_claims), and the tables of a claim on a purchase whose goods did not all arrive.
-- Nothing writes any of them yet and no existing row changes but the new account and seven new columns of purchase_returns (claim_settlement_id, freight_amount at 0, and the five of its cancel): safe alone.
-- Decisions:
--  A. 1156 as 1144 (20270131000001 A, B): control and cost-sensitive, found by its KEY and never by its number, the first free code of 1156 .. 1159, none free = the file stops
--     and names the company; account_mapping_set refuses both directions. BACKFILL T13-1156 only inserts what is absent; the last file of the release runs it once more.
--     Its lines carry no party: an open claim is no part of the supplier's statement. The account of the claim's day is kept on the claim.
--  B. A claim takes goods off what is awaited; a settlement (accepted, or refused) empties it, in parts if need be; both may be cancelled. An accepted settlement is a
--     purchase_returns row of the kind claim_credit, so every report of a supplier's credits already knows it. Only a claim_credit can be `cancelled`.
--  C. purchase_cost_spreads (a line) and item_value_shifts (an item) say what a document added to the cost of goods, and where it went: to what is on the way, to stock, to
--     the cost of sales; the row with undo = true says from where it came back. They never change. item_value_shifts.created_at has no default: it is the moment after the
--     items' locks, to compare with stock_moves.created_at.
--  D. The rows that may outlive an invoice's rows of what is on the way name purchase_invoice_lines: a cancelled invoice loses purchase_line_receipts.
--  E. Money tables, all of them: a policy with inventory.cost.view, never private.receipt_reader, which lets a storekeeper in.
set local lock_timeout = '5s';

-- ================================================================ the key
alter table public.accounts drop constraint accounts_system_key_check;
alter table public.accounts add constraint accounts_system_key_check check (system_key in (
    'cash', 'bank_default', 'ar', 'ap', 'inventory', 'cogs', 'sales', 'sales_returns', 'sales_discount',
    'tax_output', 'tax_input', 'fx_gain', 'fx_loss', 'rounding', 'cash_over_short', 'inventory_loss',
    'inventory_adjust', 'goods_in_transit', 'salaries_expense', 'salaries_payable', 'employee_advances',
    'opening_balance', 'retained_earnings', 'current_year_earnings', 'interbranch', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims'));

-- ================================================================ the chart template (docs/accounting/chart-of-accounts.csv; a node test keeps the two identical)
insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive) values
  ('supermarket', '1156', '115', 'مطالبات على الموردين', 'Claims on Suppliers', 'asset', false, 'debit', 'supplier_claims', true, true),
  ('wholesale', '1156', '115', 'مطالبات على الموردين', 'Claims on Suppliers', 'asset', false, 'debit', 'supplier_claims', true, true);

-- ================================================================ existing companies
-- ==== BEGIN BACKFILL T13-1156 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'supplier_claims'
            where g.code = '115' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'supplier_claims' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1156', '1157', '1158', '1159']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T13: company % has no free code from 1156 to 1159 for the claims on suppliers', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'supplier_claims'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'supplier_claims', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T13-1156 ====

-- ================================================================ public.account_mapping_set (latest earlier body: 20270131000001_receipt_state.sql)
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
/*T13-3>*/  -- the claims on suppliers: likewise
  if (p_key = 'supplier_claims') <> (v_acc.system_key is not distinct from 'supplier_claims') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'system_only')))::text;
  end if;/*<T13-3*/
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
  if not v_party and v_acc.is_control/*T12>*/ and p_key <> 'inventory_undelivered'/*<T12*//*T13-2>*/ and p_key <> 'purchases_in_transit'/*<T13-2*//*T13-3>*/ and p_key <> 'supplier_claims'/*<T13-3*/ then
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
  if p_key not in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and v_acc.is_cost_sensitive/*T12>*/ and p_key <> 'inventory_undelivered'/*<T12*//*T13-2>*/ and p_key <> 'purchases_in_transit'/*<T13-2*//*T13-3>*/ and p_key <> 'supplier_claims'/*<T13-3*/ then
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

-- ================================================================ what a document added to the cost of goods
create table public.purchase_cost_spreads (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  branch_id       uuid not null,
  invoice_id      uuid not null,
  line_id         uuid not null,
  source_type     text not null check (source_type in ('expense_distribution', 'purchase_claim', 'purchase_return')),
  source_id       uuid not null,
  undo            boolean not null default false,
  component       text not null check (component in ('goods', 'expense')),
  amount          numeric(20, 2) not null,                                -- signed: a price credit and an undo are below zero
  transit_amount  numeric(20, 2) not null,                                -- of it, on what is still on the way
  received_amount numeric(20, 2) not null,                                -- of it, on what had arrived
  cogs_amount     numeric(20, 2) not null,                                -- of received_amount, on the cost of sales: the line's part of its item's
  live_qty        numeric(20, 6) not null check (live_qty >= 0),          -- of that moment: awaited, or arrived and not returned
  open_qty        numeric(20, 6) not null check (open_qty >= 0),
  arrived_qty     numeric(20, 6) not null check (arrived_qty >= 0),       -- arrived and not returned
  returned_qty    numeric(20, 6) not null check (returned_qty >= 0),
  cost_version    int not null,                                           -- the line's, after it
  spread_date     date not null,
  created_at      timestamptz not null,
  created_by      uuid,
  unique (company_id, id),
  constraint purchase_cost_spreads_source_key unique (source_type, source_id, line_id, undo),
  constraint purchase_cost_spreads_sum_rule check (amount = transit_amount + received_amount),
  constraint purchase_cost_spreads_live_rule check (live_qty = open_qty + arrived_qty),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.purchase_invoices (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.purchase_invoice_lines (company_id, id) on delete restrict
);
create index purchase_cost_spreads_branch_idx on public.purchase_cost_spreads (company_id, branch_id);
create index purchase_cost_spreads_invoice_idx on public.purchase_cost_spreads (company_id, invoice_id);
create index purchase_cost_spreads_line_idx on public.purchase_cost_spreads (company_id, line_id);

create table public.item_value_shifts (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid not null references public.companies (id) on delete restrict,
  branch_id        uuid not null,
  item_id          uuid not null,
  source_type      text not null check (source_type in ('expense_distribution', 'purchase_claim', 'purchase_return')),
  source_id        uuid not null,
  undo             boolean not null default false,
  received_amount  numeric(20, 2) not null,                               -- signed: on what had arrived of the item
  inventory_amount numeric(20, 2) not null,                               -- of it, on stock
  cogs_amount      numeric(20, 2) not null,                               -- of it, on the cost of sales
  received_qty     numeric(20, 6) not null,                               -- of that moment: arrived and not returned, all the invoice's lines of the item
  kept_qty         numeric(20, 6) not null,                               -- of them, taken as still held
  pool_qty         numeric(20, 6) not null,                               -- the company's quantity the average stands for (what is sold and not delivered is out of it)
  own_transit_qty  numeric(20, 6) not null,                               -- in our own transfers on the road
  avg_before       numeric(30, 10),
  avg_after        numeric(30, 10),
  shift_date       date not null,
  created_at       timestamptz not null,
  created_by       uuid,
  unique (company_id, id),
  constraint item_value_shifts_source_key unique (source_type, source_id, item_id, undo),
  constraint item_value_shifts_sum_rule check (received_amount = inventory_amount + cogs_amount),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict
);
create index item_value_shifts_branch_idx on public.item_value_shifts (company_id, branch_id);
create index item_value_shifts_item_idx on public.item_value_shifts (company_id, item_id, created_at);
create index item_value_shifts_date_idx on public.item_value_shifts (company_id, shift_date);

-- ================================================================ the claims
create table public.purchase_claims (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  invoice_id        uuid not null,
  supplier_id       uuid not null,
  number            text not null,
  claim_date        date not null,
  includes_expenses boolean not null default false,                       -- of an import (a later part)
  currency          text not null check (currency in ('SDG', 'USD')),     -- the invoice's, with its rate
  exchange_rate     numeric(20, 8) not null check (exchange_rate > 0),
  goods_amount      numeric(20, 2) not null check (goods_amount >= 0),
  freight_amount    numeric(20, 2) not null default 0 check (freight_amount >= 0),
  tax_amount        numeric(20, 2) not null check (tax_amount >= 0),
  amount_base       numeric(20, 2) not null check (amount_base >= 0),     -- SDG on 1156
  open_amount       numeric(20, 2) not null check (open_amount >= 0),     -- goods and freight not settled yet; the next three are of the same part
  open_freight      numeric(20, 2) not null default 0 check (open_freight >= 0),
  open_tax          numeric(20, 2) not null check (open_tax >= 0),
  open_base         numeric(20, 2) not null check (open_base >= 0),
  status            text not null check (status in ('open', 'settled', 'cancelled')),
  notes             text check (notes is null or char_length(notes) between 1 and 400),
  claims_account_id uuid not null,                                        -- the account of the key supplier_claims at the claim: every later entry of it reads it here
  client_request_id uuid not null,
  request_hash      text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  journal_entry_id  uuid,                                                 -- null: nothing of value moved
  party_snapshot    jsonb check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object' and not (party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']))),
  created_at        timestamptz not null,                                 -- after the invoice's lock: the order of an invoice's documents
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  cancelled_at      timestamptz,
  cancelled_by      uuid,
  cancel_date       date,
  cancel_reason     text check (cancel_reason is null or char_length(cancel_reason) between 1 and 400),
  cancel_request_id uuid,
  reversal_entry_id uuid,
  adjust_entry_id   uuid,                                                 -- when its freight comes back from elsewhere than where the claim put it
  unique (company_id, id),
  unique (company_id, number),
  constraint purchase_claims_open_rule check (open_amount <= goods_amount + freight_amount and open_freight <= open_amount and open_tax <= tax_amount and open_base <= amount_base),
  constraint purchase_claims_freight_rule check (includes_expenses or freight_amount = 0),
  constraint purchase_claims_settled_rule check (case status when 'open' then open_amount > 0 when 'settled' then open_amount = 0 and open_freight = 0 and open_tax = 0 and open_base = 0 else true end),
  constraint purchase_claims_status_rule check (case status
    when 'cancelled' then cancelled_at is not null and cancelled_by is not null and cancel_date is not null and cancel_reason is not null and cancel_request_id is not null
    else cancelled_at is null and cancelled_by is null and cancel_date is null and cancel_reason is null and cancel_request_id is null and reversal_entry_id is null and adjust_entry_id is null end),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.purchase_invoices (company_id, id) on delete restrict,
  foreign key (company_id, supplier_id) references public.suppliers (company_id, id) on delete restrict,
  foreign key (company_id, claims_account_id) references public.accounts (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, adjust_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index purchase_claims_request_uidx on public.purchase_claims (company_id, client_request_id);
create index purchase_claims_branch_idx on public.purchase_claims (company_id, branch_id, status);
create index purchase_claims_invoice_idx on public.purchase_claims (company_id, invoice_id);
create index purchase_claims_supplier_idx on public.purchase_claims (company_id, supplier_id);
create index purchase_claims_account_idx on public.purchase_claims (company_id, claims_account_id);
create index purchase_claims_entry_idx on public.purchase_claims (company_id, journal_entry_id);
create index purchase_claims_reversal_idx on public.purchase_claims (company_id, reversal_entry_id);
create index purchase_claims_adjust_idx on public.purchase_claims (company_id, adjust_entry_id);

create table public.purchase_claim_lines (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  claim_id        uuid not null,
  line_no         int not null check (line_no >= 1),
  invoice_line_id uuid not null,
  item_id         uuid not null,
  unit_id         uuid not null,
  base_unit_id    uuid not null,                                          -- the item's, at the claim
  qty             numeric(20, 6) not null check (qty > 0),                -- in unit_id
  factor          numeric(20, 6) not null check (factor > 0),
  base_qty        numeric(20, 6) not null check (base_qty > 0),
  reason          text not null check (reason in ('missing', 'damaged')),
  goods_base      numeric(20, 2) not null check (goods_base >= 0),        -- SDG off 1144
  expense_base    numeric(20, 2) not null check (expense_base >= 0),
  net             numeric(20, 2) not null check (net >= 0),               -- the invoice's currency
  tax_amount      numeric(20, 2) not null check (tax_amount >= 0),
  unique (company_id, id),
  unique (company_id, claim_id, line_no),
  foreign key (company_id, claim_id) references public.purchase_claims (company_id, id) on delete restrict,
  foreign key (company_id, invoice_line_id) references public.purchase_invoice_lines (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, unit_id) references public.units (company_id, id) on delete restrict,
  foreign key (company_id, base_unit_id) references public.units (company_id, id) on delete restrict
);
create index purchase_claim_lines_invoice_line_idx on public.purchase_claim_lines (company_id, invoice_line_id);
create index purchase_claim_lines_item_idx on public.purchase_claim_lines (company_id, item_id);
create index purchase_claim_lines_unit_idx on public.purchase_claim_lines (company_id, unit_id);
create index purchase_claim_lines_base_unit_idx on public.purchase_claim_lines (company_id, base_unit_id);

create table public.purchase_claim_settlements (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  claim_id           uuid not null,
  line_no            int not null check (line_no >= 1),
  outcome            text not null check (outcome in ('accepted', 'rejected')),
  settle_date        date not null,
  amount             numeric(20, 2) not null check (amount > 0),          -- the invoice's currency, without tax, its freight in it
  freight_amount     numeric(20, 2) not null default 0 check (freight_amount >= 0 and freight_amount <= amount),
  tax_amount         numeric(20, 2) not null check (tax_amount >= 0),
  amount_base        numeric(20, 2) not null check (amount_base >= 0),    -- SDG off 1156
  line_shares        jsonb not null check (jsonb_typeof(line_shares) = 'array'),   -- [{claim_line_id, net, tax, tax_base}]
  supplier_ref       text check (supplier_ref is null or (btrim(supplier_ref) <> '' and char_length(supplier_ref) <= 60)),
  status             text not null default 'posted' check (status in ('posted', 'cancelled')),
  client_request_id  uuid not null,
  request_hash       text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  journal_entry_id   uuid not null,
  purchase_return_id uuid,                                                -- the credit note of an acceptance
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  cancelled_at       timestamptz,
  cancelled_by       uuid,
  cancel_date        date,
  cancel_reason      text check (cancel_reason is null or char_length(cancel_reason) between 1 and 400),
  cancel_request_id  uuid,
  reversal_entry_id  uuid,
  unique (company_id, id),
  unique (company_id, claim_id, line_no),
  constraint purchase_claim_settlements_outcome_rule check ((outcome = 'accepted') = (purchase_return_id is not null)),
  constraint purchase_claim_settlements_status_rule check (case status
    when 'cancelled' then cancelled_at is not null and cancelled_by is not null and cancel_date is not null and cancel_reason is not null and cancel_request_id is not null and reversal_entry_id is not null
    else cancelled_at is null and cancelled_by is null and cancel_date is null and cancel_reason is null and cancel_request_id is null and reversal_entry_id is null end),
  foreign key (company_id, claim_id) references public.purchase_claims (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  -- it names a credit note that names it: this side is judged at the end of the transaction (the other cannot wait: purchase_returns is altered in transactions that write it)
  foreign key (company_id, purchase_return_id) references public.purchase_returns (company_id, id) on delete restrict deferrable initially deferred,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index purchase_claim_settlements_request_uidx on public.purchase_claim_settlements (company_id, client_request_id);
create index purchase_claim_settlements_entry_idx on public.purchase_claim_settlements (company_id, journal_entry_id);
create index purchase_claim_settlements_return_idx on public.purchase_claim_settlements (company_id, purchase_return_id);
create index purchase_claim_settlements_reversal_idx on public.purchase_claim_settlements (company_id, reversal_entry_id);

-- ================================================================ a supplier's credit note for an accepted claim
alter table public.purchase_returns drop constraint purchase_returns_kind_check, drop constraint purchase_returns_status_check;
alter table public.purchase_returns
  add column claim_settlement_id uuid,
  add column freight_amount numeric(20, 2) not null default 0,             -- the part of `total` that is freight and customs (a later part): outside the invoice's own total
  add column reversal_entry_id uuid,
  add column cancelled_at timestamptz,
  add column cancelled_by uuid,
  add column cancel_reason text,
  add column cancel_request_id uuid,
  add constraint purchase_returns_kind_check check (kind in ('goods', 'price_credit', 'claim_credit')),
  add constraint purchase_returns_claim_rule check ((kind = 'claim_credit') = (claim_settlement_id is not null)),
  add constraint purchase_returns_freight_rule check (freight_amount >= 0 and freight_amount <= total and (freight_amount = 0 or kind = 'claim_credit')),
  add constraint purchase_returns_status_check check (case status
    when 'posted' then cancelled_at is null and cancelled_by is null and cancel_reason is null and cancel_request_id is null and reversal_entry_id is null
    when 'cancelled' then kind = 'claim_credit' and cancelled_at is not null and cancelled_by is not null and char_length(cancel_reason) between 1 and 400 and cancel_request_id is not null and reversal_entry_id is not null
    else false end),
  add foreign key (company_id, claim_settlement_id) references public.purchase_claim_settlements (company_id, id) on delete restrict,
  add foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict;
create unique index purchase_returns_settlement_uidx on public.purchase_returns (company_id, claim_settlement_id);
create index purchase_returns_reversal_idx on public.purchase_returns (company_id, reversal_entry_id);
comment on column public.purchase_returns.claim_settlement_id is 'T013: the settlement of a claim this credit note is of; exactly for the kind claim_credit';
drop trigger purchase_returns_guard on public.purchase_returns;
create trigger purchase_returns_guard before update or delete on public.purchase_returns for each row
  execute function private.purchase_document_guard('posted>cancelled', 'status', 'cancelled_at', 'cancelled_by', 'cancel_reason', 'cancel_request_id', 'reversal_entry_id');

-- ================================================================ what never changes
create trigger purchase_claims_guard before update or delete on public.purchase_claims for each row
  execute function private.purchase_document_guard('open>settled,settled>open,open>cancelled,settled>cancelled,open>open', 'status', 'updated_at', 'open_amount', 'open_freight', 'open_tax', 'open_base',
    'cancelled_at', 'cancelled_by', 'cancel_date', 'cancel_reason', 'cancel_request_id', 'reversal_entry_id', 'adjust_entry_id');
create trigger purchase_claim_settlements_guard before update or delete on public.purchase_claim_settlements for each row
  execute function private.purchase_document_guard('posted>cancelled', 'status', 'updated_at', 'cancelled_at', 'cancelled_by', 'cancel_date', 'cancel_reason', 'cancel_request_id', 'reversal_entry_id');
create trigger purchase_claim_lines_guard before update or delete on public.purchase_claim_lines for each row execute function private.purchase_document_guard();
create trigger purchase_cost_spreads_guard before update or delete on public.purchase_cost_spreads for each row execute function private.purchase_document_guard();
create trigger item_value_shifts_guard before update or delete on public.item_value_shifts for each row execute function private.purchase_document_guard();

-- ================================================================ row security, grants, audit
do $$
declare
  t text;
begin
  foreach t in array array['purchase_cost_spreads', 'item_value_shifts', 'purchase_claims', 'purchase_claim_lines', 'purchase_claim_settlements'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()', 'audit_' || t, t);
    execute format('create policy mfa_aal2 on public.%I as restrictive for select to authenticated using ((select private.mfa_satisfied()))', t);
  end loop;
  -- the purchase's own readers, and who posts its returns; always with cost view
  foreach t in array array['purchase_cost_spreads', 'purchase_claims'] loop
    execute format($p$create policy %I on public.%I for select to authenticated
      using ((select private.can_access_branch(company_id, branch_id)) and (select private.has_permission(company_id, 'inventory.cost.view'))
             and ((select private.has_permission(company_id, 'purchases.invoice.post')) or (select private.has_permission(company_id, 'purchases.order.create'))
                  or (select private.has_permission(company_id, 'purchases.return.post'))))$p$, t || '_select', t);
  end loop;
end $$;
create policy item_value_shifts_select on public.item_value_shifts for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)) and (select private.has_permission(company_id, 'inventory.cost.view')));
create policy purchase_claim_lines_select on public.purchase_claim_lines for select to authenticated
  using (exists (select 1 from public.purchase_claims c where c.company_id = purchase_claim_lines.company_id and c.id = purchase_claim_lines.claim_id));
create policy purchase_claim_settlements_select on public.purchase_claim_settlements for select to authenticated
  using (exists (select 1 from public.purchase_claims c where c.company_id = purchase_claim_settlements.company_id and c.id = purchase_claim_settlements.claim_id));
