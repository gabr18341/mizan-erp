-- T009 PR C, 1: the customer's purchase order number on the sales invoice and the quote (رقم أمر شراء العميل).
-- Every change of a copied body stands between /*T9-C>*/ and /*<T9-C*/; without the marked parts a body is its latest earlier one
-- (scripts/__tests__/t9c-bodies.test.mjs).
--
-- Decisions
--   A. sales_invoices.customer_po_number and sales_quotes.customer_po_number: text 1..60, trimmed, no control or bidi character, Arabic-Indic and Persian
--      digits stored as ASCII; null = none. Two documents may carry the same number (one order is often delivered in parts), so it is not unique.
--   B. The key customer_po_number (string or null) in sales_invoice_save_draft and sales_quote_save. Refused: {field: customer_po_number, code: invalid,
--      max: 60}. A key that is not sent keeps what is stored, so a page opened before this release does not clear it. Both answers carry it.
--   C. On a quote it may be sent without the lines, as the notes are: a customer's order usually comes when he accepts, and an accepted quote's lines are
--      closed. A converted quote is final, and a posted invoice too (sales_doc_guard): corrected there by cancelling, as every field of it.
--   D. sales_quote_to_invoice copies it to the draft invoice. There is no sales order between the two in this system.
--   E. A till sale has none (private.pos_invoice_apply is not touched).
--   F. The lists search it in part, any case. Under row level security a pattern reaches no index (ilike is not leakproof: the policy's functions run first,
--      on every numbered document of the company), so two functions search: they check the member, the second step, the permission and the branches ONCE, as
--      the tables' policies do, and find the rows by a trigram index (pg_trgm, as the names of the customers and the items). They return the documents
--      themselves, which the lists filter, order and page as they do the table. Every column of both tables is readable by who sees the row.
-- New: public.sales_invoices_by_po(uuid, text), public.sales_quotes_by_po(uuid, text) (scripts/rpc-signatures.json 198 -> 200).
-- Redefined (same signatures, volatility, security, settings and grants): public.sales_invoice_save_draft, public.sales_quote_save,
--   public.sales_quote_to_invoice.
set local lock_timeout = '5s';

alter table public.sales_invoices add column customer_po_number text
  constraint sales_invoices_customer_po_number_check check (customer_po_number is null or (
    char_length(customer_po_number) between 1 and 60 and customer_po_number !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
    and customer_po_number !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'));
comment on column public.sales_invoices.customer_po_number is 'T009: the number of the customer''s own purchase order (optional). Printed on the paper and its link, and searched.';
alter table public.sales_quotes add column customer_po_number text
  constraint sales_quotes_customer_po_number_check check (customer_po_number is null or (
    char_length(customer_po_number) between 1 and 60 and customer_po_number !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
    and customer_po_number !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'));
comment on column public.sales_quotes.customer_po_number is 'T009: the number of the customer''s own purchase order (optional). Printed on the paper and its link, and searched.';
create index sales_invoices_customer_po_trgm_idx on public.sales_invoices using gin (customer_po_number extensions.gin_trgm_ops);
create index sales_quotes_customer_po_trgm_idx on public.sales_quotes using gin (customer_po_number extensions.gin_trgm_ops);

-- ---------------------------------------------------------------- the search of the invoices (F)
create function public.sales_invoices_by_po(p_company_id uuid, p_q text)
returns setof public.sales_invoices
language plpgsql volatile security definer set search_path = ''
as $mzpo$
declare
  v_member uuid;
  v_q text := private.trim_ws(private.customer_number_text(p_q));
  v_branches uuid[];
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- what the table's own policy asks for (the second step of the session: private.authorize)
  if not (private.has_permission(p_company_id, 'sales.invoice.create')
          or private.has_permission(p_company_id, 'sales.invoice.post')
          or private.has_permission(p_company_id, 'sales.invoice.cancel')
          or private.has_permission(p_company_id, 'sales.receipt.post')
          or private.has_permission(p_company_id, 'pos.use')
          or private.has_permission(p_company_id, 'reports.profit.view')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'sales.invoice.create')::text;
  end if;
  if coalesce(v_q, '') = '' or char_length(v_q) > 60 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'q', 'code', 'invalid', 'max', 60)))::text;
  end if;
  v_branches := array(select b.id from public.branches b where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id));
  v_q := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';   -- nothing typed is a wildcard
  return query select i.* from public.sales_invoices i
                where i.company_id = p_company_id and i.branch_id = any (v_branches) and i.customer_po_number ilike v_q;
end $mzpo$;
revoke execute on function public.sales_invoices_by_po(uuid, text) from public, anon;
grant execute on function public.sales_invoices_by_po(uuid, text) to authenticated;

