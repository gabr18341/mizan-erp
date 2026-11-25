-- Task 2 / 2 of 2: tenancy tables, roles and permission seed (TRD 01 §3, database.md §1).
-- RLS, policies, authz functions and audit triggers are added by later tasks.

-- ---------------------------------------------------------------- plans
create table public.plans (
  code          text primary key,
  name          text not null,
  max_branches  int not null check (max_branches > 0),
  price_monthly numeric(20,4) not null default 0 check (price_monthly >= 0),
  currency      text not null default 'SDG',
  is_active     boolean not null default true,
  created_at    timestamptz not null default now()
);

-- ---------------------------------------------------------------- companies
create table public.companies (
  id                   uuid primary key default gen_random_uuid(),
  name                 text not null,
  activity_type        text not null default 'other'
                         check (activity_type in ('supermarket', 'wholesale', 'other')),
  base_currency        text not null default 'SDG' check (base_currency = 'SDG'),
  timezone             text not null default 'Africa/Khartoum',
  status               text not null default 'trial'
                         check (status in ('trial', 'active', 'past_due', 'read_only', 'suspended')),
  plan_code            text references public.plans (code) on delete restrict,
  trial_ends_at        timestamptz not null default (now() + interval '14 days'),
  subscription_ends_at timestamptz,
  max_branches         int not null default 1 check (max_branches > 0),
  logo_path            text,
  settings             jsonb not null default '{}'::jsonb,
  created_at           timestamptz not null default now(),
  created_by           uuid,
  updated_at           timestamptz not null default now(),
  updated_by           uuid
);
create index companies_plan_code_idx on public.companies (plan_code);
create index companies_status_idx on public.companies (status);

-- ---------------------------------------------------------------- branches
create table public.branches (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  code       text not null,
  name_ar    text not null,
  name_en    text,
  address    text,
  phone      text,
  is_active  boolean not null default true,
  settings   jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, code),
  unique (company_id, id)  -- target of composite FKs that keep children inside the same company
);

