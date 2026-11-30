-- T002 Task 5: cash boxes and bank accounts, vouchers (receipt / payment / expense / transfer) and exchange-difference
-- settlement (PRD 02, TRD 03 §10-11, database.md §2).
-- Adds public.cash_accounts, public.vouchers, public.voucher_allocations, private.settlement_sources, the RPCs
-- cash_account_upsert / voucher_save_draft / voucher_post / voucher_cancel and the private helpers
-- create_cash_account and allocate_settlement; re-defines next_number (prefixes PAY / EXP / TRF), onboarding_create_company
-- and branch_upsert (same signatures).
-- Decisions (controller amendments A-I of Task 5):
--  A. No fx_diff key: allocate_settlement returns the signed base difference
--     sum(round(amount x rate_pay) - round(amount x rate_doc)) (final review S1: the residual of the base amounts);
--     a receipt from a customer posts a positive difference to fx_gain (4211, credit), a payment to a supplier to
--     fx_loss (5511, debit); a negative difference goes the other way.
--  B. Every cash box / bank account is linked to its own leaf account under 111 / 112 (cash_accounts.account_id). The
--     main branch's SDG box is the existing 1111 ('cash' key). branch_upsert gives every new branch a box
--     "خزينة <branch>" with a branch-level 'cash' mapping. Codes obey code = level; a full group continues in a new
--     3-digit group under 11 («خزائن الفروع» / «حسابات بنكية إضافية»). Accounts are created by direct inserts under the
--     same advisory lock as account_upsert, audited by the same trigger.
--  C. cash_account_upsert (accounting.accounts.manage): create / rename; deactivation only at a zero balance.
--  D. onboarding creates the main box and, with usd_rate, an exchange_rates row.
--  E. voucher_cancel reverses through private.reverse_journal; the voucher journal is source 'voucher' / voucher id.
--  F. A voucher belongs to its (source) box's branch; its lines carry that branch; a transfer posts each side on its own
--     branch and needs both branches in the caller's scope.
--  G. One instant per voucher (clock_timestamp) -> current_rate; expense categories are active leaf expense accounts.
--  H. attachment_path must start with '<company_id>/' (the path string is validated only; no bucket here).
--  I. Drafts keep their allocations as jsonb (vouchers.draft_allocations); voucher_allocations rows exist only for posted
--     vouchers and never change; posted vouchers are immutable (guard); draft -> posted -> cancelled.
-- Registry: private.settlement_sources maps a document type to the relation holding such documents (columns id,
-- company_id, party_id, currency, exchange_rate). T004 / T005 register their invoice tables; tests register a fake one.
-- Known limits for T004 / T005: parties and documents are not validated against party tables here (uuid only), and the
-- outstanding balance of a document is theirs to track.

-- ================================================================ next_number: prefixes of the voucher types
create or replace function private.next_number(p_company uuid, p_branch uuid, p_doc_type text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_code text;
  v_prefix text;
  v_n bigint;
begin
  select b.code into v_code
    from public.branches b
   where b.company_id = p_company and b.id = p_branch;
  if v_code is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  insert into public.document_sequences (company_id, branch_id, doc_type, prefix)
  values (p_company, p_branch, p_doc_type,
          case p_doc_type
            when 'sales_invoice'    then 'INV'
            when 'sales_return'     then 'RET'
            when 'receipt'          then 'RCV'
            when 'payment'          then 'PAY'
            when 'expense'          then 'EXP'
            when 'transfer'         then 'TRF'
            when 'journal'          then 'JV'
            when 'purchase_invoice' then 'PUR'
            else upper(p_doc_type)
          end)
  on conflict (company_id, branch_id, doc_type) do nothing;

  update public.document_sequences s
     set next_value = s.next_value + 1
   where s.company_id = p_company and s.branch_id = p_branch and s.doc_type = p_doc_type
  returning s.prefix, s.next_value - 1 into v_prefix, v_n;

  return v_prefix || '-' || v_code || '-' || lpad(v_n::text, greatest(6, length(v_n::text)), '0');
end $$;
revoke execute on function private.next_number(uuid, uuid, text) from public, anon, authenticated;

-- ================================================================ cash_accounts
create table public.cash_accounts (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  branch_id  uuid not null,
  account_id uuid not null,
  kind       text not null check (kind in ('cash', 'bank')),
  name       text not null check (btrim(name) <> '' and char_length(name) <= 120),
  currency   text not null check (currency in ('SDG', 'USD')),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),          -- target of the composite FKs from vouchers
  unique (company_id, account_id),  -- one box per GL account
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, account_id) references public.accounts (company_id, id) on delete restrict
);
create index cash_accounts_branch_idx on public.cash_accounts (company_id, branch_id);

-- ================================================================ vouchers
create table public.vouchers (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  type              text not null check (type in ('receipt', 'payment', 'transfer', 'expense')),
  number            text,
  voucher_date      date not null,
  status            text not null default 'draft' check (status in ('draft', 'posted', 'cancelled')),
  cash_account_id   uuid not null,   -- the box the money leaves (payment, expense, transfer) or enters (receipt)
  to_cash_account_id uuid,           -- transfer destination
  counter_account_id uuid,           -- expense category, or the other side of a party-less receipt / payment
  party_type        text check (party_type in ('customer', 'supplier', 'employee')),
  party_id          uuid,
  currency          text not null check (currency in ('SDG', 'USD')),  -- the box currency
  exchange_rate     numeric(20, 8) check (exchange_rate > 0),           -- null for a USD draft until it is posted
  amount            numeric(20, 4) not null check (amount > 0),         -- in the box currency
  amount_base       numeric(20, 4) check (amount_base > 0),             -- SDG, set at posting
  reference         text check (char_length(reference) <= 120),         -- e.g. a bank transaction number
  notes             text check (char_length(notes) <= 500),
  attachment_path   text check (char_length(attachment_path) <= 500),
  draft_allocations jsonb,
  journal_entry_id  uuid,
  reversal_entry_id uuid,
  posted_at         timestamptz,
  posted_by         uuid,
  cancel_reason     text check (char_length(cancel_reason) <= 400),
  cancelled_at      timestamptz,
  cancelled_by      uuid,
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  unique (company_id, id),  -- target of voucher_allocations' composite FK
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, cash_account_id) references public.cash_accounts (company_id, id) on delete restrict,
  foreign key (company_id, to_cash_account_id) references public.cash_accounts (company_id, id) on delete restrict,
  foreign key (company_id, counter_account_id) references public.accounts (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  check ((party_type is null) = (party_id is null)),
  check (type <> 'expense' or (counter_account_id is not null and party_id is null and to_cash_account_id is null)),
  check (type <> 'transfer' or (to_cash_account_id is not null and to_cash_account_id <> cash_account_id
                                and counter_account_id is null and party_id is null)),
  check (type not in ('receipt', 'payment')
         or (to_cash_account_id is null and ((party_id is null) <> (counter_account_id is null)))),
  check (status = 'cancelled' or (status = 'draft') = (number is null)),
  check (status <> 'posted' or (journal_entry_id is not null and amount_base is not null
                                and exchange_rate is not null and posted_at is not null)),
  check (status = 'draft' or draft_allocations is null),
  check ((status = 'cancelled') = (cancelled_at is not null))
);
create unique index vouchers_number_uq on public.vouchers (company_id, number) where number is not null;
create index vouchers_branch_date_idx on public.vouchers (company_id, branch_id, voucher_date);
create index vouchers_cash_idx on public.vouchers (company_id, cash_account_id);
create index vouchers_to_cash_idx on public.vouchers (company_id, to_cash_account_id);
create index vouchers_counter_idx on public.vouchers (company_id, counter_account_id);
create index vouchers_entry_idx on public.vouchers (company_id, journal_entry_id);
create index vouchers_reversal_idx on public.vouchers (company_id, reversal_entry_id);
create index vouchers_party_idx on public.vouchers (company_id, party_type, party_id) where party_id is not null;