-- ---------------------------------------------------------------- the search of the quotes (F)
create function public.sales_quotes_by_po(p_company_id uuid, p_q text)
returns setof public.sales_quotes
language plpgsql volatile security definer set search_path = ''
as $mzpo$
declare
  v_member uuid;
  v_q text := private.trim_ws(private.customer_number_text(p_q));
  v_branches uuid[];
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- what the table's own policy asks for (the second step of the session: private.authorize)
  if not (private.has_permission(p_company_id, 'sales.invoice.create')
          or private.has_permission(p_company_id, 'sales.invoice.post')
          or private.has_permission(p_company_id, 'pos.use')
          or private.has_permission(p_company_id, 'reports.profit.view')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'sales.invoice.create')::text;
  end if;
  if coalesce(v_q, '') = '' or char_length(v_q) > 60 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'q', 'code', 'invalid', 'max', 60)))::text;
  end if;
  v_branches := array(select b.id from public.branches b where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id));
  v_q := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';   -- nothing typed is a wildcard
  return query select q.* from public.sales_quotes q
                where q.company_id = p_company_id and q.branch_id = any (v_branches) and q.customer_po_number ilike v_q;
end $mzpo$;
revoke execute on function public.sales_quotes_by_po(uuid, text) from public, anon;
grant execute on function public.sales_quotes_by_po(uuid, text) to authenticated;

