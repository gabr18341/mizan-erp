-- T013 PR 4a, file 1: what a purchase from abroad says of itself (the flag, the terms, the bill of lading, the customs number), and what such a purchase may not be: received at
-- once, in pounds, taxed, or with extra costs of its own. No existing row changes: safe alone.
set local lock_timeout = '5s';

alter table public.purchase_invoices add column is_import boolean not null default false, add column incoterm text, add column bill_of_lading text, add column customs_declaration_no text;
alter table public.purchase_invoices
  add constraint purchase_invoices_import_rule check (not is_import or receipt_mode = 'later' and currency = 'USD') not valid,
  add constraint purchase_invoices_import_fields_rule check (is_import or incoterm is null and bill_of_lading is null and customs_declaration_no is null) not valid,
  add constraint purchase_invoices_incoterm_check check (incoterm in ('EXW', 'FOB', 'CIF')) not valid,
  add constraint purchase_invoices_bill_of_lading_check check (char_length(bill_of_lading) between 1 and 60) not valid,
  add constraint purchase_invoices_customs_declaration_no_check check (char_length(customs_declaration_no) between 1 and 60) not valid;

-- ================================================================ private.purchase_import_guard: for a page or an RPC that does not know the import
create function private.purchase_import_guard()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text;
begin
  if tg_table_name = 'purchase_invoices' then
    v_reason := case when new.receipt_mode <> 'later' then 'import_is_later' when new.currency <> 'USD' then 'import_usd_only' end;
  elsif exists (select 1 from public.purchase_invoices i where i.company_id = new.company_id and i.is_import
                   and i.id = (to_jsonb(new) ->> case tg_table_name when 'purchase_returns' then 'original_invoice_id' else 'invoice_id' end)::uuid) then
    v_reason := case tg_table_name when 'purchase_invoice_extra_costs' then 'import_expenses_after' else 'import_no_tax' end;
  end if;
  if v_reason is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', v_reason)))::text;
  end if;
  return new;
end $$;
revoke execute on function private.purchase_import_guard() from public, anon, authenticated;
create trigger import_guard before update on public.purchase_invoices for each row when (new.is_import) execute function private.purchase_import_guard();
create trigger import_guard before insert on public.purchase_invoice_lines for each row when (new.tax_id is not null) execute function private.purchase_import_guard();
create trigger import_guard before insert on public.purchase_invoice_extra_costs for each row execute function private.purchase_import_guard();
create trigger import_guard before insert on public.purchase_returns for each row when (new.kind = 'price_credit' and new.tax_total > 0) execute function private.purchase_import_guard();

-- ================================================================ public.purchase_import_set: the whole of it, on a draft or a posted purchase; what is absent is emptied
create function public.purchase_import_set(p_company_id uuid, p_invoice_id uuid, p_import jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_i public.purchase_invoices%rowtype;
  v_is boolean := p_import -> 'is_import' = 'true'::jsonb;
begin
  perform private.authorize(p_company_id, 'purchases.invoice.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  select * into v_i from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.invoice.post', v_i.branch_id);
  if v_i.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_i.status)::text;
  end if;
  if jsonb_typeof(p_import) is distinct from 'object' then
    v_errors := '[{"field": "import", "code": "invalid"}]';
  else
    select coalesce(jsonb_agg(jsonb_build_object('field', q.f, 'code', q.c) order by q.f collate "C"), '[]'::jsonb) into v_errors
      from (select k as f, case when k not in ('incoterm', 'bill_of_lading', 'customs_declaration_no') then 'unknown' else 'invalid' end as c from jsonb_each(p_import) e(k, v)
             where k not in ('is_import', 'incoterm', 'bill_of_lading', 'customs_declaration_no')
                or k <> 'is_import' and jsonb_typeof(v) <> 'null' and (not v_is or jsonb_typeof(v) <> 'string' or char_length(btrim(v #>> '{}')) > 60 or k = 'incoterm' and v #>> '{}' not in ('EXW', 'FOB', 'CIF'))
            union all select 'is_import', 'invalid' where jsonb_typeof(p_import -> 'is_import') is distinct from 'boolean') q;
  end if;
  if v_is and v_errors = '[]' then
    select coalesce(jsonb_agg(jsonb_build_object('field', q.f, 'code', q.c)), '[]'::jsonb) into v_errors
      from (values ('receipt_mode', 'import_is_later', v_i.receipt_mode <> 'later'), ('supplier_id', 'import_usd_only', v_i.currency <> 'USD'),
                   ('tax_id', 'import_no_tax', exists (select 1 from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_i.id and l.tax_id is not null)),
                   ('extra_costs', 'import_expenses_after', exists (select 1 from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_i.id))) q(f, c, bad) where q.bad;
  end if;
  if v_errors <> '[]' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  update public.purchase_invoices i set is_import = v_is, incoterm = p_import ->> 'incoterm', bill_of_lading = nullif(btrim(p_import ->> 'bill_of_lading'), ''),
         customs_declaration_no = nullif(btrim(p_import ->> 'customs_declaration_no'), ''), updated_at = now(), updated_by = auth.uid()
   where i.company_id = p_company_id and i.id = v_i.id returning * into v_i;
  return jsonb_build_object('id', v_i.id, 'is_import', v_i.is_import, 'incoterm', v_i.incoterm, 'bill_of_lading', v_i.bill_of_lading, 'customs_declaration_no', v_i.customs_declaration_no, 'updated_at', v_i.updated_at);
end $$;
revoke execute on function public.purchase_import_set(uuid, uuid, jsonb) from public, anon;
grant execute on function public.purchase_import_set(uuid, uuid, jsonb) to authenticated;