-- ================================================================ voucher_allocations
-- One row per settled document of a POSTED voucher (amount in the document / voucher currency).
create table public.voucher_allocations (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  voucher_id    uuid not null,
  branch_id     uuid not null,
  document_type text not null check (document_type ~ '^[a-z][a-z_]{0,39}$'),
  document_id   uuid not null,
  currency      text not null check (currency in ('SDG', 'USD')),  -- the DOCUMENT currency
  amount        numeric(20, 4) not null check (amount > 0),         -- in the document currency
  rate_doc      numeric(20, 8) not null check (rate_doc > 0),       -- the document's own rate
  rate_pay      numeric(20, 8) not null check (rate_pay > 0),       -- the rate of the voucher for that currency
  amount_base   numeric(20, 4) not null,                 -- amount x rate_pay, SDG
  fx_diff_base  numeric(20, 4) not null default 0,       -- round(amount x rate_pay) - round(amount x rate_doc), SDG, signed
  created_at    timestamptz not null default now(),
  unique (company_id, voucher_id, document_type, document_id),
  foreign key (company_id, voucher_id) references public.vouchers (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index voucher_allocations_branch_idx on public.voucher_allocations (company_id, branch_id);
create index voucher_allocations_document_idx on public.voucher_allocations (company_id, document_type, document_id);

-- ================================================================ registry of settleable document types
-- Contract of a registered document relation (T004 / T005 register their invoice tables here):
--   id, company_id, party_id (customer or supplier, per party_type), currency ('SDG'|'USD'), exchange_rate (the rate the
--   document was booked at), total (the document total in ITS currency) and is_open (false = posted-and-closed, cancelled
--   or draft: nothing may be allocated). allocate_settlement locks the document row, refuses over-allocation against
--   total (exceeds_open) and sums what is already settled with private.document_allocated (POSTED vouchers only).
create table private.settlement_sources (
  document_type text primary key check (document_type ~ '^[a-z][a-z_]{0,39}$'),
  relation      regclass not null,
  party_type    text not null check (party_type in ('customer', 'supplier'))
);
revoke all on private.settlement_sources from public, anon, authenticated;

-- ================================================================ RLS, grants, audit
alter table public.cash_accounts enable row level security;
alter table public.vouchers enable row level security;
alter table public.voucher_allocations enable row level security;
alter table public.cash_accounts force row level security;
alter table public.vouchers force row level security;
alter table public.voucher_allocations force row level security;

revoke all on public.cash_accounts, public.vouchers, public.voucher_allocations from public, anon, authenticated;
grant select on public.cash_accounts, public.vouchers, public.voucher_allocations to authenticated;

-- cash_accounts: branch scope only. A box row holds no amount (balances come from journal_lines), and the expense
-- screen of a branch manager («دفعت مصروف», cash.expense.post) and the voucher / cash screens pick boxes from it.
create policy cash_accounts_select on public.cash_accounts
  for select to authenticated using ((select private.can_access_branch(company_id, branch_id)));
-- Final review I1: vouchers and their allocations are financial documents (TRD 01 §5 sensitive tables): branch scope AND
-- a permission that works with them (cash.vouchers.post, cash.expense.post or reports.profit.view). A transfer is also
-- visible at its destination box's branch (its second side is posted there).
create policy vouchers_select on public.vouchers
  for select to authenticated using (
    ((select private.has_permission(company_id, 'cash.vouchers.post'))
     or (select private.has_permission(company_id, 'cash.expense.post'))
     or (select private.has_permission(company_id, 'reports.profit.view')))
    and ((select private.can_access_branch(company_id, branch_id))
         or exists (select 1 from public.cash_accounts d
                     where d.company_id = vouchers.company_id and d.id = vouchers.to_cash_account_id
                       and private.can_access_branch(d.company_id, d.branch_id))));
create policy voucher_allocations_select on public.voucher_allocations
  for select to authenticated using (
    ((select private.has_permission(company_id, 'cash.vouchers.post'))
     or (select private.has_permission(company_id, 'cash.expense.post'))
     or (select private.has_permission(company_id, 'reports.profit.view')))
    and (select private.can_access_branch(company_id, branch_id)));

create trigger audit_cash_accounts after insert or update or delete on public.cash_accounts
  for each row execute function private.audit_trigger();
create trigger audit_vouchers after insert or update or delete on public.vouchers
  for each row execute function private.audit_trigger();
create trigger audit_voucher_allocations after insert or update or delete on public.voucher_allocations
  for each row execute function private.audit_trigger();

-- ================================================================ private.voucher_guard
-- A draft changes freely (and moves forward); a posted voucher may only become 'cancelled' (cancel columns and the
-- update stamp change, nothing else); a cancelled voucher is final; allocation rows never change.
create or replace function private.voucher_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_table_name = 'vouchers' then
    if old.status = 'draft' then
      if tg_op = 'DELETE' then
        return old;
      end if;
      return new;
    end if;
    if tg_op = 'UPDATE' and old.status = 'posted' and new.status = 'cancelled'
       and (to_jsonb(new) - array['status', 'cancel_reason', 'cancelled_at', 'cancelled_by', 'reversal_entry_id', 'updated_at', 'updated_by'])
           = (to_jsonb(old) - array['status', 'cancel_reason', 'cancelled_at', 'cancelled_by', 'reversal_entry_id', 'updated_at', 'updated_by']) then
      return new;
    end if;
  end if;
  raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
    detail = jsonb_build_object('table', tg_table_name, 'reason', 'posted_is_immutable')::text;
end $$;

create trigger vouchers_guard before update or delete on public.vouchers
  for each row execute function private.voucher_guard();
create trigger voucher_allocations_guard before update or delete on public.voucher_allocations
  for each row execute function private.voucher_guard();
revoke execute on function private.voucher_guard() from public, anon, authenticated;

-- ================================================================ private.create_cash_account
-- Creates the leaf account of a new box under group 111 (cash) or 112 (bank) with the next free code (code = level),
-- opening an overflow group under 11 when the group has no free digit, then the cash_accounts row, and (p_map) the
-- branch-level 'cash' mapping. Same advisory lock as account_upsert; the account insert is audited by its trigger.
-- The caller authorizes. Returns the cash_accounts id.
create or replace function private.create_cash_account(
  p_company uuid, p_branch uuid, p_kind text, p_currency text, p_name_ar text, p_name_en text, p_map boolean)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_root public.accounts%rowtype;
  v_top public.accounts%rowtype;
  v_over_ar constant text := case when p_kind = 'bank' then 'حسابات بنكية إضافية' else 'خزائن الفروع' end;
  v_over_en constant text := case when p_kind = 'bank' then 'Additional Bank Accounts' else 'Branch Cash Boxes' end;
  v_gid uuid;
  v_gcode text;
  v_digit int;
  v_acc uuid := gen_random_uuid();
  v_box uuid := gen_random_uuid();
begin
  perform pg_advisory_xact_lock(hashtextextended('accounts:' || p_company::text, 0));

  select * into v_root from public.accounts a
   where a.company_id = p_company and a.code = case when p_kind = 'bank' then '112' else '111' end and a.is_group;
  if not found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'chart', 'code', 'missing_group')))::text;
  end if;

  -- the root group first, then the overflow groups under its parent, lowest code first
  for v_gid, v_gcode in
    select g.id, g.code from public.accounts g
     where g.company_id = p_company
       and (g.id = v_root.id
            or (g.parent_id = v_root.parent_id and g.is_group and g.name_ar = v_over_ar))
     order by (g.id <> v_root.id), g.code
  loop
    select min(d.n) into v_digit from generate_series(1, 9) d(n)
     where not exists (select 1 from public.accounts c where c.company_id = p_company and c.code = v_gcode || d.n::text);
    exit when v_digit is not null;
  end loop;

  if v_digit is null then
    select * into v_top from public.accounts a where a.company_id = p_company and a.id = v_root.parent_id;
    select min(d.n) into v_digit from generate_series(1, 9) d(n)
     where not exists (select 1 from public.accounts c where c.company_id = p_company and c.code = v_top.code || d.n::text);
    if v_digit is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'chart', 'code', 'no_free_code')))::text;
    end if;
    v_gid := gen_random_uuid();
    v_gcode := v_top.code || v_digit::text;
    insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, currency, normal_balance, created_by)
    values (v_gid, p_company, v_top.id, v_gcode, v_over_ar, v_over_en, 'asset', true, 'SDG', 'debit', auth.uid());
    v_digit := 1;
  end if;

  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, currency, normal_balance, created_by)
  values (v_acc, p_company, v_gid, v_gcode || v_digit::text, p_name_ar, p_name_en, 'asset', false, p_currency, 'debit', auth.uid());

  insert into public.cash_accounts (id, company_id, branch_id, account_id, kind, name, currency, created_by)
  values (v_box, p_company, p_branch, v_acc, p_kind, p_name_ar, p_currency, auth.uid());

  if p_map then
    insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
    values (p_company, p_branch, 'cash', v_acc, auth.uid());
  end if;
  return v_box;