-- ================================================================ public.sales_invoice_save_draft (latest earlier body: 20270123000014_sales_item_rules.sql)
create or replace function public.sales_invoice_save_draft(p_company_id uuid, p_invoice jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_save$
declare
/*rq>*/  v_rqv jsonb;   -- expected_updated_at/*<rq*/
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_pre public.sales_invoices%rowtype;
  v_prev public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_branch uuid;
  v_bid uuid;
  v_cust public.customers%rowtype;
  v_custf boolean := false;
  v_cur text;
  v_pl uuid;
  v_allowed uuid;
  v_plr public.price_lists%rowtype;
  v_inv_date date;
  v_due date;
  v_txt text;
  v_disc numeric := 0;
  v_notes text;
  v_lines jsonb;
  v_calc jsonb;
  v_pay jsonb;
  v_pays jsonb := '[]'::jsonb;
  v_pset boolean := false;
  v_p jsonb;
  v_pi int := 0;
  v_n0 int;
  v_cash uuid;
  v_hash text;
  v_replay boolean := false;
  v_rate numeric;
  v_lr numeric;
  v_prate numeric;
  v_tz text;
  v_warn jsonb := '[]'::jsonb;
/*T9-C>*/  v_po text;     -- the customer's purchase order number/*<T9-C*/
/*T9-B>*/  v_min jsonb;   -- the lines under the items' lowest price/*<T9-B*/
begin
  perform private.authorize(p_company_id, 'sales.invoice.create');

  -- ---------------------------------------------------------------- shape
  if p_invoice is null or jsonb_typeof(p_invoice) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rqv := p_invoice -> 'expected_updated_at';
  p_invoice := p_invoice - 'expected_updated_at';
/*<rq*/
  for v_k in select k from jsonb_object_keys(p_invoice) k loop
    if v_k not in ('id', 'request_id', 'branch_id', 'warehouse_id', 'customer_id', 'invoice_date', 'due_date', 'price_list_id', 'currency', 'discount', 'notes',/*T9-C>*/ 'customer_po_number',/*<T9-C*/
                   'lines', 'payments') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_invoice -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_invoice -> 'request_id') = 'string' and (p_invoice ->> 'request_id') ~* c_uuid then
      v_req := (p_invoice ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_invoice -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_invoice -> 'id') = 'string' and (p_invoice ->> 'id') ~* c_uuid then
      v_id := (p_invoice ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_invoice -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the stored draft's branch
  if v_id is not null then
    select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'sales.invoice.create', v_pre.branch_id);
  end if;
  v_hash := md5((p_invoice - 'request_id' - 'id')::text);

  -- ---------------------------------------------------------------- the replay of a creation, after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('sales_invoice_save_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.sales_invoices i where i.company_id = p_company_id and i.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'sales.invoice.create', v_prev.branch_id);
      if v_prev.created_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- S7: only the creator, or a member who may cancel drafts at this branch, replaces a draft
    if v_id is not null and v_pre.created_by is distinct from v_uid
       and not (private.has_permission(p_company_id, 'sales.invoice.cancel') and private.can_access_branch(p_company_id, v_pre.branch_id)) then
      raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
    end if;
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;

    -- -------------------------------------------------------------- warehouse and branch
    if coalesce(jsonb_typeof(p_invoice -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'branch_id') <> 'string' or (p_invoice ->> 'branch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
      elsif not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = (p_invoice ->> 'branch_id')::uuid) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      else
        v_bid := (p_invoice ->> 'branch_id')::uuid;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'warehouse_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'warehouse_id') <> 'string' or (p_invoice ->> 'warehouse_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
      else
        select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_invoice ->> 'warehouse_id')::uuid for key share;   -- O29: a stop waits for this save
        v_whf := found;
        if not v_whf then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
        end if;
      end if;
    elsif v_bid is not null then
      select * into v_wh from public.warehouses w
       where w.company_id = p_company_id and w.branch_id = v_bid and w.kind = 'normal' and w.is_default_sales and w.is_active for key share;
      v_whf := found;
      if not v_whf then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
      end if;
    elsif v_id is not null then
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_pre.warehouse_id for key share;
      v_whf := found;
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    end if;
    if v_whf then
      if v_wh.kind = 'transit' or v_wh.branch_id is null then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
        v_whf := false;
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_wh.id);
      elsif v_bid is not null and v_wh.branch_id <> v_bid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'mismatch');
      end if;
    end if;
    if v_whf then
      v_branch := v_wh.branch_id;
      perform private.authorize(p_company_id, 'sales.invoice.create', v_branch);
    end if;

    -- -------------------------------------------------------------- customer, currency, price list
    if coalesce(jsonb_typeof(p_invoice -> 'customer_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'customer_id') <> 'string' or (p_invoice ->> 'customer_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
      else
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = (p_invoice ->> 'customer_id')::uuid for key share;
        v_custf := found;
        if not v_custf then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
        end if;
      end if;
    elsif v_id is not null and not (p_invoice ? 'customer_id') then
      select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_pre.customer_id for key share;
      v_custf := found;
    else
      select * into v_cust from public.customers c where c.company_id = p_company_id and c.is_cash_customer for key share;
      v_custf := found;
      if not v_custf then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
      end if;
    end if;
    if v_custf then
      if not v_cust.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
      elsif v_branch is not null and not v_cust.all_branches
            and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_branch) then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
      end if;
      v_cur := v_cust.currency;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'currency'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'currency') <> 'string' or (p_invoice ->> 'currency') not in ('SDG', 'USD') then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
      elsif v_cur is not null and (p_invoice ->> 'currency') <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
      end if;
    end if;
    -- the price list (ruling S21): the customer's default list (the company's default list when the customer has none, and for the cash customer). Another
    -- list needs pos.price.override (not_customer_list {price_list_id: the allowed one}); omitted or null = the allowed one, filled here.
    if coalesce(jsonb_typeof(p_invoice -> 'price_list_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'price_list_id') <> 'string' or (p_invoice ->> 'price_list_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
      else
        select * into v_plr from public.price_lists l where l.company_id = p_company_id and l.id = (p_invoice ->> 'price_list_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
        elsif not v_plr.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'inactive');
        else
          v_pl := v_plr.id;
        end if;
      end if;
    end if;
    if v_custf then
      v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.id = v_cust.price_list_id and l.is_active);
      if v_allowed is null then                                           -- no list, or the customer's list is stopped: the company default list
        v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.is_default);
        if v_cust.price_list_id is not null then
          v_warn := v_warn || jsonb_build_object('code', 'CUSTOMER_LIST_INACTIVE', 'detail', jsonb_build_object('price_list_id', v_cust.price_list_id));
        end if;
      end if;
      if v_pl is null then
        v_pl := v_allowed;
      elsif v_pl is distinct from v_allowed and not private.has_permission(p_company_id, 'pos.price.override') then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_allowed);
      end if;
    end if;

    -- -------------------------------------------------------------- dates, discount, notes
    if coalesce(jsonb_typeof(p_invoice -> 'invoice_date'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'invoice_date') = 'string' and (p_invoice ->> 'invoice_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_inv_date := (p_invoice ->> 'invoice_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'invalid');
      end if;
      if v_inv_date is not null and v_inv_date > (now() at time zone v_tz)::date then
        v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'due_date'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'due_date') = 'string' and (p_invoice ->> 'due_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_due := (p_invoice ->> 'due_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'discount'), 'null') <> 'null' then
      v_txt := case when jsonb_typeof(p_invoice -> 'discount') in ('number', 'string') then p_invoice ->> 'discount' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
        v_disc := v_txt::numeric;
      else
        v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'notes') = 'string' and char_length(btrim(p_invoice ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_invoice ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;

/*T9-C>*/    -- the customer's own purchase order number: digits as ASCII, trimmed; blank = none; a key that is not sent keeps what is stored
    if coalesce(jsonb_typeof(p_invoice -> 'customer_po_number'), 'null') <> 'null' then
      v_po := case when jsonb_typeof(p_invoice -> 'customer_po_number') = 'string' then private.trim_ws(private.customer_number_text(p_invoice ->> 'customer_po_number')) end;
      if v_po is null or char_length(v_po) > 60 or v_po ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
        v_errors := v_errors || jsonb_build_object('field', 'customer_po_number', 'code', 'invalid', 'max', 60);
      end if;
      v_po := nullif(v_po, '');
    end if;/*<T9-C*/
    -- -------------------------------------------------------------- lines
    -- the USD rate in force on the invoice date (today's for a draft without a date) converts USD-priced items to the invoice currency and back
    begin
      v_lr := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_inv_date));
    exception when sqlstate 'P0001' then
      v_lr := null;
    end;
    v_calc := private.sales_doc_lines(p_company_id, v_lines, v_disc, true, v_branch, v_pl, v_cur, v_lr, private.has_permission(p_company_id, 'pos.price.override'));
    v_errors := v_errors || (v_calc -> 'errors');
    v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;      -- the rate the converted prices were resolved at (PRICE_RATE_CHANGED at post)
/*T9-B>*/    -- an item that is not for sale is refused (transfers, counts and returns take it; what is already posted stands)
    v_errors := v_errors || (select coalesce(jsonb_agg(jsonb_build_object('line', e.n, 'field', 'item_id', 'code', 'not_sellable') order by e.n), '[]'::jsonb)
                               from jsonb_array_elements(v_lines) with ordinality e(l, n)
                               join public.items i on i.company_id = p_company_id
                                    and i.id = case when jsonb_typeof(e.l) = 'object' and (e.l ->> 'item_id') ~* c_uuid then (e.l ->> 'item_id')::uuid end
                              where not i.is_sellable);
    if jsonb_array_length(v_errors) = 0 then
      v_min := private.min_price_lines(p_company_id, v_cur, v_lr, v_calc -> 'rows');
      if v_min <> '[]'::jsonb then
        v_warn := v_warn || jsonb_build_object('code', 'BELOW_MIN_PRICE', 'detail', jsonb_build_object('lines', v_min));
      end if;
    end if;/*<T9-B*/

    -- -------------------------------------------------------------- payments (the shape only; the amounts are judged at post)
    if p_invoice ? 'payments' then
      v_pset := true;
      v_pay := p_invoice -> 'payments';
      if jsonb_typeof(v_pay) = 'null' then
        v_pay := '[]'::jsonb;
      end if;
      if jsonb_typeof(v_pay) <> 'array' or jsonb_array_length(v_pay) > 10 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid');
      else
        for v_p in select e from jsonb_array_elements(v_pay) e loop
          v_pi := v_pi + 1;
          v_n0 := jsonb_array_length(v_errors);
          if jsonb_typeof(v_p) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
            continue;
          end if;
          for v_k in select k from jsonb_object_keys(v_p) k loop
            if v_k not in ('method', 'amount', 'currency', 'cash_account_id', 'reference', 'attachment_path') then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'unknown');
            end if;
          end loop;
          if jsonb_typeof(v_p -> 'method') is distinct from 'string' or (v_p ->> 'method') not in ('cash', 'bank', 'credit', 'cash_usd') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_invalid');
          end if;
          v_txt := case when jsonb_typeof(v_p -> 'amount') in ('number', 'string') then v_p ->> 'amount' end;
          if v_txt is null or v_txt !~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' or v_txt::numeric <= 0 then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'amount_invalid');
          end if;
          if jsonb_typeof(v_p -> 'currency') is distinct from 'string' or (v_p ->> 'currency') not in ('SDG', 'USD') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_invalid');
          end if;
          if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
            if jsonb_typeof(v_p -> 'cash_account_id') <> 'string' or (v_p ->> 'cash_account_id') !~* c_uuid then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_invalid');
            elsif not exists (select 1 from public.cash_accounts a where a.company_id = p_company_id and a.id = (v_p ->> 'cash_account_id')::uuid) then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
            end if;
          end if;
          if coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null'
             and (jsonb_typeof(v_p -> 'reference') <> 'string' or char_length(v_p ->> 'reference') > 120) then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'reference_invalid');
          end if;
          if coalesce(jsonb_typeof(v_p -> 'attachment_path'), 'null') <> 'null'
             and (jsonb_typeof(v_p -> 'attachment_path') <> 'string' or char_length(v_p ->> 'attachment_path') > 500
                  or (v_p ->> 'attachment_path') not like p_company_id::text || '/%') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'attachment_invalid');
          end if;
          if jsonb_array_length(v_errors) = v_n0 then
            v_pays := v_pays || (jsonb_build_object('method', v_p ->> 'method', 'amount', (v_p ->> 'amount')::numeric, 'currency', v_p ->> 'currency')
              || case when coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then jsonb_build_object('cash_account_id', lower(v_p ->> 'cash_account_id')) else '{}'::jsonb end
              || case when coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' then jsonb_build_object('reference', v_p ->> 'reference') else '{}'::jsonb end
              || case when coalesce(jsonb_typeof(v_p -> 'attachment_path'), 'null') <> 'null' then jsonb_build_object('attachment_path', v_p ->> 'attachment_path') else '{}'::jsonb end);
          end if;
        end loop;
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the document (its row is the first lock)
    if v_id is null then
      insert into public.sales_invoices (company_id, branch_id, warehouse_id, invoice_date, due_date, customer_id, price_list_id, currency, price_rate, invoice_discount,
                                         subtotal, discount_total, tax_total, total, status, draft_payments, notes, client_request_id, request_hash, created_by, updated_by/*T9-C>*/, customer_po_number/*<T9-C*/)
      values (p_company_id, v_branch, v_wh.id, v_inv_date, v_due, v_cust.id, v_pl, v_cur, v_prate, v_disc,
              (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
              'draft', case when v_pset then v_pays else '[]'::jsonb end, v_notes, v_req, v_hash, v_uid, v_uid/*T9-C>*/, v_po/*<T9-C*/)
      returning * into v_doc;
    else
      select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = v_id for update;
      if v_doc.status <> 'draft' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_doc.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'sales.invoice.create', v_doc.branch_id);
      end if;
