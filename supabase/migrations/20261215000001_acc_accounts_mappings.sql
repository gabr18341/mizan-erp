-- T002 Task 1: chart of accounts, activity templates and account mappings (PRD 02 §2, database.md §2).
-- Adds public.accounts, public.account_mappings, private.coa_templates, the RPCs account_upsert /
-- account_deactivate / account_mapping_set, private.mapped_account, and re-defines
-- onboarding_create_company (same signature) to copy the template and the default mappings.
-- The onboarding body below is an exact copy of its latest definition (20261201000014_platform_plan_limits.sql)
-- plus the block marked "T002 Task 1".

-- ================================================================ accounts
create table public.accounts (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  parent_id  uuid,
  code       text not null check (code ~ '^[A-Za-z0-9._-]{1,20}$'),
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  name_en    text check (char_length(name_en) <= 120),
  type       text not null check (type in ('asset', 'liability', 'equity', 'revenue', 'expense')),
  is_group   boolean not null default false,
  currency   text not null default 'SDG' check (currency in ('SDG', 'USD')),
  -- the 22 accounts the engine posts to; never deactivated (account_deactivate) and never groups
  system_key text check (system_key in (
    'cash', 'bank_default', 'ar', 'ap', 'inventory', 'cogs', 'sales', 'sales_returns', 'sales_discount',
    'tax_output', 'tax_input', 'fx_diff', 'rounding', 'cash_over_short', 'inventory_loss', 'inventory_adjust',
    'goods_in_transit', 'salaries_expense', 'salaries_payable', 'employee_advances', 'opening_balance',
    'retained_earnings')),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, code),
  unique (company_id, system_key),
  unique (company_id, id),  -- target of composite FKs that keep children inside the same company
  foreign key (company_id, parent_id) references public.accounts (company_id, id) on delete restrict,
  check (parent_id is distinct from id),
  check (system_key is null or not is_group)
);
create index accounts_parent_idx on public.accounts (company_id, parent_id);

-- ================================================================ account_mappings
-- branch_id null = company-level mapping. Keys are the system keys.
create table public.account_mappings (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  branch_id  uuid,
  key        text not null,
  account_id uuid not null,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, account_id) references public.accounts (company_id, id) on delete restrict
);
create unique index account_mappings_company_key_uq on public.account_mappings (company_id, key) where branch_id is null;
create unique index account_mappings_branch_key_uq on public.account_mappings (company_id, branch_id, key) where branch_id is not null;
create index account_mappings_branch_idx on public.account_mappings (company_id, branch_id);
create index account_mappings_account_idx on public.account_mappings (company_id, account_id);

-- ================================================================ RLS, grants, audit
alter table public.accounts enable row level security;
alter table public.account_mappings enable row level security;
alter table public.accounts force row level security;
alter table public.account_mappings force row level security;

revoke all on public.accounts, public.account_mappings from public, anon, authenticated;
grant select on public.accounts, public.account_mappings to authenticated;

create policy accounts_select on public.accounts
  for select to authenticated using ((select private.is_member(company_id)));
create policy account_mappings_select on public.account_mappings
  for select to authenticated using ((select private.can_access_branch(company_id, branch_id)));

create trigger audit_accounts after insert or update or delete on public.accounts
  for each row execute function private.audit_trigger();
create trigger audit_account_mappings after insert or update or delete on public.account_mappings
  for each row execute function private.audit_trigger();

-- ================================================================ chart templates
-- Copied into a company by onboarding_create_company. 'other' companies use the supermarket template;
-- wholesale = supermarket + wholesale customers and quantity discount. Never exposed to API roles.
create table private.coa_templates (
  activity_type text not null check (activity_type in ('supermarket', 'wholesale')),
  code          text not null,
  parent_code   text,
  name_ar       text not null,
  name_en       text not null,
  type          text not null check (type in ('asset', 'liability', 'equity', 'revenue', 'expense')),
  is_group      boolean not null,
  system_key    text,
  primary key (activity_type, code),
  unique (activity_type, system_key),
  foreign key (activity_type, parent_code) references private.coa_templates (activity_type, code),
  check (system_key is null or not is_group)
);
create index coa_templates_parent_idx on private.coa_templates (activity_type, parent_code);
revoke all on private.coa_templates from public, anon, authenticated;

insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, system_key) values
  ('supermarket', '1',    null,   'الأصول',                     'Assets',                    'asset',     true,  null),
  ('supermarket', '11',   '1',    'الأصول المتداولة',           'Current assets',            'asset',     true,  null),
  ('supermarket', '111',  '11',   'النقدية والبنوك',            'Cash and banks',            'asset',     true,  null),
  ('supermarket', '1111', '111',  'الصندوق',                    'Cash on hand',              'asset',     false, 'cash'),
  ('supermarket', '1112', '111',  'البنك الرئيسي',              'Main bank',                 'asset',     false, 'bank_default'),
  ('supermarket', '112',  '11',   'الذمم المدينة',              'Receivables',               'asset',     true,  null),
  ('supermarket', '1121', '112',  'العملاء',                    'Customers',                 'asset',     false, 'ar'),
  ('supermarket', '1122', '112',  'سلف الموظفين',               'Employee advances',         'asset',     false, 'employee_advances'),
  ('supermarket', '113',  '11',   'المخزون',                    'Inventory',                 'asset',     true,  null),
  ('supermarket', '1131', '113',  'مخزون البضاعة',              'Merchandise inventory',     'asset',     false, 'inventory'),
  ('supermarket', '1132', '113',  'بضاعة في الطريق',            'Goods in transit',          'asset',     false, 'goods_in_transit'),
  ('supermarket', '1141', '11',   'ضريبة المدخلات',             'Input tax',                 'asset',     false, 'tax_input'),
  ('supermarket', '2',    null,   'الخصوم',                     'Liabilities',               'liability', true,  null),
  ('supermarket', '21',   '2',    'الخصوم المتداولة',           'Current liabilities',       'liability', true,  null),
  ('supermarket', '211',  '21',   'الذمم الدائنة',              'Payables',                  'liability', true,  null),
  ('supermarket', '2111', '211',  'الموردون',                   'Suppliers',                 'liability', false, 'ap'),
  ('supermarket', '212',  '21',   'الضرائب المستحقة',           'Taxes payable',             'liability', true,  null),
  ('supermarket', '2121', '212',  'ضريبة المخرجات',             'Output tax',                'liability', false, 'tax_output'),
  ('supermarket', '213',  '21',   'مستحقات الموظفين',           'Employee payables',         'liability', true,  null),
  ('supermarket', '2131', '213',  'رواتب مستحقة',               'Salaries payable',          'liability', false, 'salaries_payable'),
  ('supermarket', '3',    null,   'حقوق الملكية',               'Equity',                    'equity',    true,  null),
  ('supermarket', '31',   '3',    'رأس المال والأرباح',         'Capital and earnings',      'equity',    true,  null),
  ('supermarket', '3101', '31',   'رأس المال',                  'Capital',                   'equity',    false, null),
  ('supermarket', '3102', '31',   'الأرباح المحتجزة',           'Retained earnings',         'equity',    false, 'retained_earnings'),
  ('supermarket', '3103', '31',   'الأرصدة الافتتاحية',         'Opening balances',          'equity',    false, 'opening_balance'),
  ('supermarket', '4',    null,   'الإيرادات',                  'Revenue',                   'revenue',   true,  null),
  ('supermarket', '41',   '4',    'إيرادات المبيعات',           'Sales revenue',             'revenue',   true,  null),
  ('supermarket', '4101', '41',   'المبيعات',                   'Sales',                     'revenue',   false, 'sales'),
  ('supermarket', '4102', '41',   'مردودات المبيعات',           'Sales returns',             'revenue',   false, 'sales_returns'),
  ('supermarket', '4103', '41',   'الخصم المسموح به',           'Sales discounts',           'revenue',   false, 'sales_discount'),
  ('supermarket', '42',   '4',    'إيرادات أخرى',               'Other revenue',             'revenue',   true,  null),
  ('supermarket', '4201', '42',   'إيرادات متنوعة',             'Miscellaneous income',      'revenue',   false, null),
  ('supermarket', '5',    null,   'المصروفات',                  'Expenses',                  'expense',   true,  null),
  ('supermarket', '51',   '5',    'تكلفة المبيعات',             'Cost of sales',             'expense',   true,  null),
  ('supermarket', '5101', '51',   'تكلفة البضاعة المباعة',      'Cost of goods sold',        'expense',   false, 'cogs'),
  ('supermarket', '5102', '51',   'خسائر المخزون',              'Inventory losses',          'expense',   false, 'inventory_loss'),
  ('supermarket', '5103', '51',   'تسويات المخزون',             'Inventory adjustments',     'expense',   false, 'inventory_adjust'),
  ('supermarket', '52',   '5',    'مصروفات التشغيل',            'Operating expenses',        'expense',   true,  null),
  ('supermarket', '5201', '52',   'الرواتب والأجور',            'Salaries and wages',        'expense',   false, 'salaries_expense'),
  ('supermarket', '5202', '52',   'الإيجار',                    'Rent',                      'expense',   false, null),
  ('supermarket', '5203', '52',   'الكهرباء والمياه',           'Utilities',                 'expense',   false, null),
  ('supermarket', '5204', '52',   'النقل والمواصلات',           'Transport',                 'expense',   false, null),
  ('supermarket', '5205', '52',   'مصروفات متنوعة',             'Miscellaneous expenses',    'expense',   false, null),
  ('supermarket', '53',   '5',    'فروقات ومصروفات مالية',      'Differences and finance',   'expense',   true,  null),
  ('supermarket', '5301', '53',   'فروقات العملة',              'Exchange differences',      'expense',   false, 'fx_diff'),
  ('supermarket', '5302', '53',   'فروقات التقريب',             'Rounding differences',      'expense',   false, 'rounding'),
  ('supermarket', '5303', '53',   'عجز وزيادة الصندوق',         'Cash over and short',       'expense',   false, 'cash_over_short'),
  ('supermarket', '5304', '53',   'الرسوم البنكية',             'Bank charges',              'expense',   false, null);

insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, system_key)
select 'wholesale', t.code, t.parent_code, t.name_ar, t.name_en, t.type, t.is_group, t.system_key
  from private.coa_templates t where t.activity_type = 'supermarket';
insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, system_key) values
  ('wholesale', '1123', '112', 'عملاء الجملة', 'Wholesale customers', 'asset',   false, null),
  ('wholesale', '4104', '41',  'خصم كمية',     'Quantity discount',   'revenue', false, null);

-- ================================================================ private.mapped_account
-- The account an automatic posting uses for a key: the branch's own mapping first, then the company's.
-- A missing mapping is a configuration error: VALIDATION_FAILED {field: account_mapping, key}.
create or replace function private.mapped_account(p_company uuid, p_branch uuid, p_key text)
returns uuid
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  select m.account_id into v_id
    from public.account_mappings m
   where m.company_id = p_company and m.key = p_key
     and (m.branch_id = p_branch or m.branch_id is null)
   order by (m.branch_id is null)       -- false first: the branch row wins
   limit 1;
  if v_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_mapping', 'code', 'missing', 'key', p_key)))::text;
  end if;
  return v_id;
end $$;
revoke execute on function private.mapped_account(uuid, uuid, text) from public, anon, authenticated;

-- ================================================================ account_upsert
create or replace function public.account_upsert(p_company_id uuid, p_account jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.accounts%rowtype;
  v_par public.accounts%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_type text;
  v_group boolean;
  v_currency text;
  v_parent uuid;
  v_in_use boolean := false;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  if p_account is null or jsonb_typeof(p_account) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account', 'code', 'invalid')))::text;
  end if;

  if p_account ? 'id' then
    begin
      if jsonb_typeof(p_account -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_account ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;

  -- one writer at a time per company's tree: parent/cycle checks below cannot be raced
  perform pg_advisory_xact_lock(hashtextextended('accounts:' || p_company_id::text, 0));

  if v_id is not null then
    select * into v_cur from public.accounts a where a.id = v_id and a.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  if p_account ? 'code' or v_id is null then
    if jsonb_typeof(p_account -> 'code') = 'string' and (p_account ->> 'code') ~ '^[A-Za-z0-9._-]{1,20}$' then
      v_code := p_account ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_account -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_account ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'name_en' then
    if jsonb_typeof(p_account -> 'name_en') = 'string' and char_length(p_account ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_account ->> 'name_en'), '');
    elsif jsonb_typeof(p_account -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'type' or v_id is null then
    if jsonb_typeof(p_account -> 'type') = 'string'
       and (p_account ->> 'type') in ('asset', 'liability', 'equity', 'revenue', 'expense') then
      v_type := p_account ->> 'type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'is_group' then
    if jsonb_typeof(p_account -> 'is_group') = 'boolean' then
      v_group := (p_account ->> 'is_group')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'currency' then
    if jsonb_typeof(p_account -> 'currency') = 'string' and (p_account ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_account ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'parent_id' and jsonb_typeof(p_account -> 'parent_id') <> 'null' then
    begin
      if jsonb_typeof(p_account -> 'parent_id') <> 'string' then raise exception 'x'; end if;
      v_parent := (p_account ->> 'parent_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
    end;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- parent: same company, a group account, and (on update) not the account itself or one of its descendants
  if v_parent is not null then
    select * into v_par from public.accounts a where a.id = v_parent and a.company_id = p_company_id for share;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_found');
    elsif not v_par.is_group then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_group');
    elsif v_id is not null and exists (
            with recursive anc as (
              select a.id, a.parent_id from public.accounts a where a.id = v_parent and a.company_id = p_company_id
              union all
              select a.id, a.parent_id from public.accounts a join anc on a.id = anc.parent_id
               where a.company_id = p_company_id)
            select 1 from anc where anc.id = v_id) then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'cycle');
    end if;
  end if;

  if v_id is not null then
    -- system accounts keep their nature: the engine posts to them with a fixed meaning
    if v_cur.system_key is not null then
      if v_type is not null and v_type <> v_cur.type then
        v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
      end if;
      if v_group is not null and v_group <> v_cur.is_group then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'immutable');
      end if;
      if v_currency is not null and v_currency <> v_cur.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'immutable');
      end if;
    end if;
    if v_group is false and v_cur.is_group
       and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
      v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'has_children');
    end if;
    -- leaf -> group: a mapped account, or one with entries, would let postings land on a group
    if v_group is true and not v_cur.is_group then
      if exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = v_id) then
        v_in_use := true;
      elsif to_regclass('public.journal_lines') is not null then
        execute 'select exists (select 1 from public.journal_lines l where l.account_id = $1)' into v_in_use using v_id;
      end if;
      if v_in_use then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'in_use');
      end if;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  begin
    if v_id is null then
      v_id := gen_random_uuid();
      insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, currency, created_by)
      values (v_id, p_company_id, v_parent, v_code, v_name_ar, v_name_en, v_type,
              coalesce(v_group, false), coalesce(v_currency, 'SDG'), auth.uid());
    else
      update public.accounts a
         set code = coalesce(v_code, a.code),
             name_ar = coalesce(v_name_ar, a.name_ar),
             name_en = case when p_account ? 'name_en' then v_name_en else a.name_en end,
             type = coalesce(v_type, a.type),
             is_group = coalesce(v_group, a.is_group),
             currency = coalesce(v_currency, a.currency),
             parent_id = case when p_account ? 'parent_id' then v_parent else a.parent_id end,
             updated_at = now(), updated_by = auth.uid()
       where a.id = v_id and a.company_id = p_company_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ account_deactivate