end $$;
revoke execute on function private.create_cash_account(uuid, uuid, text, text, text, text, boolean) from public, anon, authenticated;

-- ================================================================ cash_account_upsert
-- p_cash_account: {id?, kind 'cash'|'bank', branch_id, currency 'SDG'|'USD' (default SDG), name, name_en?, is_active?}.
-- Create: also creates the linked leaf account. Update: rename (name, name_en) and (de)activate; kind, branch and
-- currency never change. Deactivation needs a zero balance (SDG and, for a USD box, dollars) => IN_USE {reason: balance}.
create or replace function public.cash_account_upsert(p_company_id uuid, p_cash_account jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.cash_accounts%rowtype;
  v_kind text;
  v_branch uuid;
  v_currency text;
  v_name text;
  v_name_en text;
  v_active boolean;
  v_b_active boolean;
  v_box uuid;
  v_base numeric;
  v_cur_bal numeric;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  if p_cash_account is null or jsonb_typeof(p_cash_account) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_cash_account -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_cash_account -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_cash_account ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.cash_accounts c where c.company_id = p_company_id and c.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'accounting.accounts.manage', v_cur.branch_id);
  end if;

  -- kind
  if coalesce(jsonb_typeof(p_cash_account -> 'kind'), 'null') <> 'null' or v_id is null then
    if jsonb_typeof(p_cash_account -> 'kind') = 'string' and (p_cash_account ->> 'kind') in ('cash', 'bank') then
      v_kind := p_cash_account ->> 'kind';
      if v_id is not null and v_kind <> v_cur.kind then
        v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'immutable');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  -- currency
  if coalesce(jsonb_typeof(p_cash_account -> 'currency'), 'null') <> 'null' then
    if jsonb_typeof(p_cash_account -> 'currency') = 'string' and (p_cash_account ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_cash_account ->> 'currency';
      if v_id is not null and v_currency <> v_cur.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'immutable');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  v_currency := coalesce(v_currency, v_cur.currency, 'SDG');
  -- name
  if coalesce(jsonb_typeof(p_cash_account -> 'name'), 'null') <> 'null' or v_id is null then
    if jsonb_typeof(p_cash_account -> 'name') = 'string' then
      v_name := btrim(p_cash_account ->> 'name');
    end if;
    if v_name is null or v_name = '' or char_length(v_name) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if p_cash_account ? 'name_en' then
    if jsonb_typeof(p_cash_account -> 'name_en') = 'string' and char_length(p_cash_account ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_cash_account ->> 'name_en'), '');
    elsif jsonb_typeof(p_cash_account -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_cash_account -> 'is_active'), 'null') <> 'null' then
    if jsonb_typeof(p_cash_account -> 'is_active') = 'boolean' then
      v_active := (p_cash_account ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- branch: required on create, immutable afterwards
  if v_id is null then
    begin
      if jsonb_typeof(p_cash_account -> 'branch_id') is distinct from 'string' then raise exception 'x'; end if;
      v_branch := (p_cash_account ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  elsif coalesce(jsonb_typeof(p_cash_account -> 'branch_id'), 'null') <> 'null' then
    if jsonb_typeof(p_cash_account -> 'branch_id') = 'string' and (p_cash_account ->> 'branch_id') = v_cur.branch_id::text then
      null;
    else
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'immutable');
    end if;
  end if;

  if jsonb_array_length(v_errors) = 0 and v_id is null then
    select b.is_active into v_b_active from public.branches b where b.company_id = p_company_id and b.id = v_branch;
    if v_b_active is null then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
    else
      perform private.authorize(p_company_id, 'accounting.accounts.manage', v_branch);
      if not v_b_active then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive');
      end if;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    v_box := private.create_cash_account(p_company_id, v_branch, v_kind, v_currency, v_name, v_name_en, false);
    v_id := v_box;
  else
    if v_active is false and v_cur.is_active then
      select coalesce(sum(l.debit - l.credit), 0),
             coalesce(sum(case when l.debit > 0 then l.amount_currency else -l.amount_currency end), 0)
        into v_base, v_cur_bal
        from public.journal_lines l where l.company_id = p_company_id and l.account_id = v_cur.account_id;
      if v_base <> 0 or v_cur_bal <> 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'balance')::text;
      end if;
    end if;
    update public.cash_accounts c
       set name = coalesce(v_name, c.name), is_active = coalesce(v_active, c.is_active),
           updated_at = now(), updated_by = auth.uid()
     where c.company_id = p_company_id and c.id = v_id;
    if v_name is not null or p_cash_account ? 'name_en' then
      update public.accounts a
         set name_ar = coalesce(v_name, a.name_ar),
             name_en = case when p_cash_account ? 'name_en' then v_name_en else a.name_en end,
             updated_at = now(), updated_by = auth.uid()
       where a.company_id = p_company_id and a.id = v_cur.account_id;
    end if;
  end if;

  return jsonb_build_object('id', v_id,
    'account_id', (select c.account_id from public.cash_accounts c where c.company_id = p_company_id and c.id = v_id));