/*rq>*/      perform private.draft_unchanged(v_rqv, v_doc.updated_at, coalesce(v_doc.updated_by, v_doc.created_by));
/*<rq*/
      update public.sales_invoices i
         set branch_id = v_branch, warehouse_id = v_wh.id, invoice_date = v_inv_date, due_date = v_due, customer_id = v_cust.id, price_list_id = v_pl,
             currency = v_cur, price_rate = v_prate, invoice_discount = v_disc, subtotal = (v_calc ->> 'subtotal')::numeric, discount_total = (v_calc ->> 'discount_total')::numeric,
             tax_total = (v_calc ->> 'tax_total')::numeric, total = (v_calc ->> 'total')::numeric, notes = v_notes,/*T9-C>*/ customer_po_number = case when p_invoice ? 'customer_po_number' then v_po else i.customer_po_number end,/*<T9-C*/
             draft_payments = case when v_pset then v_pays else i.draft_payments end, updated_at = clock_timestamp(), updated_by = v_uid   -- the draft's VERSION (approvals are bound to it): clock, not transaction time
       where i.company_id = p_company_id and i.id = v_id and i.status = 'draft'
       returning * into v_doc;
      delete from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
    end if;
    insert into public.sales_invoice_lines (company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                            tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total, batch_id, weight_from_barcode)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
           (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric, (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric,
           (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
           (x ->> 'line_total')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'weight_from_barcode')::boolean
      from jsonb_array_elements(v_calc -> 'rows') x;
    perform private.audit_event(p_company_id, 'sales_invoice_save_draft', 'sales_invoices', v_doc.id, null,
      jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'lines', jsonb_array_length(v_calc -> 'rows'), 'created', v_id is null)
        -- S7: a take-over names the creator whose draft was replaced
        || case when v_id is not null and v_pre.created_by is distinct from v_uid then jsonb_build_object('taken_over_from', v_pre.created_by) else '{}'::jsonb end);
  end if;

  if v_doc.currency = 'USD' then
    begin
      v_rate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_doc.invoice_date));
    exception when sqlstate 'P0001' then
      v_rate := null;
      v_warn := v_warn || jsonb_build_object('code', 'RATE_MISSING');
    end;
  else
    v_rate := 1;
  end if;
  return jsonb_build_object('id', v_doc.id,/*rq>*/ 'updated_at', v_doc.updated_at,/*<rq*/ 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'warehouse_id', v_doc.warehouse_id,
    'customer_id', v_doc.customer_id, 'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'price_list_id', v_doc.price_list_id,
    'currency', v_doc.currency, 'exchange_rate', v_rate, 'invoice_discount', v_doc.invoice_discount, 'subtotal', v_doc.subtotal,
    'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', case when v_rate is null then null else private.round_money(v_doc.total * v_rate) end, 'notes', v_doc.notes,/*T9-C>*/ 'customer_po_number', v_doc.customer_po_number,/*<T9-C*/
    'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_unit_id', l.item_unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_price', l.unit_price, 'list_price', l.list_price, 'discount', l.discount, 'header_discount', l.header_discount,
                       'tax_id', l.tax_id, 'tax_rate', l.tax_rate, 'tax_amount', l.tax_amount, 'net', l.net, 'line_total', l.line_total, 'batch_id', l.batch_id)
                     order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'payments', coalesce(v_doc.draft_payments, '[]'::jsonb), 'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsi_save$;