-- ---------------------------------------------------------------- warehouses
-- kind 'transit' = one company-level in-transit warehouse (no branch); 'normal' belongs to a branch.
create table public.warehouses (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid not null references public.companies (id) on delete restrict,
  branch_id        uuid,
  code             text not null,
  name_ar          text not null,
  name_en          text,
  kind             text not null default 'normal' check (kind in ('normal', 'transit')),
  is_default_sales boolean not null default false,
  is_active        boolean not null default true,
  created_at       timestamptz not null default now(),
  created_by       uuid,
  updated_at       timestamptz not null default now(),
  updated_by       uuid,
  unique (company_id, code),
  unique (company_id, id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  check ((kind = 'normal' and branch_id is not null) or (kind = 'transit' and branch_id is null)),
  check (kind = 'normal' or not is_default_sales)
);
create index warehouses_company_branch_idx on public.warehouses (company_id, branch_id);
create unique index warehouses_one_transit_per_company on public.warehouses (company_id) where kind = 'transit';
create unique index warehouses_one_default_sales_per_branch on public.warehouses (company_id, branch_id) where is_default_sales;

-- ---------------------------------------------------------------- roles (static)
create table public.roles (
  code    text primary key,
  name_ar text not null,
  name_en text not null
);

create table public.role_permissions (
  role_code  text not null references public.roles (code) on delete restrict,
  permission text not null,
  primary key (role_code, permission)
);
create index role_permissions_permission_idx on public.role_permissions (permission);

-- ---------------------------------------------------------------- members
-- user_id is null while the member is only invited (set on acceptance, Task 8).
create table public.company_members (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  user_id       uuid references auth.users (id) on delete restrict,
  invited_email text,
  role          text not null references public.roles (code) on delete restrict,
  all_branches  boolean not null default false,
  status        text not null default 'invited' check (status in ('invited', 'active', 'suspended')),
  pin_hash      text,
  created_at    timestamptz not null default now(),
  created_by    uuid,
  updated_at    timestamptz not null default now(),
  updated_by    uuid,
  unique (company_id, user_id),
  unique (company_id, id),
  check (user_id is not null or invited_email is not null),
  check (status = 'invited' or user_id is not null)
);
create unique index company_members_invited_email_uq
  on public.company_members (company_id, lower(invited_email)) where user_id is null;
create index company_members_user_idx on public.company_members (user_id, company_id, status);
create index company_members_role_idx on public.company_members (role);

-- company_id is repeated here (not in the ERD) so RLS stays a plain company_id check
-- and the composite FKs guarantee member and branch belong to the same company.
create table public.member_branches (
  company_id uuid not null,
  member_id  uuid not null,
  branch_id  uuid not null,
  created_at timestamptz not null default now(),
  primary key (company_id, member_id, branch_id),
  foreign key (company_id, member_id) references public.company_members (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index member_branches_company_branch_idx on public.member_branches (company_id, branch_id);
create index member_branches_member_branch_idx on public.member_branches (member_id, branch_id);

create table public.company_role_overrides (
  company_id uuid not null references public.companies (id) on delete restrict,
  role_code  text not null references public.roles (code) on delete restrict,
  permission text not null,
  granted    boolean not null,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  primary key (company_id, role_code, permission)
);
create index company_role_overrides_role_idx on public.company_role_overrides (role_code);

-- ---------------------------------------------------------------- terminals
create table public.pos_terminals (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  branch_id          uuid not null,
  code               text not null,
  name               text not null,
  status             text not null default 'pending' check (status in ('pending', 'active', 'revoked')),
  device_fingerprint text,
  approved_by        uuid references auth.users (id) on delete restrict,
  approved_at        timestamptz,
  last_seen_at       timestamptz,
  last_sync_at       timestamptz,
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  unique (company_id, code),
  unique (company_id, id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index pos_terminals_company_branch_idx on public.pos_terminals (company_id, branch_id);
create index pos_terminals_approved_by_idx on public.pos_terminals (approved_by);

-- ---------------------------------------------------------------- platform side
create table public.platform_admins (
  user_id    uuid primary key references auth.users (id) on delete restrict,
  created_at timestamptz not null default now(),
  created_by uuid
);

create table public.profiles (
  user_id         uuid primary key references auth.users (id) on delete cascade,
  full_name       text,
  phone           text,
  locale          text not null default 'ar' check (locale in ('ar', 'en')),
  last_company_id uuid references public.companies (id) on delete restrict,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index profiles_last_company_idx on public.profiles (last_company_id);

create table public.subscription_events (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  event        text not null check (event in ('activated', 'extended', 'suspended', 'note')),
  plan_code    text references public.plans (code) on delete restrict,
  period_start date,
  period_end   date,
  amount       numeric(20,4),
  payment_note text,
  created_at   timestamptz not null default now(),
  created_by   uuid
);
create index subscription_events_company_idx on public.subscription_events (company_id, created_at desc);
create index subscription_events_plan_idx on public.subscription_events (plan_code);

-- ---------------------------------------------------------------- grants
-- No direct writes from API roles (all writes go through RPCs); anon sees nothing.
revoke all on all tables in schema public from anon;
revoke insert, update, delete, truncate, references, trigger on all tables in schema public from authenticated;

-- ================================================================ seed: roles
insert into public.roles (code, name_ar, name_en) values
  ('owner',              'المالك',       'Owner'),
  ('branch_manager',     'مدير فرع',     'Branch manager'),
  ('cashier',            'كاشير',        'Cashier'),
  ('storekeeper',        'أمين مخزن',    'Storekeeper'),
  ('accountant',         'محاسب',        'Accountant'),
  ('external_accountant','محاسب خارجي',  'External accountant'),
  ('hr',                 'موارد بشرية',  'HR');

-- ================================================================ seed: permissions per role
-- Permission keys come from TRD 03 (permission column), PRD 01 §5, TRD 01 §11 (hr.view)
-- and terminals.manage (decision 2026-11-25). Grants follow PRD 00 §7.

-- owner: everything
insert into public.role_permissions (role_code, permission) values
  ('owner', 'accounting.accounts.manage'),
  ('owner', 'accounting.journal.post'),
  ('owner', 'accounting.opening'),
  ('owner', 'accounting.period.close'),
  ('owner', 'accounting.settings.manage'),
  ('owner', 'audit.view'),
  ('owner', 'cash.expense.post'),
  ('owner', 'cash.vouchers.post'),
  ('owner', 'hr.advances.manage'),
  ('owner', 'hr.attendance.manage'),
  ('owner', 'hr.employees.manage'),
  ('owner', 'hr.payroll.post'),
  ('owner', 'hr.payroll.prepare'),
  ('owner', 'hr.payroll.view'),
  ('owner', 'hr.view'),
  ('owner', 'inventory.adjust'),
  ('owner', 'inventory.cost.view'),
  ('owner', 'inventory.count'),
  ('owner', 'inventory.count.post'),
  ('owner', 'inventory.items.manage'),
  ('owner', 'inventory.opening'),
  ('owner', 'inventory.prices.manage'),
  ('owner', 'inventory.transfer'),
  ('owner', 'members.manage'),
  ('owner', 'pos.price.override'),
  ('owner', 'pos.sync.resolve'),
  ('owner', 'pos.use'),
  ('owner', 'purchases.invoice.post'),
  ('owner', 'purchases.order.create'),
  ('owner', 'purchases.payment.post'),
  ('owner', 'purchases.return.post'),
  ('owner', 'purchases.suppliers.manage'),
  ('owner', 'rates.manage'),
  ('owner', 'reports.profit.view'),
  ('owner', 'sales.credit.override'),
  ('owner', 'sales.customers.manage'),
  ('owner', 'sales.customers.view'),
  ('owner', 'sales.discount.approve'),
  ('owner', 'sales.invoice.cancel'),
  ('owner', 'sales.invoice.create'),
  ('owner', 'sales.invoice.post'),
  ('owner', 'sales.receipt.post'),
  ('owner', 'sales.return.post'),
  ('owner', 'settings.manage'),
  ('owner', 'terminals.manage');

-- branch_manager: operations of the branch, approvals, branch reports and costs
insert into public.role_permissions (role_code, permission) values
  ('branch_manager', 'cash.expense.post'),
  ('branch_manager', 'inventory.adjust'),
  ('branch_manager', 'inventory.cost.view'),
  ('branch_manager', 'inventory.count'),
  ('branch_manager', 'inventory.count.post'),
  ('branch_manager', 'inventory.transfer'),
  ('branch_manager', 'pos.price.override'),
  ('branch_manager', 'pos.sync.resolve'),
  ('branch_manager', 'pos.use'),
  ('branch_manager', 'purchases.invoice.post'),
  ('branch_manager', 'purchases.order.create'),
  ('branch_manager', 'purchases.return.post'),
  ('branch_manager', 'reports.profit.view'),
  ('branch_manager', 'sales.customers.manage'),
  ('branch_manager', 'sales.customers.view'),
  ('branch_manager', 'sales.discount.approve'),
  ('branch_manager', 'sales.invoice.cancel'),
  ('branch_manager', 'sales.invoice.create'),
  ('branch_manager', 'sales.invoice.post'),
  ('branch_manager', 'sales.receipt.post'),
  ('branch_manager', 'sales.return.post'),
  ('branch_manager', 'terminals.manage');

-- cashier: POS only; no cost, no profit
insert into public.role_permissions (role_code, permission) values
  ('cashier', 'pos.use');

-- storekeeper: receiving, transfers, counts in own warehouses
insert into public.role_permissions (role_code, permission) values
  ('storekeeper', 'inventory.count'),
  ('storekeeper', 'inventory.transfer');

-- accountant: journals, periods, cash, AP/AR settlement, rates, audit, reports
insert into public.role_permissions (role_code, permission) values
  ('accountant', 'accounting.accounts.manage'),
  ('accountant', 'accounting.journal.post'),
  ('accountant', 'accounting.opening'),
  ('accountant', 'accounting.period.close'),
  ('accountant', 'accounting.settings.manage'),
  ('accountant', 'audit.view'),
  ('accountant', 'cash.expense.post'),
  ('accountant', 'cash.vouchers.post'),
  ('accountant', 'hr.payroll.post'),
  ('accountant', 'hr.payroll.view'),
  ('accountant', 'inventory.cost.view'),
  ('accountant', 'inventory.opening'),
  ('accountant', 'pos.sync.resolve'),
  ('accountant', 'purchases.invoice.post'),
  ('accountant', 'purchases.order.create'),
  ('accountant', 'purchases.payment.post'),
  ('accountant', 'purchases.return.post'),
  ('accountant', 'purchases.suppliers.manage'),
  ('accountant', 'rates.manage'),
  ('accountant', 'reports.profit.view'),
  ('accountant', 'sales.customers.manage'),
  ('accountant', 'sales.customers.view'),
  ('accountant', 'sales.receipt.post');

-- external_accountant: same as accountant (multi-company access comes from memberships)
insert into public.role_permissions (role_code, permission) values
  ('external_accountant', 'accounting.accounts.manage'),
  ('external_accountant', 'accounting.journal.post'),
  ('external_accountant', 'accounting.opening'),
  ('external_accountant', 'accounting.period.close'),
  ('external_accountant', 'accounting.settings.manage'),
  ('external_accountant', 'audit.view'),
  ('external_accountant', 'cash.expense.post'),
  ('external_accountant', 'cash.vouchers.post'),
  ('external_accountant', 'hr.payroll.post'),
  ('external_accountant', 'hr.payroll.view'),
  ('external_accountant', 'inventory.cost.view'),
  ('external_accountant', 'inventory.opening'),
  ('external_accountant', 'pos.sync.resolve'),
  ('external_accountant', 'purchases.invoice.post'),
  ('external_accountant', 'purchases.order.create'),
  ('external_accountant', 'purchases.payment.post'),
  ('external_accountant', 'purchases.return.post'),
  ('external_accountant', 'purchases.suppliers.manage'),
  ('external_accountant', 'rates.manage'),
  ('external_accountant', 'reports.profit.view'),
  ('external_accountant', 'sales.customers.manage'),
  ('external_accountant', 'sales.customers.view'),
  ('external_accountant', 'sales.receipt.post');

-- hr: employees, attendance, advances, payroll preparation (posting is accountant/owner)
insert into public.role_permissions (role_code, permission) values
  ('hr', 'hr.advances.manage'),
  ('hr', 'hr.attendance.manage'),
  ('hr', 'hr.employees.manage'),
  ('hr', 'hr.payroll.prepare'),
  ('hr', 'hr.payroll.view'),
  ('hr', 'hr.view');