end $$;

-- ================================================================ private.document_allocated
-- What posted vouchers have settled of a document, in the document's currency. Draft and cancelled vouchers do not
-- count: cancelling a voucher releases its allocations. T004 / T005 use it for open balances.
create or replace function private.document_allocated(p_company uuid, p_document_type text, p_document_id uuid)
returns numeric
language sql stable security definer set search_path = ''
as $$
  select coalesce(sum(a.amount), 0)
    from public.voucher_allocations a
    join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
   where a.company_id = p_company and a.document_type = p_document_type and a.document_id = p_document_id
     and v.status = 'posted'
$$;
revoke execute on function private.document_allocated(uuid, text, uuid) from public, anon, authenticated;

-- ================================================================ private.allocate_settlement
-- Settles documents with a voucher (called by voucher_post and, later, by T004 collections / T005 payments).
-- p_allocations: [{document_type, document_id, amount}], amount in the DOCUMENT currency. The voucher (and its box) may
-- be SDG for an SDG or USD document, or USD for a USD document. rate_pay of a USD document is the voucher's USD rate: its
-- exchange_rate when the voucher is USD, else current_rate at p_at (the one instant of the voucher). For each:
-- fx_diff_base = round_money(amount x rate_pay) - round_money(amount x rate_doc) (the residual of the base amounts);
-- writes voucher_allocations and returns the signed SUM. Documents are processed (and locked) sorted by type and id.
-- A positive sum means the money is worth more SDG than the documents were booked at: a gain for a receipt from a
-- customer, a loss for a payment to a supplier (the caller picks fx_gain / fx_loss). Only a customer receipt or a
-- supplier payment settles. The document row is locked; over-allocation => exceeds_open.
-- Cap: the allocations converted to the voucher currency (USD doc from an SDG voucher: round_money(sum x rate_pay)) may
-- not exceed the voucher amount (exceeds_amount).
-- Errors: VALIDATION_FAILED {field: allocations, code, line, document_id?}: invalid | unknown_document_type |
-- party_mismatch | not_found | currency_mismatch | not_open | exceeds_open | exceeds_amount | not_allowed.
create or replace function private.allocate_settlement(p_company uuid, p_voucher uuid, p_allocations jsonb,
                                                       p_at timestamptz default null)
returns numeric
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_at timestamptz := coalesce(p_at, clock_timestamp());
  v_errors jsonb := '[]'::jsonb;
  a jsonb;
  v_i int := 0;
  v_dtype text;
  v_did uuid;
  v_amt numeric;
  v_src private.settlement_sources%rowtype;
  d_cur text;
  d_rate numeric;
  d_party uuid;
  d_total numeric;
  d_open boolean;
  v_usd_rate numeric;
  v_rate_pay numeric;
  v_total numeric := 0;
  v_susd numeric := 0;
  v_ssdg numeric := 0;
  v_seen text[] := '{}';
  v_diff numeric;