-- ================================================================ public.sales_quote_save (latest earlier body: 20270123000014_sales_item_rules.sql)
create or replace function public.sales_quote_save(p_company_id uuid, p_quote jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_qsave$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_pre public.sales_quotes%rowtype;
  v_prev public.sales_quotes%rowtype;
  v_doc public.sales_quotes%rowtype;
  v_branch uuid;
  v_cust public.customers%rowtype;
  v_custf boolean := false;
  v_pl uuid;
  v_allowed uuid;
  v_prate numeric;
  v_warn jsonb := '[]'::jsonb;
/*T9-C>*/  v_po text;     -- the customer's purchase order number/*<T9-C*/
/*T9-B>*/  v_min jsonb;   -- the lines under the items' lowest price/*<T9-B*/
  v_plr public.price_lists%rowtype;
  v_qd date;
  v_vu date;
  v_txt text;
  v_disc numeric := 0;
  v_notes text;
  v_status text;
  v_lines jsonb;
  v_calc jsonb;
  v_lr numeric;
  v_hash text;
  v_replay boolean := false;
  v_tz text;
  v_has_lines boolean;
  v_number text;
begin
  perform private.authorize(p_company_id, 'sales.invoice.create');
  if p_quote is null or jsonb_typeof(p_quote) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'quote', 'code', 'invalid')))::text;
  end if;
  v_has_lines := p_quote ? 'lines';
  for v_k in select k from jsonb_object_keys(p_quote) k loop
    if v_k not in ('id', 'request_id', 'branch_id', 'customer_id', 'quote_date', 'valid_until', 'price_list_id', 'currency', 'discount', 'notes',/*T9-C>*/ 'customer_po_number',/*<T9-C*/ 'status', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif not v_has_lines and v_k not in ('id', 'request_id', 'valid_until', 'notes',/*T9-C>*/ 'customer_po_number',/*<T9-C*/ 'status') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'needs_lines');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_quote -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_quote -> 'request_id') = 'string' and (p_quote ->> 'request_id') ~* c_uuid then
      v_req := (p_quote ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_quote -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_quote -> 'id') = 'string' and (p_quote ->> 'id') ~* c_uuid then
      v_id := (p_quote ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  if v_has_lines then
    v_lines := p_quote -> 'lines';
    if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    elsif jsonb_array_length(v_lines) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
    end if;
  elsif v_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_pre from public.sales_quotes q where q.company_id = p_company_id and q.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'sales.invoice.create', v_pre.branch_id);
  end if;
  v_hash := md5((p_quote - 'request_id' - 'id')::text);
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('sales_quote_save:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.sales_quotes q where q.company_id = p_company_id and q.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'sales.invoice.create', v_prev.branch_id);
      if v_prev.created_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    -- status
    if coalesce(jsonb_typeof(p_quote -> 'status'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'status') = 'string' and (p_quote ->> 'status') in ('draft', 'sent', 'accepted', 'rejected') and (v_id is not null or (p_quote ->> 'status') in ('draft', 'sent')) then
        v_status := p_quote ->> 'status';
      else
        v_errors := v_errors || jsonb_build_object('field', 'status', 'code', 'invalid');
      end if;
    end if;
    if v_id is not null then
      if v_pre.status = 'converted' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
      end if;
      if v_has_lines and v_pre.status not in ('draft', 'sent') then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
      end if;
    end if;
    -- branch
    if coalesce(jsonb_typeof(p_quote -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'branch_id') <> 'string' or (p_quote ->> 'branch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
      elsif not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = (p_quote ->> 'branch_id')::uuid) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      else
        v_branch := (p_quote ->> 'branch_id')::uuid;
      end if;
    elsif v_id is not null then
      v_branch := v_pre.branch_id;
    elsif v_has_lines then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    end if;
    if v_branch is not null then
      perform private.authorize(p_company_id, 'sales.invoice.create', v_branch);
    end if;
    if v_has_lines then
      -- customer, price list, dates, discount
      if coalesce(jsonb_typeof(p_quote -> 'customer_id'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'customer_id') <> 'string' or (p_quote ->> 'customer_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
        else
          select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = (p_quote ->> 'customer_id')::uuid for key share;
          v_custf := found;
          if not v_custf then
            v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
          end if;
        end if;
      elsif v_id is not null and not (p_quote ? 'customer_id') then
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_pre.customer_id for key share;
        v_custf := found;
      else
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.is_cash_customer for key share;
        v_custf := found;
        if not v_custf then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
        end if;
      end if;
      if v_custf then
        if not v_cust.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
        elsif v_branch is not null and not v_cust.all_branches
              and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_branch) then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'currency'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'currency') <> 'string' or (p_quote ->> 'currency') not in ('SDG', 'USD') then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
        elsif v_custf and (p_quote ->> 'currency') <> v_cust.currency then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'price_list_id'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'price_list_id') <> 'string' or (p_quote ->> 'price_list_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
        else
          select * into v_plr from public.price_lists l where l.company_id = p_company_id and l.id = (p_quote ->> 'price_list_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
          elsif not v_plr.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'inactive');
          else
            v_pl := v_plr.id;
          end if;
        end if;
      end if;
      if v_custf then                                                              -- ruling S21, as the invoice
        v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.id = v_cust.price_list_id and l.is_active);
        if v_allowed is null then                                           -- no list, or the customer's list is stopped: the company default list
          v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.is_default);
          if v_cust.price_list_id is not null then
            v_warn := v_warn || jsonb_build_object('code', 'CUSTOMER_LIST_INACTIVE', 'detail', jsonb_build_object('price_list_id', v_cust.price_list_id));
          end if;
        end if;
        if v_pl is null then
          v_pl := v_allowed;
        elsif v_pl is distinct from v_allowed and not private.has_permission(p_company_id, 'pos.price.override') then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_allowed);
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'quote_date'), 'null') <> 'null' then
        if jsonb_typeof(p_quote -> 'quote_date') = 'string' and (p_quote ->> 'quote_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          begin
            v_qd := (p_quote ->> 'quote_date')::date;
          exception when others then
            v_errors := v_errors || jsonb_build_object('field', 'quote_date', 'code', 'invalid');
          end;
        else
          v_errors := v_errors || jsonb_build_object('field', 'quote_date', 'code', 'invalid');
        end if;
      end if;
      if coalesce(jsonb_typeof(p_quote -> 'discount'), 'null') <> 'null' then
        v_txt := case when jsonb_typeof(p_quote -> 'discount') in ('number', 'string') then p_quote ->> 'discount' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
          v_disc := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid');
        end if;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_quote -> 'valid_until'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'valid_until') = 'string' and (p_quote ->> 'valid_until') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_vu := (p_quote ->> 'valid_until')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_quote -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_quote -> 'notes') = 'string' and char_length(btrim(p_quote ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_quote ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
/*T9-C>*/    -- the customer's own purchase order number: digits as ASCII, trimmed; blank = none; a key that is not sent keeps what is stored
    if coalesce(jsonb_typeof(p_quote -> 'customer_po_number'), 'null') <> 'null' then
      v_po := case when jsonb_typeof(p_quote -> 'customer_po_number') = 'string' then private.trim_ws(private.customer_number_text(p_quote ->> 'customer_po_number')) end;
      if v_po is null or char_length(v_po) > 60 or v_po ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
        v_errors := v_errors || jsonb_build_object('field', 'customer_po_number', 'code', 'invalid', 'max', 60);
      end if;
      v_po := nullif(v_po, '');
    end if;/*<T9-C*/
    if v_has_lines then
      begin
        v_lr := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_qd));
      exception when sqlstate 'P0001' then
        v_lr := null;
      end;
      v_calc := private.sales_doc_lines(p_company_id, v_lines, v_disc, false, v_branch, v_pl, v_cust.currency, v_lr, private.has_permission(p_company_id, 'pos.price.override'));
      v_errors := v_errors || (v_calc -> 'errors');
      v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;
