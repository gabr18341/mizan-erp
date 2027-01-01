-- T013 PR 4a, file 2: the accounts of import expenses. An account is one exactly when accounts.import_basis, its usual way of sharing, is not null. The chart gains the group 512
-- with ten of them, every company too (the first of 512 .. 519 it does not use). They are inserted whole, never updated. No entry, no existing account changes: safe alone.
set local lock_timeout = '5s';

alter table public.accounts add column import_basis text constraint accounts_import_basis_check check (import_basis in ('value', 'weight', 'quantity'));
alter table private.coa_templates add column import_basis text constraint coa_templates_import_basis_check check (import_basis in ('value', 'weight', 'quantity'));
insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive) values
  ('supermarket', '512', '51', 'مصاريف الاستيراد', 'Import Expenses', 'expense', true, 'debit', null, false, false),
  ('supermarket', '5120', '512', 'مصاريف استيراد أخرى', 'Other Import Expenses', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5121', '512', 'جمارك', 'Customs Duties', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5122', '512', 'شحن دولي', 'International Freight', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5123', '512', 'تخليص', 'Customs Clearance', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5124', '512', 'تأمين الشحن', 'Cargo Insurance', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5125', '512', 'رسوم ميناء وأرضيات', 'Port and Storage Fees', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5126', '512', 'نقل داخلي للشحنات', 'Inland Transport of Shipments', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5127', '512', 'تحميل وتنزيل', 'Loading and Unloading', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5128', '512', 'رسوم بنكية للاستيراد', 'Import Bank Charges', 'expense', false, 'debit', null, false, true),
  ('supermarket', '5129', '512', 'فحص ومواصفات', 'Inspection and Standards', 'expense', false, 'debit', null, false, true),
  ('wholesale', '512', '51', 'مصاريف الاستيراد', 'Import Expenses', 'expense', true, 'debit', null, false, false),
  ('wholesale', '5120', '512', 'مصاريف استيراد أخرى', 'Other Import Expenses', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5121', '512', 'جمارك', 'Customs Duties', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5122', '512', 'شحن دولي', 'International Freight', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5123', '512', 'تخليص', 'Customs Clearance', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5124', '512', 'تأمين الشحن', 'Cargo Insurance', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5125', '512', 'رسوم ميناء وأرضيات', 'Port and Storage Fees', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5126', '512', 'نقل داخلي للشحنات', 'Inland Transport of Shipments', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5127', '512', 'تحميل وتنزيل', 'Loading and Unloading', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5128', '512', 'رسوم بنكية للاستيراد', 'Import Bank Charges', 'expense', false, 'debit', null, false, true),
  ('wholesale', '5129', '512', 'فحص ومواصفات', 'Inspection and Standards', 'expense', false, 'debit', null, false, true);
update private.coa_templates set import_basis = case when code in ('5122', '5125', '5126', '5127') then 'quantity' else 'value' end where parent_code = '512';

-- ================================================================ private.import_account_guard
-- Insert: onboarding copies the template but not its basis; the basis comes from the row of the same code and name, and only for an account with the flag that nothing but the
-- template sets. Update: an import account stays a plain active expense leaf. account_mappings: no key is mapped to one.
create function private.import_account_guard()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if tg_table_name = 'account_mappings' then
    if exists (select 1 from public.accounts a where a.company_id = new.company_id and a.id = new.account_id and a.import_basis is not null) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "account_id", "code": "cost_account_type"}]}';
    end if;
  elsif tg_table_name = 'pay_components' then       -- salaries are never an import expense
    if exists (select 1 from public.accounts a where a.company_id = new.company_id and a.id = new.expense_account_id and a.import_basis is not null) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "expense_account_id", "code": "import_account"}]}';
    end if;
  elsif tg_op = 'INSERT' then
    new.import_basis := (select t.import_basis from private.coa_templates t where t.code = new.code and t.name_ar = new.name_ar limit 1);
  elsif not new.is_active or new.is_group or new.type <> 'expense' or new.system_key is not null or new.is_control or new.currency <> 'SDG' then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = '{"reason": "system"}';
  end if;
  return new;
end $$;
revoke execute on function private.import_account_guard() from public, anon, authenticated;
create trigger import_account_basis before insert on public.accounts for each row
  when (new.import_basis is null and new.is_cost_sensitive and new.type = 'expense' and not new.is_group and new.code ~ '^512[0-9]$') execute function private.import_account_guard();
create trigger import_account_guard before update on public.accounts for each row when (new.import_basis is not null) execute function private.import_account_guard();
create trigger import_account_guard before insert or update on public.account_mappings for each row execute function private.import_account_guard();
create trigger import_account_guard before insert or update of expense_account_id on public.pay_components for each row when (new.expense_account_id is not null) execute function private.import_account_guard();

-- ================================================================ existing companies
-- ==== BEGIN BACKFILL T13-512 ====
do $$
declare
  r record;
  v_group text;
  v_id uuid;
begin
  for r in select g.company_id, g.id from public.accounts g where g.code = '51' and g.is_group
        and not exists (select 1 from public.accounts a where a.company_id = g.company_id and a.import_basis is not null) order by g.company_id loop
    select min(c.code) into v_group from generate_series(512, 519) n cross join lateral (select n::text as code) c
     where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code like c.code || '%');
    if v_group is null then
      raise exception 'T13: company % has no free group from 512 to 519 for the import expenses', r.company_id;
    end if;
    insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance)
    select r.company_id, r.id, v_group, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance from private.coa_templates t where t.activity_type = 'supermarket' and t.code = '512' returning id into v_id;
    insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, is_cost_sensitive, import_basis)
    select r.company_id, v_id, v_group || right(t.code, 1), t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.is_cost_sensitive, t.import_basis
      from private.coa_templates t where t.activity_type = 'supermarket' and t.parent_code = '512' order by t.code;
  end loop;
end $$;
-- ==== END BACKFILL T13-512 ====

-- ================================================================ public.import_account_set: a method, or null: no longer an account of import expenses
create function public.import_account_set(p_company_id uuid, p_account_id uuid, p_basis text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_a public.accounts%rowtype;
  v_code text;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_basis not in ('value', 'weight', 'quantity') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "basis", "code": "invalid"}]}';
  end if;
  select * into v_a from public.accounts a where a.company_id = p_company_id and a.id = p_account_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if (v_a.import_basis is null) <> (p_basis is null) then
    v_code := case
      when p_basis is not null and (v_a.type <> 'expense' or v_a.is_group or not v_a.is_active or v_a.system_key is not null or v_a.is_control or v_a.currency <> 'SDG'
        or exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = v_a.id)
        or exists (select 1 from public.taxes t where t.company_id = p_company_id and v_a.id in (t.account_in, t.account_out))
        or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_a.id)
        or exists (select 1 from public.pay_components c where c.company_id = p_company_id and v_a.id in (c.expense_account_id, c.liability_account_id))) then 'not_expense'
      when exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = v_a.id) then 'has_entries' end;
    if v_code is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'account_id', 'code', v_code)))::text;
    end if;
  end if;
  update public.accounts a set import_basis = p_basis, is_cost_sensitive = a.is_cost_sensitive or p_basis is not null, updated_at = now(), updated_by = auth.uid()
   where a.company_id = p_company_id and a.id = v_a.id and a.import_basis is distinct from p_basis;
  return jsonb_build_object('id', v_a.id, 'import_basis', p_basis);
end $$;
revoke execute on function public.import_account_set(uuid, uuid, text) from public, anon;
grant execute on function public.import_account_set(uuid, uuid, text) to authenticated;