begin
  select * into v from public.vouchers x where x.company_id = p_company and x.id = p_voucher;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if not ((v.type = 'receipt' and v.party_type = 'customer') or (v.type = 'payment' and v.party_type = 'supplier'))
     or v.exchange_rate is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'allocations', 'code', 'not_allowed')))::text;
  end if;
  if p_allocations is null or jsonb_typeof(p_allocations) <> 'array' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'allocations', 'code', 'invalid')))::text;
  end if;
  if v.currency = 'USD' then
    v_usd_rate := v.exchange_rate;
  end if;

  -- documents are locked in one deterministic order (type, id) whatever the order of the list, so two vouchers settling
  -- the same documents cannot deadlock (final review S1); errors keep the line number of the input list
  for a, v_i in
    select e, n::int from jsonb_array_elements(p_allocations) with ordinality t(e, n)
     order by (case when jsonb_typeof(e) = 'object' then e ->> 'document_type' end),
              lower(case when jsonb_typeof(e) = 'object' then e ->> 'document_id' end), n
  loop
    v_dtype := null; v_did := null; v_amt := null; d_cur := null; d_rate := null; d_party := null;
    d_total := null; d_open := null;
    begin
      if jsonb_typeof(a) <> 'object' or jsonb_typeof(a -> 'document_type') is distinct from 'string'
         or jsonb_typeof(a -> 'document_id') is distinct from 'string' or jsonb_typeof(a -> 'amount') is distinct from 'number' then
        raise exception 'x';
      end if;
      v_dtype := a ->> 'document_type';
      v_did := (a ->> 'document_id')::uuid;
      v_amt := (a ->> 'amount')::numeric;
      if v_amt <= 0 or v_amt <> round(v_amt, 4) or v_amt >= 1000000000000
         or (v_dtype || ':' || v_did::text) = any (v_seen) then
        raise exception 'x';
      end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid', 'line', v_i);
      continue;
    end;
    v_seen := v_seen || (v_dtype || ':' || v_did::text);

    select * into v_src from private.settlement_sources s where s.document_type = v_dtype;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'unknown_document_type', 'line', v_i);
      continue;
    elsif v_src.party_type <> v.party_type then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
      continue;
    end if;

    execute format('select d.currency, d.exchange_rate, d.party_id, d.total, d.is_open from %s d '
                   'where d.company_id = $1 and d.id = $2 for update', v_src.relation)
      into d_cur, d_rate, d_party, d_total, d_open using p_company, v_did;
    if d_cur is null then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_found', 'line', v_i);
      continue;
    elsif d_party is distinct from v.party_id then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
      continue;
    elsif not (d_cur = v.currency or (d_cur = 'USD' and v.currency = 'SDG')) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'currency_mismatch', 'line', v_i);
      continue;
    elsif not coalesce(d_open, false) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_open', 'line', v_i, 'document_id', v_did);
      continue;
    elsif private.document_allocated(p_company, v_dtype, v_did) + v_amt > d_total then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'line', v_i, 'document_id', v_did);
      continue;
    end if;

    if d_cur = 'SDG' then
      v_rate_pay := 1;
      v_ssdg := v_ssdg + v_amt;
    else
      if v_usd_rate is null then
        v_usd_rate := private.current_rate(p_company, 'USD', v_at);
      end if;
      v_rate_pay := v_usd_rate;
      v_susd := v_susd + v_amt;
    end if;
    -- the residual of the two base amounts (final review S1): what the document was booked at (amount x rate_doc) plus
    -- this difference is exactly what the settlement brings in (amount x rate_pay), so no 0.01 is left on the party
    v_diff := private.round_money(v_amt * v_rate_pay) - private.round_money(v_amt * d_rate);
    insert into public.voucher_allocations (company_id, voucher_id, branch_id, document_type, document_id, currency, amount,
                                            rate_doc, rate_pay, amount_base, fx_diff_base)
    values (p_company, p_voucher, v.branch_id, v_dtype, v_did, d_cur, v_amt, d_rate, v_rate_pay,
            private.round_money(v_amt * v_rate_pay), v_diff);
    v_total := v_total + v_diff;
  end loop;

  if jsonb_array_length(v_errors) = 0
     and (case when v.currency = 'SDG' then coalesce(private.round_money(v_susd * v_usd_rate), 0) + v_ssdg else v_susd end) > v.amount then
    v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  return v_total;
end $$;
revoke execute on function private.allocate_settlement(uuid, uuid, jsonb, timestamptz) from public, anon, authenticated;