/*T9-B>*/      -- an item that is not for sale is refused (transfers, counts and returns take it; what is already posted stands)
      v_errors := v_errors || (select coalesce(jsonb_agg(jsonb_build_object('line', e.n, 'field', 'item_id', 'code', 'not_sellable') order by e.n), '[]'::jsonb)
                                 from jsonb_array_elements(v_lines) with ordinality e(l, n)
                                 join public.items i on i.company_id = p_company_id
                                      and i.id = case when jsonb_typeof(e.l) = 'object' and (e.l ->> 'item_id') ~* c_uuid then (e.l ->> 'item_id')::uuid end
                                where not i.is_sellable);
      if jsonb_array_length(v_errors) = 0 then
        v_min := private.min_price_lines(p_company_id, v_cust.currency, v_lr, v_calc -> 'rows');
        if v_min <> '[]'::jsonb then
          v_warn := v_warn || jsonb_build_object('code', 'BELOW_MIN_PRICE', 'detail', jsonb_build_object('lines', v_min));
        end if;
      end if;/*<T9-B*/
    end if;
    if jsonb_array_length(v_errors) = 0 and v_has_lines then
      if coalesce(v_qd, case when v_id is not null then v_pre.quote_date end, (now() at time zone v_tz)::date) > coalesce(v_vu, case when p_quote ? 'valid_until' then null else v_pre.valid_until end, '9999-12-31'::date) then
        v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'before_quote_date');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    if v_id is null then
      v_number := private.next_number(p_company_id, v_branch, 'quote');
      insert into public.sales_quotes (company_id, branch_id, number, customer_id, quote_date, valid_until, currency, price_list_id, price_rate, status, invoice_discount,
                                       subtotal, discount_total, tax_total, total, notes, client_request_id, request_hash, created_by, updated_by/*T9-C>*/, customer_po_number/*<T9-C*/)
      values (p_company_id, v_branch, v_number, v_cust.id, coalesce(v_qd, (now() at time zone v_tz)::date), v_vu, v_cust.currency, v_pl, v_prate, coalesce(v_status, 'draft'), v_disc,
              (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
              v_notes, v_req, v_hash, v_uid, v_uid/*T9-C>*/, v_po/*<T9-C*/)
      returning * into v_doc;
    else
      select * into v_doc from public.sales_quotes q where q.company_id = p_company_id and q.id = v_id for update;
      if v_doc.status = 'converted' or (v_has_lines and v_doc.status not in ('draft', 'sent')) then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_has_lines then
        update public.sales_quotes q
           set branch_id = v_branch, customer_id = v_cust.id, quote_date = coalesce(v_qd, q.quote_date),
               valid_until = case when p_quote ? 'valid_until' then v_vu else q.valid_until end, currency = v_cust.currency, price_list_id = v_pl, price_rate = v_prate,
               status = coalesce(v_status, q.status), invoice_discount = v_disc, subtotal = (v_calc ->> 'subtotal')::numeric,
               discount_total = (v_calc ->> 'discount_total')::numeric, tax_total = (v_calc ->> 'tax_total')::numeric, total = (v_calc ->> 'total')::numeric,
               notes = case when p_quote ? 'notes' then v_notes else q.notes end,/*T9-C>*/ customer_po_number = case when p_quote ? 'customer_po_number' then v_po else q.customer_po_number end,/*<T9-C*/ updated_at = now(), updated_by = v_uid
         where q.company_id = p_company_id and q.id = v_id
         returning * into v_doc;
        delete from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_doc.id;
      else
        update public.sales_quotes q
           set valid_until = case when p_quote ? 'valid_until' then v_vu else q.valid_until end, status = coalesce(v_status, q.status),
               notes = case when p_quote ? 'notes' then v_notes else q.notes end,/*T9-C>*/ customer_po_number = case when p_quote ? 'customer_po_number' then v_po else q.customer_po_number end,/*<T9-C*/ updated_at = now(), updated_by = v_uid
         where q.company_id = p_company_id and q.id = v_id
         returning * into v_doc;
        if v_doc.valid_until is not null and v_doc.valid_until < v_doc.quote_date then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'valid_until', 'code', 'before_quote_date')))::text;
        end if;
      end if;
    end if;
    if v_has_lines then
      insert into public.sales_quote_lines (company_id, quote_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                            tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total)
      select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
             (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric, (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric,
             (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
             (x ->> 'line_total')::numeric
        from jsonb_array_elements(v_calc -> 'rows') x;
    end if;
    perform private.audit_event(p_company_id, 'sales_quote_save', 'sales_quotes', v_doc.id, v_doc.number,
      jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'status', v_doc.status, 'created', v_id is null));
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'customer_id', v_doc.customer_id,
    'quote_date', v_doc.quote_date, 'valid_until', v_doc.valid_until, 'price_list_id', v_doc.price_list_id, 'currency', v_doc.currency,
    'invoice_discount', v_doc.invoice_discount, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total,
    'total', v_doc.total, 'notes', v_doc.notes,/*T9-C>*/ 'customer_po_number', v_doc.customer_po_number,/*<T9-C*/ 'created', (v_id is null and not v_replay), 'warnings', v_warn,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_unit_id', l.item_unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_price', l.unit_price, 'list_price', l.list_price, 'discount', l.discount, 'header_discount', l.header_discount,
                       'tax_id', l.tax_id, 'tax_rate', l.tax_rate, 'tax_amount', l.tax_amount, 'net', l.net, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_doc.id))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsi_qsave$;