-- IN_USE (detail.reason): system | has_entries | mapped | has_children.
-- journal_lines is created by a later T002 task; until it exists nothing can have entries, so the check
-- is skipped (to_regclass) rather than the function being redefined later.
create or replace function public.account_deactivate(p_company_id uuid, p_account_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cur public.accounts%rowtype;
  v_used boolean := false;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  select * into v_cur from public.accounts a where a.id = p_account_id and a.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if not v_cur.is_active then
    return jsonb_build_object('id', p_account_id, 'is_active', false);
  end if;

  if v_cur.system_key is not null then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'system')::text;
  end if;
  if to_regclass('public.journal_lines') is not null then
    execute 'select exists (select 1 from public.journal_lines l where l.account_id = $1)' into v_used using p_account_id;
    if v_used then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_entries')::text;
    end if;
  end if;
  if exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = p_account_id) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'mapped')::text;
  end if;
  if exists (select 1 from public.accounts c
              where c.company_id = p_company_id and c.parent_id = p_account_id and c.is_active) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_children')::text;
  end if;

  update public.accounts a set is_active = false, updated_at = now(), updated_by = auth.uid()
   where a.id = p_account_id and a.company_id = p_company_id;
  return jsonb_build_object('id', p_account_id, 'is_active', false);
end $$;

-- ================================================================ account_mapping_set
-- Sets (or replaces) the account used for a system key, company-wide (p_branch_id null) or for one branch.
create or replace function public.account_mapping_set(
  p_company_id uuid, p_key text, p_account_id uuid, p_branch_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_acc public.accounts%rowtype;
  v_id uuid;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage', p_branch_id);

  -- the valid keys are the system keys, which every company has
  if p_key is null
     or not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.system_key = p_key) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'key', 'code', 'invalid')))::text;
  end if;

  -- share lock: a concurrent account_deactivate (row lock) either finishes first or sees this mapping
  select * into v_acc from public.accounts a where a.id = p_account_id and a.company_id = p_company_id for share;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_acc.is_group or not v_acc.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', case when v_acc.is_group then 'group' else 'inactive' end)))::text;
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

revoke execute on function public.account_upsert(uuid, jsonb),
  public.account_deactivate(uuid, uuid),
  public.account_mapping_set(uuid, text, uuid, uuid) from public, anon;
grant execute on function public.account_upsert(uuid, jsonb),
  public.account_deactivate(uuid, uuid),
  public.account_mapping_set(uuid, text, uuid, uuid) to authenticated;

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
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.system_key,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, system_key, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.system_key, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;