-- ================================================================ voucher_save_draft
-- p_voucher: {id?, type, voucher_date? 'YYYY-MM-DD' (default today, company time zone), cash_account_id, amount (box
-- currency), reference?, notes? (note), attachment_path?,
--   expense:  category_account_id
--   transfer: to_cash_account_id (same currency, another box)
--   receipt / payment: party_type + party_id (customer | supplier | employee) [+ allocations] OR counter_account_id}.
-- The voucher belongs to the branch of cash_account_id. Permission: cash.expense.post for an expense, else
-- cash.vouchers.post, at EVERY branch the voucher touches (both boxes of a transfer, and an existing draft's own).
create or replace function public.voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_type text;
  v_perm text;
  v_id uuid;
  v_cur public.vouchers%rowtype;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_cash_id uuid;
  v_to_id uuid;
  v_counter uuid;
  v_cfield text;
  v_acc public.accounts%rowtype;
  v_ptype text;
  v_pid uuid;
  v_amount numeric;
  v_date date;
  v_ref text;
  v_notes text;
  v_att text;
  v_allocs jsonb := null;
  v_a jsonb;
  v_i int := 0;
  v_sum numeric := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_did uuid;
  v_aamt numeric;
  v_old_to uuid;
  v_currency text;
  v_has_party boolean;
begin
  -- the type chooses the permission
  if p_voucher is not null and jsonb_typeof(p_voucher) = 'object' and jsonb_typeof(p_voucher -> 'type') = 'string'
     and (p_voucher ->> 'type') in ('receipt', 'payment', 'transfer', 'expense') then
    v_type := p_voucher ->> 'type';
  end if;
  v_perm := case when v_type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm);

  if p_voucher is null or jsonb_typeof(p_voucher) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'voucher', 'code', 'invalid')))::text;
  end if;
  if v_type is null then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
  end if;

  -- an existing draft: lock it, the caller must cover its branches, it must still be a draft, its type is fixed
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_voucher ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
    if v_cur.to_cash_account_id is not null then
      select c.branch_id into v_old_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
      perform private.authorize(p_company_id, 'cash.vouchers.post', v_old_to);
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    if v_type is not null and v_type <> v_cur.type then
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
    end if;
  end if;

  -- the boxes (scope is checked the moment a box is found)
  if coalesce(jsonb_typeof(p_voucher -> 'cash_account_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_voucher -> 'cash_account_id') <> 'string' then raise exception 'x'; end if;
      v_cash_id := (p_voucher ->> 'cash_account_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    end;
  end if;
  if v_cash_id is not null then
    select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cash_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      v_cash_id := null;
    else
      perform private.authorize(p_company_id, v_perm, v_cash.branch_id);
      if not v_cash.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
      end if;
    end if;
  end if;

  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_voucher -> 'to_cash_account_id') <> 'string' then raise exception 'x'; end if;
        v_to_id := (p_voucher ->> 'to_cash_account_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'invalid');
      end;
    end if;
    if v_to_id is not null then
      select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_to_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_found');
        v_to_id := null;
      else
        perform private.authorize(p_company_id, v_perm, v_to.branch_id);
        if v_to.id = v_cash_id then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'same_account');
        elsif v_cash_id is not null and v_to.currency <> v_cash.currency then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'currency_mismatch');
        elsif not v_to.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive');
        end if;
      end if;
    end if;
  elsif coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') <> 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_allowed');
  end if;
  v_currency := v_cash.currency;

  -- amount (JSON number, > 0; SDG 2 decimals, USD 4)
  if coalesce(jsonb_typeof(p_voucher -> 'amount'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
  elsif jsonb_typeof(p_voucher -> 'amount') <> 'number' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
  else
    v_amount := (p_voucher ->> 'amount')::numeric;
    if v_amount <= 0 or v_amount >= 1000000000000
       or (v_currency is not null and v_amount <> round(v_amount, case when v_currency = 'SDG' then 2 else 4 end)) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
      v_amount := null;
    end if;
  end if;

  -- date
  if coalesce(jsonb_typeof(p_voucher -> 'voucher_date'), 'null') = 'null' then
    select coalesce(v_cur.voucher_date, (now() at time zone c.timezone)::date) into v_date
      from public.companies c where c.id = p_company_id;
  else
    begin
      if jsonb_typeof(p_voucher -> 'voucher_date') <> 'string' or (p_voucher ->> 'voucher_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_voucher ->> 'voucher_date')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'voucher_date', 'code', 'invalid');
    end;
  end if;

  -- texts
  if coalesce(jsonb_typeof(p_voucher -> 'reference'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'reference') = 'string' and char_length(btrim(p_voucher ->> 'reference')) <= 120 then
      v_ref := nullif(btrim(p_voucher ->> 'reference'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_voucher -> 'notes'), 'null') <> 'null' or coalesce(jsonb_typeof(p_voucher -> 'note'), 'null') <> 'null' then
    if jsonb_typeof(coalesce(p_voucher -> 'notes', p_voucher -> 'note')) = 'string'
       and char_length(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note'))) <= 500 then
      v_notes := nullif(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note')), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  -- attachment: a path inside the company's own storage prefix (the string only; no bucket is touched here)
  if coalesce(jsonb_typeof(p_voucher -> 'attachment_path'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'attachment_path') = 'string'
       and char_length(p_voucher ->> 'attachment_path') <= 500
       and (p_voucher ->> 'attachment_path') like (p_company_id::text || '/_%')
       and (p_voucher ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
      v_att := p_voucher ->> 'attachment_path';
    else
      v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
    end if;
  end if;

  -- party
  v_has_party := coalesce(jsonb_typeof(p_voucher -> 'party_type'), 'null') <> 'null'
              or coalesce(jsonb_typeof(p_voucher -> 'party_id'), 'null') <> 'null';
  if v_has_party then
    if v_type in ('expense', 'transfer') then
      v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'not_allowed');
    else
      begin
        if jsonb_typeof(p_voucher -> 'party_type') is distinct from 'string'
           or (p_voucher ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(p_voucher -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := p_voucher ->> 'party_type';
        v_pid := (p_voucher ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'invalid');
      end;
    end if;
  end if;

  -- the counter account: an expense category, or the other side of a party-less receipt / payment
  v_cfield := case when v_type = 'expense' then 'category_account_id' else 'counter_account_id' end;
  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'counter_account_id'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed');
    end if;
  elsif v_type is not null then
    if coalesce(jsonb_typeof(p_voucher -> v_cfield), 'null') = 'null' then
      if v_type = 'expense' or not v_has_party then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'required');
      end if;
    elsif v_has_party and v_type <> 'expense' then
      v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'conflict');
    else
      begin
        if jsonb_typeof(p_voucher -> v_cfield) <> 'string' then raise exception 'x'; end if;
        v_counter := (p_voucher ->> v_cfield)::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'invalid');
      end;
      if v_counter is not null then
        select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_counter;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_found');
          v_counter := null;
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'group');
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'inactive');
        elsif v_type = 'expense' and v_acc.type <> 'expense' then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_expense');
        elsif v_type = 'expense' and v_acc.system_key is not null then
          -- final review S2: never an engine account (fx_loss 5511, cogs 5111, salaries 5211, ...)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        elsif v_type <> 'expense' and (v_acc.system_key is not null
              or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id)) then
          -- never a box / bank account (it would move another branch's cash) nor a system account (control accounts)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        end if;
      end if;
    end if;
  end if;

  -- allocations: only a customer receipt or a supplier payment settles documents (existence is checked at posting)
  if coalesce(jsonb_typeof(p_voucher -> 'allocations'), 'null') <> 'null' then
    if not ((v_type = 'receipt' and v_ptype = 'customer') or (v_type = 'payment' and v_ptype = 'supplier')) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_allowed');
    elsif jsonb_typeof(p_voucher -> 'allocations') <> 'array' then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
    else
      v_allocs := '[]'::jsonb;
      for v_a in select e from jsonb_array_elements(p_voucher -> 'allocations') e loop
        v_i := v_i + 1;
        begin
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'document_type') is distinct from 'string'
             or jsonb_typeof(v_a -> 'document_id') is distinct from 'string' or jsonb_typeof(v_a -> 'amount') is distinct from 'number' then
            raise exception 'x';
          end if;
          v_dtype := v_a ->> 'document_type';
          v_did := (v_a ->> 'document_id')::uuid;
          v_aamt := (v_a ->> 'amount')::numeric;
          if v_aamt <= 0 or v_aamt <> round(v_aamt, 4) or v_aamt >= 1000000000000
             or (v_dtype || ':' || v_did::text) = any (v_seen) then
            raise exception 'x';
          end if;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid', 'line', v_i);
          continue;
        end;
        v_seen := v_seen || (v_dtype || ':' || v_did::text);
        if not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'unknown_document_type', 'line', v_i);
          continue;
        elsif not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype and s.party_type = v_ptype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
          continue;
        end if;
        v_sum := v_sum + v_aamt;
        v_allocs := v_allocs || jsonb_build_object('document_type', v_dtype, 'document_id', v_did, 'amount', v_aamt);
      end loop;
      if jsonb_array_length(v_allocs) = 0 then
        v_allocs := null;
      end if;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, to_cash_account_id,
                                 counter_account_id, party_type, party_id, currency, exchange_rate, amount, reference, notes,
                                 attachment_path, draft_allocations, created_by)
    values (v_id, p_company_id, v_cash.branch_id, v_type, 'draft', v_date, v_cash.id, v_to_id, v_counter, v_ptype, v_pid,
            v_cash.currency, case when v_cash.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att, v_allocs, auth.uid());
  else
    update public.vouchers v
       set branch_id = v_cash.branch_id, voucher_date = v_date, cash_account_id = v_cash.id, to_cash_account_id = v_to_id,
           counter_account_id = v_counter, party_type = v_ptype, party_id = v_pid, currency = v_cash.currency,
           exchange_rate = case when v_cash.currency = 'SDG' then 1 end, amount = v_amount, reference = v_ref, notes = v_notes,
           attachment_path = v_att, draft_allocations = v_allocs, updated_at = now(), updated_by = auth.uid()
     where v.company_id = p_company_id and v.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

-- ================================================================ voucher_post
-- Posts a draft: one journal entry (source 'voucher'), the settlement of its allocations and its number. The rate of a
-- USD voucher is the rate in force at one instant read here (G). Warnings: RATE_STALE (rate older than 24 hours).
-- Lines (debits first): receipt  Dr box / Cr party account or counter account;  payment  Dr party or counter / Cr box;
-- expense  Dr category / Cr box;  transfer  Dr destination box (its branch) / Cr source box (its branch).
-- With a settlement the party line is booked at the documents' own value (SDG) and the difference D goes to fx_gain /
-- fx_loss: receipt D>0 gain, payment D>0 loss (A).
create or replace function public.voucher_post(p_company_id uuid, p_voucher_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_to_branch uuid;
  v_at timestamptz;
  v_rate numeric;
  v_base numeric;
  v_d numeric := 0;
  v_cat_type text;
  v_acc public.accounts%rowtype;
  v_key text;
  v_all jsonb;
  v_final jsonb;
  v_party jsonb;
  v_plines jsonb;
  v_pside text;
  v_susd numeric := 0;
  v_rpay numeric;
  v_usd_base numeric;
  v_cashline jsonb;
  v_desc text;
  v_entry uuid;
  v_number text;
  v_warnings jsonb := '[]'::jsonb;
  v_age int;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;
  if v.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;

  -- state may have changed since the draft was saved
  select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v.cash_account_id;
  if not v_cash.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account_id', 'code', 'inactive')))::text;
  end if;
  if v.to_cash_account_id is not null then
    select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    if not v_to.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive')))::text;
    end if;
  end if;
  if v.counter_account_id is not null and v.type <> 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    if not found or v_acc.is_group or not v_acc.is_active or v_acc.system_key is not null
       or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;
  if v.type = 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    v_cat_type := v_acc.type;
    if v_cat_type is distinct from 'expense' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_expense')))::text;
    end if;
    if v_acc.system_key is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;

  -- one instant, one rate
  v_at := clock_timestamp();
  v_rate := private.current_rate(p_company_id, v.currency, v_at);
  v_base := private.round_money(v.amount * v_rate);
  update public.vouchers x set exchange_rate = v_rate, amount_base = v_base, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  if v.draft_allocations is not null and jsonb_array_length(v.draft_allocations) > 0 then
    v_d := private.allocate_settlement(p_company_id, v.id, v.draft_allocations, v_at);
    select coalesce(sum(al.amount) filter (where al.currency = 'USD'), 0), max(al.rate_pay) filter (where al.currency = 'USD')
      into v_susd, v_rpay
      from public.voucher_allocations al where al.company_id = p_company_id and al.voucher_id = v.id;
  end if;

  -- Lines in construction order; debits are then listed first, each side in construction order.
  -- The box line is in the box currency. A party line carries the party; with USD documents it is in USD at the voucher's
  -- USD rate (so the party account's amount_currency clears), an SDG adjustment line on the SAME party account brings its
  -- base to the documents' value (D = the sum of the differences: opposite side of the party line when D > 0, the same
  -- side when D < 0) and D goes to fx_gain / fx_loss (a receipt gains when D > 0, a payment loses).
  v_cashline := jsonb_build_object('account_id', v_cash.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                                   'branch_id', v.branch_id, case when v.type = 'receipt' then 'debit' else 'credit' end, v.amount);
  if v.type = 'transfer' then
    v_all := jsonb_build_array(
      jsonb_build_object('account_id', v_to.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                         'branch_id', v_to.branch_id, 'debit', v.amount),
      v_cashline);
  else
    v_pside := case when v.type = 'receipt' then 'credit' else 'debit' end;
    if v.party_id is not null then
      v_key := case v.party_type when 'customer' then 'ar' when 'supplier' then 'ap' else 'employee_advances' end;
      v_party := jsonb_build_object('account_key', v_key, 'branch_id', v.branch_id,
                                    'party_type', v.party_type, 'party_id', v.party_id);
      if v.currency = 'USD' then
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate, v_pside, v.amount));
      elsif v_susd > 0 then
        v_usd_base := private.round_money(v_susd * v_rpay);
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rpay, v_pside, v_susd));
        if v.amount - v_usd_base > 0 then
          v_plines := v_plines || jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                                                                   v_pside, v.amount - v_usd_base));
        end if;
      else
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, v_pside, v.amount));
      end if;
    else
      v_plines := jsonb_build_array(jsonb_build_object('account_id', v.counter_account_id, 'currency', v.currency,
                                    'exchange_rate', v_rate, 'branch_id', v.branch_id, v_pside, v.amount));
    end if;
    if v.type = 'receipt' then
      v_all := jsonb_build_array(v_cashline) || v_plines;
    else
      v_all := v_plines || jsonb_build_array(v_cashline);
    end if;
    if v_d <> 0 then
      v_all := v_all || jsonb_build_array(
        v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                      case when v_d > 0 then (case when v_pside = 'credit' then 'debit' else 'credit' end) else v_pside end,
                                      abs(v_d)),
        jsonb_build_object('account_key', case when (v.type = 'receipt') = (v_d > 0) then 'fx_gain' else 'fx_loss' end,
                           'branch_id', v.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                           case when (v.type = 'receipt') = (v_d > 0) then 'credit' else 'debit' end, abs(v_d)));
    end if;
  end if;
  select coalesce(jsonb_agg(e order by n) filter (where e ? 'debit'), '[]'::jsonb)
         || coalesce(jsonb_agg(e order by n) filter (where e ? 'credit'), '[]'::jsonb)
    into v_final from jsonb_array_elements(v_all) with ordinality as t(e, n);

  v_desc := left(case v.type when 'receipt' then 'سند قبض' when 'payment' then 'سند صرف'
                              when 'expense' then 'مصروف' else 'تحويل بين الصناديق' end
                 || coalesce(' - ' || v.notes, ''), 500);
  v_entry := private.post_journal(p_company_id, v.branch_id, v.voucher_date, 'voucher', v.id, v_desc, v_final);

  v_number := private.next_number(p_company_id, v.branch_id, v.type);
  update public.vouchers x
     set status = 'posted', number = v_number, journal_entry_id = v_entry, draft_allocations = null,
         posted_at = v_at, posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'post', 'vouchers', v.id, v_number,
    jsonb_build_object('type', v.type, 'amount', v.amount, 'currency', v.currency, 'exchange_rate', v_rate,
                       'entry_id', v_entry, 'fx_diff_base', v_d));

  if v.currency <> 'SDG' then
    v_age := private.rate_age_minutes(p_company_id, v.currency, v_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v.currency, 'age_minutes', v_age));
    end if;
  end if;
  return jsonb_build_object('id', v.id, 'number', v_number, 'status', 'posted', 'journal_entry_id', v_entry, 'warnings', v_warnings);