-- ================================================================ public.sales_quote_to_invoice (latest earlier body: 20270123000014_sales_item_rules.sql)
create or replace function public.sales_quote_to_invoice(p_company_id uuid, p_quote_id uuid)
returns uuid
language plpgsql security definer set search_path = ''
as $mzsi_q2i$
declare
  v_uid uuid := auth.uid();
  v_pre public.sales_quotes%rowtype;
  v_q public.sales_quotes%rowtype;
  v_wh public.warehouses%rowtype;
  v_cust public.customers%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_inv uuid;
  v_today date;
  r record;
begin
  perform private.authorize(p_company_id, 'sales.invoice.create');
  select * into v_pre from public.sales_quotes q where q.company_id = p_company_id and q.id = p_quote_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'sales.invoice.create', v_pre.branch_id);
  select * into v_q from public.sales_quotes q where q.company_id = p_company_id and q.id = p_quote_id for update;
  if v_q.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.create', v_q.branch_id);
  end if;
  if v_q.status not in ('draft', 'sent', 'accepted') then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_q.status)::text;
  end if;
  -- an expired quote does not convert: its prices were valid until valid_until (the quote is not changed; extend valid_until first)
  select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
  if v_q.valid_until is not null and v_q.valid_until < v_today then
    v_errors := v_errors || jsonb_build_object('field', 'valid_until', 'code', 'expired');
  end if;
  select * into v_wh from public.warehouses w
   where w.company_id = p_company_id and w.branch_id = v_q.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active for key share;
  if not found then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
  end if;
  select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_q.customer_id for key share;
  if not v_cust.is_active then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
  elsif not v_cust.all_branches
        and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_q.branch_id) then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
  end if;
  if v_cust.currency <> v_q.currency then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
  end if;
  for r in select l.line_no, i.is_active/*T9-B>*/, i.is_sellable/*<T9-B*/ from public.sales_quote_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
            where l.company_id = p_company_id and l.quote_id = v_q.id order by l.item_id for key share of i loop
