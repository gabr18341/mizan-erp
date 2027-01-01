-- T013 PR 4b, file 1: a supplier's bill for a service of an import (IEX): what is owed to him with its tax and its due date. Written by the two functions of file 2 only, read by who reads
-- purchase invoices. An account of import expenses may be that of customs: no service tax on it. Nothing writes the table yet: safe alone.
set local lock_timeout = '5s';

create table public.purchase_expenses (
  id uuid primary key,
  company_id uuid not null references public.companies (id) on delete restrict,
  branch_id uuid not null,
  number text not null,
  account_id uuid not null,
  supplier_id uuid not null,
  currency text not null check (currency in ('SDG', 'USD')),             -- the supplier's
  amount numeric(20,2) not null check (amount > 0),                      -- before tax: he is owed amount + tax_amount
  tax_amount numeric(20,2) not null,
  exchange_rate numeric(20,8) not null check (exchange_rate > 0),
  amount_base numeric(20,2) not null check (amount_base > 0),            -- pounds on the account
  tax_base numeric(20,2) not null check (tax_base >= 0),                 -- pounds on the account of deductible tax
  expense_date date not null,
  document_date date,                                                    -- the day on his own paper
  due_date date,                                                         -- null only for a supplier without terms: due on its date
  known_due_date date generated always as (coalesce(due_date, document_date)) stored,
  reference text check (char_length(reference) between 1 and 60),        -- the number on his own paper
  description text check (char_length(description) between 1 and 300),
  attachment_path text check (char_length(attachment_path) <= 500),
  status text not null default 'posted' check (status in ('posted', 'cancelled')),
  client_request_id uuid not null,
  request_hash text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  journal_entry_id uuid not null,
  created_at timestamptz not null,       -- the moment after the locks, no default: it orders his debts of one day
  created_by uuid not null,
  updated_at timestamptz not null default now(),
  cancelled_at timestamptz, cancelled_by uuid, cancel_date date, cancel_reason text check (char_length(cancel_reason) between 1 and 400), cancel_request_id uuid, reversal_entry_id uuid,
  constraint purchase_expenses_tax_rule check (tax_amount >= 0 and tax_amount < amount and (tax_base > 0) = (tax_amount > 0)),
  constraint purchase_expenses_rate_rule check (currency = 'USD' or exchange_rate = 1),
  constraint purchase_expenses_due_rule check (due_date >= coalesce(document_date, expense_date)),
  constraint purchase_expenses_status_rule check (num_nonnulls(cancelled_at, cancelled_by, cancel_date, cancel_reason, cancel_request_id, reversal_entry_id) = case status when 'cancelled' then 6 else 0 end),
  unique (company_id, id), unique (company_id, number), unique (company_id, client_request_id), unique (company_id, cancel_request_id), unique (company_id, journal_entry_id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, account_id) references public.accounts (company_id, id) on delete restrict,
  foreign key (company_id, supplier_id) references public.suppliers (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict);
create index on public.purchase_expenses (company_id, branch_id);
create index on public.purchase_expenses (company_id, account_id);
create index on public.purchase_expenses (company_id, supplier_id);
create index on public.purchase_expenses (company_id, reversal_entry_id);
create index on public.purchase_expenses (company_id, attachment_path) where attachment_path is not null;

alter table public.purchase_expenses enable row level security;
alter table public.purchase_expenses force row level security;
revoke all on public.purchase_expenses from public, anon, authenticated;
grant select on public.purchase_expenses to authenticated;
create policy purchase_expenses_select on public.purchase_expenses for select to authenticated       -- the rule of purchase_invoices_select
  using ((select private.can_access_branch(company_id, branch_id)) and (select private.has_permission(company_id, 'inventory.cost.view'))
    and ((select private.has_permission(company_id, 'purchases.invoice.post')) or (select private.has_permission(company_id, 'purchases.order.create'))));
create policy mfa_aal2 on public.purchase_expenses as restrictive for select to authenticated using ((select private.mfa_satisfied()));
-- known_due_date is in the list because a generated column is still empty in a trigger before the write; it follows two columns that are not in it
create trigger purchase_expenses_guard before update or delete on public.purchase_expenses for each row execute function private.purchase_document_guard(
  'posted>cancelled', 'status', 'updated_at', 'known_due_date', 'cancelled_at', 'cancelled_by', 'cancel_date', 'cancel_reason', 'cancel_request_id', 'reversal_entry_id');
create trigger audit_purchase_expenses after insert or update or delete on public.purchase_expenses for each row execute function private.audit_trigger();

-- ================================================================ the picture of a bill: who reads the bill (latest earlier text: 20270113000019)
drop policy payment_attachments_select on storage.objects;
create policy payment_attachments_select on storage.objects for select to authenticated
  using (bucket_id = 'payment-attachments' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then (exists (select 1 from public.document_payments p
                            where p.company_id = ((storage.foldername(name))[1])::uuid and p.attachment_path = name)
                   or exists (select 1 from public.vouchers v
                               where v.company_id = ((storage.foldername(name))[1])::uuid and v.attachment_path = name)
                   or exists (select 1 from public.purchase_expenses b
                               where b.company_id = ((storage.foldername(name))[1])::uuid and b.attachment_path = name)
                   or exists (select 1 from public.sales_invoices i
                               where i.company_id = ((storage.foldername(name))[1])::uuid and i.status = 'draft'
                                 and i.draft_payments @> jsonb_build_array(jsonb_build_object('attachment_path', name))))
             else false end));

-- ================================================================ customs: the account on which no service tax is taken
alter table public.accounts add column import_customs boolean not null default false;
alter table private.coa_templates add column import_customs boolean not null default false;
update private.coa_templates set import_customs = true where parent_code = '512' and code = '5121';

-- a new company's account gets it where it gets its basis
-- ================================================================ private.import_account_guard (latest earlier body: 20270203000002_import_accounts.sql)
create or replace function private.import_account_guard()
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
    new.import_basis := (select t.import_basis from private.coa_templates t where t.code = new.code and t.name_ar = new.name_ar limit 1);/*T13-4b>*/
    new.import_customs := exists (select 1 from private.coa_templates t where t.code = new.code and t.name_ar = new.name_ar and t.import_customs);/*<T13-4b*/
  elsif not new.is_active or new.is_group or new.type <> 'expense' or new.system_key is not null or new.is_control or new.currency <> 'SDG' then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = '{"reason": "system"}';
  end if;
  return new;
end $$;

-- existing companies: a mark of the system, not a user's edit: no row in the log
alter table public.accounts disable trigger audit_accounts;
-- ==== BEGIN BACKFILL T13-CUSTOMS ====
update public.accounts a
   set import_customs = true
  from public.accounts g
 where g.company_id = a.company_id and g.id = a.parent_id and g.code ~ '^51[2-9]$' and g.name_ar = 'مصاريف الاستيراد'
   and a.code = g.code || '1' and a.import_basis is not null and not a.import_customs;
-- ==== END BACKFILL T13-CUSTOMS ====
alter table public.accounts enable trigger audit_accounts;