end $$;

-- ================================================================ voucher_cancel
-- A posted voucher is cancelled by reversing its journal entry (dated today, company time zone; PERIOD_CLOSED when that
-- period is closed); a draft is simply discarded. Needs the permission at every branch the voucher touches.
create or replace function public.voucher_cancel(p_company_id uuid, p_voucher_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_to_branch uuid;
  v_reason text := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  v_today date;
  v_rev uuid;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;

  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if v.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;

  if v.status = 'posted' then
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    v_rev := private.reverse_journal(p_company_id, v.journal_entry_id, v_today, v_reason);
  end if;

  update public.vouchers x
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = now(), cancelled_by = auth.uid(),
         reversal_entry_id = v_rev, draft_allocations = null, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'cancel', 'vouchers', v.id, v.number,
    jsonb_build_object('reason', v_reason, 'was', v.status, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v.id, 'number', v.number, 'status', 'cancelled', 'reversal_entry_id', v_rev);
end $$;

revoke execute on function public.cash_account_upsert(uuid, jsonb), public.voucher_save_draft(uuid, jsonb),
  public.voucher_post(uuid, uuid), public.voucher_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.cash_account_upsert(uuid, jsonb), public.voucher_save_draft(uuid, jsonb),
  public.voucher_post(uuid, uuid), public.voucher_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ branch_upsert (same signature)
-- Exact copy of its latest definition (20261126100921_platform_rpc_members_branches.sql) plus the block marked
-- "T002 Task 5".
create or replace function public.branch_upsert(p_company_id uuid, p_branch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.branches%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_address text;
  v_phone text;
  v_active boolean;
  v_max int;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_branch is null or jsonb_typeof(p_branch) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch', 'code', 'invalid')))::text;
  end if;

  if p_branch ? 'id' then
    begin
      if jsonb_typeof(p_branch -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_branch ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.branches b where b.id = v_id and b.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- code
  if p_branch ? 'code' or v_id is null then
    if jsonb_typeof(p_branch -> 'code') = 'string'
       and (p_branch ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_branch ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  -- name_ar
  if p_branch ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_branch -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_branch ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- optional text fields (json null clears)
  if p_branch ? 'name_en' then
    if jsonb_typeof(p_branch -> 'name_en') = 'string' and char_length(p_branch ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_branch ->> 'name_en'), '');
    elsif jsonb_typeof(p_branch -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'address' then
    if jsonb_typeof(p_branch -> 'address') = 'string' and char_length(p_branch ->> 'address') <= 300 then
      v_address := nullif(btrim(p_branch ->> 'address'), '');
    elsif jsonb_typeof(p_branch -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'phone' then
    if jsonb_typeof(p_branch -> 'phone') = 'string' and char_length(p_branch ->> 'phone') <= 40 then
      v_phone := nullif(btrim(p_branch ->> 'phone'), '');
    elsif jsonb_typeof(p_branch -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'is_active' then
    if jsonb_typeof(p_branch -> 'is_active') = 'boolean' then
      v_active := (p_branch ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise branch creation/activation per company so the limit cannot be raced.
  -- FOR NO KEY UPDATE (final review I7): create_cash_account below takes the per-company accounts advisory lock, while
  -- account_upsert holds that lock and then needs FOR KEY SHARE on this companies row (the accounts -> companies FK).
  -- FOR UPDATE would conflict with KEY SHARE and the two orders would deadlock; NO KEY UPDATE still serialises
  -- branch_upsert calls among themselves but lets the FK checks of account_upsert / create_cash_account through.
  select c.max_branches into v_max from public.companies c where c.id = p_company_id for no key update;

  if v_code is not null
     and exists (select 1 from public.branches b
                  where b.company_id = p_company_id and b.code = v_code and b.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if v_id is null then
    -- the branch's default sales warehouse reuses the code, and warehouse codes are company-unique
    if exists (select 1 from public.warehouses w where w.company_id = p_company_id and w.code = v_code) then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'code')::text;
    end if;
    if coalesce(v_active, true)
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;

    v_id := gen_random_uuid();
    insert into public.branches (id, company_id, code, name_ar, name_en, address, phone, is_active, created_by)
    values (v_id, p_company_id, v_code, v_name_ar, v_name_en, v_address, v_phone, coalesce(v_active, true), auth.uid());
    insert into public.warehouses (company_id, branch_id, code, name_ar, name_en, kind, is_default_sales, created_by)
    values (p_company_id, v_id, v_code, v_name_ar, v_name_en, 'normal', true, auth.uid());

    -- T002 Task 5: a cash box per branch (a leaf under 111 with its own branch-level 'cash' mapping). Every company has
    -- a chart (onboarding, or the backfill 20261215000008 for older companies); a company without group 111 is a
    -- broken setup and the branch is refused (create_cash_account: VALIDATION_FAILED {field: chart, code: missing_group}).
    perform private.create_cash_account(p_company_id, v_id, 'cash', 'SDG', left('خزينة ' || v_name_ar, 120),
                                        left('Cash Box – ' || coalesce(v_name_en, v_name_ar), 120), true);
    -- end T002 Task 5
  else
    if v_active is true and not v_cur.is_active
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;
    update public.branches b
       set code = coalesce(v_code, b.code),
           name_ar = coalesce(v_name_ar, b.name_ar),
           name_en = case when p_branch ? 'name_en' then v_name_en else b.name_en end,
           address = case when p_branch ? 'address' then v_address else b.address end,
           phone = case when p_branch ? 'phone' then v_phone else b.phone end,
           is_active = coalesce(v_active, b.is_active),
           updated_at = now(), updated_by = auth.uid()
     where b.id = v_id and b.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ onboarding_create_company (same signature)
-- Exact copy of its latest definition (20261215000002_acc_fiscal_periods.sql) plus the block marked "T002 Task 5".
-- ================================================================ onboarding_create_company
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  -- ---------------------------------------------------------------- T002 Task 1: chart of accounts
  -- Template by activity ('other' uses the supermarket one), then one company-level mapping per system key.
  -- Later T002 tasks append their onboarding steps below this block (fiscal year, cash box, ...).
  with t as (
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  -- ---------------------------------------------------------------- T002 Task 2: fiscal year
  -- The current calendar year in the company's timezone (default Africa/Khartoum), January-December,
  -- with twelve open monthly periods.
  with c as (
    select extract(year from (now() at time zone co.timezone))::int as yr
      from public.companies co where co.id = v_company),
  y as (
    insert into public.fiscal_years (company_id, start_date, end_date, created_by)
    select v_company, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31), v_uid from c
    returning id, start_date)
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select v_company, y.id,
         (y.start_date + make_interval(months => m.n))::date,
         ((y.start_date + make_interval(months => m.n + 1))::date - 1),
         v_uid
    from y cross join generate_series(0, 11) as m(n);
  -- ---------------------------------------------------------------- end T002 Task 2

  -- ---------------------------------------------------------------- T002 Task 5: main cash box and USD rate
  -- The main branch's SDG box is account 1111 (cash key); a usd_rate in the payload becomes the first exchange rate.
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency, created_by)
  select v_company, v_branch, a.id, 'cash', a.name_ar, 'SDG', v_uid
    from public.accounts a where a.company_id = v_company and a.system_key = 'cash';
  if v_usd is not null then
    insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
    values (v_company, 'USD', v_usd, clock_timestamp(), v_uid);
  end if;
  -- ---------------------------------------------------------------- end T002 Task 5

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;