/*T9-B>*/    if not r.is_sellable then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'not_sellable');
    end if;/*<T9-B*/
    if not r.is_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.sales_invoices (company_id, branch_id, warehouse_id, customer_id, price_list_id, currency, price_rate, invoice_discount, subtotal, discount_total, tax_total,
                                     total, status, quote_id, draft_payments, notes, created_by, updated_by/*T9-C>*/, customer_po_number/*<T9-C*/)
  values (p_company_id, v_q.branch_id, v_wh.id, v_q.customer_id, v_q.price_list_id, v_q.currency, v_q.price_rate, v_q.invoice_discount, v_q.subtotal, v_q.discount_total, v_q.tax_total,
          v_q.total, 'draft', v_q.id, '[]'::jsonb, v_q.notes, v_uid, v_uid/*T9-C>*/, v_q.customer_po_number/*<T9-C*/)
  returning id into v_inv;
  insert into public.sales_invoice_lines (company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                          tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total)
  select l.company_id, v_inv, l.line_no, l.item_id, l.item_unit_id, l.qty, l.factor, l.base_qty, l.unit_price, l.list_price, l.gross, l.discount, l.header_discount,
         l.tax_id, l.tax_rate, l.tax_inclusive, l.net, l.tax_amount, l.line_total
    from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_q.id;
  update public.sales_quotes q set status = 'converted', updated_at = now(), updated_by = v_uid where q.company_id = p_company_id and q.id = v_q.id;
  perform private.audit_event(p_company_id, 'sales_quote_to_invoice', 'sales_quotes', v_q.id, v_q.number, jsonb_build_object('invoice_id', v_inv));
  return v_inv;
end $mzsi_q2i$;
