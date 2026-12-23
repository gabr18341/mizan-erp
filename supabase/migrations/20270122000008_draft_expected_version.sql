-- Mizan: a draft a colleague changed is not replaced unseen, and onboarding says when it gives back a company made before.
-- Apart from 20270122000007 only for its size: four of the longest bodies.
--
-- Decisions
--   A. sales_invoice_save_draft, purchase_invoice_save_draft, voucher_save_draft and journal_save_draft take an optional `expected_updated_at` in
--      their payload (no signature changes): the version of the draft the form holds, as text to the microsecond. It is compared under the row lock
--      each already takes, after the permissions and the status. Another version, last changed by ANOTHER user: VALIDATION_FAILED
--      {field: expected_updated_at, code: changed, updated_at: the version now}, nothing written; sent again with that version, the content is saved.
--      His own change is never refused: it is his earlier press whose answer was lost, or his other window.
--   B. Absent or null: as before. With a new draft (no id): not looked at. It is no part of the content a request id is compared by.
--   C. The four answer `updated_at`, the version their save made, for the next save of the same form.
--   D. onboarding_create_company answers "replayed": true when the request id had made the company already.
--
-- The bodies are the latest ones, with nothing changed outside the marks /*rq>*/ ... /*<rq*/ (scripts/__tests__/request-id-bodies.test.mjs).
set local lock_timeout = '5s';

create function private.draft_unchanged(p_expected jsonb, p_updated_at timestamptz, p_updated_by uuid)
returns void
language plpgsql set search_path = ''
as $$
declare
  v_expected timestamptz;
begin
  if p_updated_at is null or coalesce(jsonb_typeof(p_expected), 'null') = 'null' then
    return;
  end if;
  begin
    if jsonb_typeof(p_expected) <> 'string' or (p_expected #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:' then raise exception 'x'; end if;
    v_expected := (p_expected #>> '{}')::timestamptz;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'expected_updated_at', 'code', 'invalid')))::text;
  end;
  if v_expected <> p_updated_at and p_updated_by is distinct from auth.uid() then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'expected_updated_at', 'code', 'changed', 'updated_at', p_updated_at)))::text;
  end if;
end $$;
revoke execute on function private.draft_unchanged(jsonb, timestamptz, uuid) from public, anon, authenticated;

-- ================================================================ public.sales_invoice_save_draft (body of 20270113000017_sales_draft_creator_check.sql + the marked lines)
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
    if v_k not in ('id', 'request_id', 'branch_id', 'warehouse_id', 'customer_id', 'invoice_date', 'due_date', 'price_list_id', 'currency', 'discount', 'notes',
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
                                         subtotal, discount_total, tax_total, total, status, draft_payments, notes, client_request_id, request_hash, created_by, updated_by)
      values (p_company_id, v_branch, v_wh.id, v_inv_date, v_due, v_cust.id, v_pl, v_cur, v_prate, v_disc,
              (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
              'draft', case when v_pset then v_pays else '[]'::jsonb end, v_notes, v_req, v_hash, v_uid, v_uid)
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
             tax_total = (v_calc ->> 'tax_total')::numeric, total = (v_calc ->> 'total')::numeric, notes = v_notes,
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
    'total_base', case when v_rate is null then null else private.round_money(v_doc.total * v_rate) end, 'notes', v_doc.notes,
    'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_unit_id', l.item_unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_price', l.unit_price, 'list_price', l.list_price, 'discount', l.discount, 'header_discount', l.header_discount,
                       'tax_id', l.tax_id, 'tax_rate', l.tax_rate, 'tax_amount', l.tax_amount, 'net', l.net, 'line_total', l.line_total, 'batch_id', l.batch_id)
                     order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'payments', coalesce(v_doc.draft_payments, '[]'::jsonb), 'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsi_save$;

-- ================================================================ public.purchase_invoice_save_draft (body of 20270121000002_pur_invoice_due_date.sql + the marked lines)
create or replace function public.purchase_invoice_save_draft(p_company_id uuid, p_invoice jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpi_save$
declare
/*rq>*/  v_rqv jsonb;   -- expected_updated_at/*<rq*/
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_perm text;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_lines jsonb;
  v_pre public.purchase_invoices%rowtype;
  v_prev public.purchase_invoices%rowtype;
  v_doc public.purchase_invoices%rowtype;
  v_hash text;
  v_replay boolean := false;
  v_tz text;
  v_today date;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_sup public.suppliers%rowtype;
  v_supf boolean := false;
  v_date date;
  v_rate numeric;
  v_def numeric;
  v_sino text;
  v_notes text;
  v_order public.purchase_orders%rowtype;
  v_orderf boolean := false;
  v_line jsonb;
  v_i int := 0;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_cost numeric;
  v_disc numeric;
  v_tax public.taxes%rowtype;
  v_taxf boolean;
  v_bno text;
  v_exp date;
  v_ebt public.batches%rowtype;
  v_ol uuid;
  v_olr record;
  v_lnote text;
  v_txt text;
  v_fx jsonb;
  v_gross numeric;
  v_damt numeric;
  v_net numeric;
  v_tamt numeric;
  v_rows jsonb := '[]'::jsonb;
  v_e jsonb;
  v_ei int := 0;
  v_eamt numeric;
  v_epaid text;
  v_ebox public.cash_accounts%rowtype;
  v_eacc public.accounts%rowtype;
  v_edesc text;
  v_erows jsonb := '[]'::jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_pm text;
  v_pamt numeric;
  v_pbox public.cash_accounts%rowtype;
  v_pref text;
  v_prows jsonb := '[]'::jsonb;
  v_n0 int;
  v_total numeric := 0;
  v_paid numeric := 0;
  v_due date;          -- M2: the due date (null = automatic: the date + the supplier's terms, resolved at post)
  v_eff date;          -- M2: the due date it is now (the result's effective_due_date)
begin
  -- the rights (decision D): purchases.invoice.post, else purchases.order.create (a buyer prepares the invoice); then inventory.cost.view (q8)
  v_perm := case when not private.has_permission(p_company_id, 'purchases.invoice.post') and private.has_permission(p_company_id, 'purchases.order.create')
                 then 'purchases.order.create' else 'purchases.invoice.post' end;
  perform private.authorize(p_company_id, v_perm);
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_invoice is null or jsonb_typeof(p_invoice) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rqv := p_invoice -> 'expected_updated_at';
  p_invoice := p_invoice - 'expected_updated_at';
/*<rq*/
  for v_k in select k from jsonb_object_keys(p_invoice) k loop
    if v_k not in ('id', 'request_id', 'warehouse_id', 'supplier_id', 'supplier_invoice_no', 'invoice_date', 'due_date', 'exchange_rate', 'order_id',
                   'notes', 'lines', 'extra_costs', 'payments') then   -- M2: due_date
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
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if coalesce(jsonb_typeof(p_invoice -> 'extra_costs'), 'null') <> 'null'
     and (jsonb_typeof(p_invoice -> 'extra_costs') <> 'array' or jsonb_array_length(p_invoice -> 'extra_costs') > 20) then
    v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'code', 'invalid', 'max', 20);
  end if;
  if coalesce(jsonb_typeof(p_invoice -> 'payments'), 'null') <> 'null'
     and (jsonb_typeof(p_invoice -> 'payments') <> 'array' or jsonb_array_length(p_invoice -> 'payments') > 5) then
    v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid', 'max', 5);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- an existing draft: the caller covers its branch (missing or of another company = NOT_FOUND)
  if v_id is not null then
    select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, v_perm, v_pre.branch_id);
  end if;
  -- request_id replay (a new draft only)
  v_hash := md5((p_invoice - 'request_id' - 'id')::text);
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('purchase_invoice_save:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.purchase_invoices i where i.company_id = p_company_id and i.request_id = v_req;
    if found then
      perform private.authorize(p_company_id, v_perm, v_prev.branch_id);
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
    -- DRAFT_NOT_OWN (the S7 rule): the creator, or a member who holds purchases.invoice.post at the draft's branch
    if v_id is not null and v_pre.created_by is distinct from v_uid
       and not (private.has_permission(p_company_id, 'purchases.invoice.post') and private.can_access_branch(p_company_id, v_pre.branch_id)) then
      raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
    end if;
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;
/*rq>*/    perform private.draft_unchanged(v_rqv, v_pre.updated_at, coalesce(v_pre.updated_by, v_pre.created_by));
/*<rq*/
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (now() at time zone v_tz)::date;

    -- the warehouse (its branch is the invoice's branch)
    if coalesce(jsonb_typeof(p_invoice -> 'warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_invoice -> 'warehouse_id') <> 'string' or (p_invoice ->> 'warehouse_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
    else
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_invoice ->> 'warehouse_id')::uuid for key share;
      v_whf := found;
      if not v_whf then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
      elsif v_wh.kind <> 'normal' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
        v_whf := false;
      else
        perform private.authorize(p_company_id, v_perm, v_wh.branch_id);
        if not v_wh.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
        end if;
      end if;
    end if;
    -- the supplier (active: an inactive supplier takes no new debt, Task 3 decision C)
    if coalesce(jsonb_typeof(p_invoice -> 'supplier_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
    elsif jsonb_typeof(p_invoice -> 'supplier_id') <> 'string' or (p_invoice ->> 'supplier_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = (p_invoice ->> 'supplier_id')::uuid for key share;
      v_supf := found;
      if not v_supf then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'not_found');
      elsif not v_sup.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'inactive');
      end if;
    end if;
    -- the date (O32: a past date is accepted; never the future)
    if coalesce(jsonb_typeof(p_invoice -> 'invoice_date'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'invoice_date') = 'string' and (p_invoice ->> 'invoice_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_date := (p_invoice ->> 'invoice_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'invalid');
        end;
        if v_date > v_today then
          v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
        end if;
      else
        v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'invalid');
      end if;
    end if;
    -- M2: the due date (decision B of 20270121000002). Sent: a date (explicit) or null (automatic); not sent: a new draft is automatic, an
    -- existing draft keeps what it stored (the "not sent stays unchanged" rule). An explicit date (sent or kept) is judged against the invoice
    -- date, or today when the draft has none (it is posted with the day of the post): before_invoice_date | too_far (3,650 days, the longest
    -- supplier terms). An invoice date that is not a date gets only its own error.
    if p_invoice ? 'due_date' then
      if jsonb_typeof(p_invoice -> 'due_date') = 'string' and (p_invoice ->> 'due_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_due := (p_invoice ->> 'due_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'invalid');
        end;
      elsif jsonb_typeof(p_invoice -> 'due_date') <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'invalid');
      end if;
    elsif v_id is not null then
      v_due := v_pre.due_date;
    end if;
    if v_due is not null and (v_date is not null or coalesce(jsonb_typeof(p_invoice -> 'invoice_date'), 'null') = 'null') then
      if v_due < coalesce(v_date, v_today) then
        v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', coalesce(v_date, v_today));
      elsif v_due > coalesce(v_date, v_today) + 3650 then
        v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'too_far', 'max', 3650);
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'supplier_invoice_no'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'supplier_invoice_no') = 'string' and char_length(btrim(p_invoice ->> 'supplier_invoice_no')) <= 60 then
        v_sino := nullif(btrim(p_invoice ->> 'supplier_invoice_no'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'supplier_invoice_no', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'notes') = 'string' and char_length(btrim(p_invoice ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_invoice ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
    -- the rate override (a USD invoice only; differing from the rate of the date needs purchases.rate.override)
    if coalesce(jsonb_typeof(p_invoice -> 'exchange_rate'), 'null') <> 'null' then
      v_txt := case when jsonb_typeof(p_invoice -> 'exchange_rate') in ('number', 'string') then p_invoice ->> 'exchange_rate' end;
      if v_txt is null or v_txt !~ '^[0-9]{1,12}(\.[0-9]{1,8})?$' or v_txt::numeric <= 0 then
        v_errors := v_errors || jsonb_build_object('field', 'exchange_rate', 'code', 'invalid');
      elsif v_supf and v_sup.currency = 'SDG' then
        if v_txt::numeric <> 1 then
          v_errors := v_errors || jsonb_build_object('field', 'exchange_rate', 'code', 'not_allowed');
        end if;
      else
        v_rate := v_txt::numeric;
        begin
          v_def := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, coalesce(v_date, v_today)));
        exception when others then
          v_def := null;
        end;
        if v_def is distinct from v_rate then
          perform private.authorize(p_company_id, 'purchases.rate.override', v_wh.branch_id);
        end if;
      end if;
    end if;
    -- the order (same supplier, still open)
    if coalesce(jsonb_typeof(p_invoice -> 'order_id'), 'null') <> 'null' then
      if jsonb_typeof(p_invoice -> 'order_id') <> 'string' or (p_invoice ->> 'order_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'order_id', 'code', 'invalid');
      else
        select * into v_order from public.purchase_orders o where o.company_id = p_company_id and o.id = (p_invoice ->> 'order_id')::uuid;
        v_orderf := found;
        if not v_orderf then
          v_errors := v_errors || jsonb_build_object('field', 'order_id', 'code', 'not_found');
        elsif v_supf and v_order.supplier_id <> v_sup.id then
          v_errors := v_errors || jsonb_build_object('field', 'order_id', 'code', 'supplier_mismatch');
        elsif v_order.status in ('closed', 'cancelled') then
          v_errors := v_errors || jsonb_build_object('field', 'order_id', 'code', 'order_closed', 'status', v_order.status);
        end if;
      end if;
    end if;

    -- the lines (stock items, one of the item's units, R54, batch, order line)
    if v_lines is not null then
      for v_line in select e from jsonb_array_elements(v_lines) e loop
        v_i := v_i + 1;
        v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_cost := null; v_disc := 0;
        v_tax := null; v_taxf := false; v_bno := null; v_exp := null; v_ol := null; v_lnote := null;
        v_n0 := jsonb_array_length(v_errors);
        if jsonb_typeof(v_line) <> 'object' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_line) k loop
          if v_k not in ('item_id', 'unit_id', 'qty', 'unit_cost', 'discount', 'tax_id', 'batch_no', 'expiry_date', 'order_line_id', 'note') then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
          end if;
        end loop;
        if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
        elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
        else
          select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid for key share;
          v_itemf := found;
          if not v_itemf then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
          elsif v_item.kind <> 'stock' then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
            v_itemf := false;
          elsif not v_item.is_active then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
            v_itemf := false;
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
          v_unit := case when v_itemf then v_item.base_unit_id end;
        elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
        else
          v_unit := (v_line ->> 'unit_id')::uuid;
        end if;
        if v_itemf and v_unit is not null then
          select iu.factor into v_factor from public.item_units iu
           where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          if v_factor is null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
          end if;
        end if;
        v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
          v_qty := v_txt::numeric;
          if v_factor is not null then
            v_base := v_qty * v_factor;
            if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
              v_base := null;
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
        end if;
        if v_itemf and v_qty is not null and v_factor is not null then
          v_fx := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
          if v_fx is not null then
            v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
          end if;
        end if;
        v_txt := case when jsonb_typeof(v_line -> 'unit_cost') in ('number', 'string') then v_line ->> 'unit_cost' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,4})?$' then
          v_cost := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_cost', 'code', case when v_txt is null then 'required' else 'invalid' end);
        end if;
        if coalesce(jsonb_typeof(v_line -> 'discount'), 'null') <> 'null' then
          v_txt := case when jsonb_typeof(v_line -> 'discount') in ('number', 'string') then v_line ->> 'discount' end;
          if v_txt is not null and v_txt ~ '^0(\.[0-9]{1,6})?$' then
            v_disc := v_txt::numeric;
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'discount', 'code', 'invalid');
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'tax_id'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'tax_id') <> 'string' or (v_line ->> 'tax_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'invalid');
          else
            select * into v_tax from public.taxes t where t.company_id = p_company_id and t.id = (v_line ->> 'tax_id')::uuid;
            v_taxf := found;
            if not v_taxf then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_found');
            elsif not v_tax.is_active then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'inactive');
              v_taxf := false;
            end if;
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'batch_no'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'batch_no') = 'string' and char_length(btrim(v_line ->> 'batch_no')) between 1 and 60 then
            v_bno := btrim(v_line ->> 'batch_no');
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_no', 'code', 'invalid');
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'expiry_date'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'expiry_date') = 'string' and (v_line ->> 'expiry_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
            begin
              v_exp := (v_line ->> 'expiry_date')::date;
            exception when others then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'invalid');
          end if;
        end if;
        if v_itemf and not v_item.track_batches and (v_bno is not null or v_exp is not null) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bno is not null then 'batch_no' else 'expiry_date' end,
                                                     'code', 'not_tracked');
        end if;
        -- P7: a batch number the item already has keeps its expiry date
        if v_itemf and v_item.track_batches and v_bno is not null then
          select * into v_ebt from public.batches b where b.company_id = p_company_id and b.item_id = v_item.id and b.batch_no = v_bno;
          if found and v_ebt.expiry_date is distinct from v_exp and v_exp is not null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'batch_expiry_mismatch', 'existing', v_ebt.expiry_date);
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'order_line_id'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'order_line_id') <> 'string' or (v_line ->> 'order_line_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'order_line_id', 'code', 'invalid');
          else
            select l.id, l.item_id, o.id as order_id, o.supplier_id, o.status into v_olr
              from public.purchase_order_lines l join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
             where l.company_id = p_company_id and l.id = (v_line ->> 'order_line_id')::uuid;
            if not found then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'order_line_id', 'code', 'not_found');
            elsif v_supf and v_olr.supplier_id <> v_sup.id then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'order_line_id', 'code', 'supplier_mismatch');
            elsif v_itemf and v_olr.item_id <> v_item.id then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'order_line_id', 'code', 'item_mismatch');
            elsif v_orderf and v_olr.order_id <> v_order.id then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'order_line_id', 'code', 'order_mismatch');
            elsif v_olr.status in ('closed', 'cancelled') then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'order_line_id', 'code', 'order_closed', 'status', v_olr.status);
            else
              v_ol := v_olr.id;
            end if;
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
            v_lnote := nullif(btrim(v_line ->> 'note'), '');
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
          end if;
        end if;
        if jsonb_array_length(v_errors) = v_n0 then
          -- the amounts (invoice currency): gross, the trade discount, the tax (an inclusive tax is taken out of the net)
          v_gross := private.round_money(v_qty * v_cost);
          v_damt := private.round_money(v_gross * v_disc);
          v_net := v_gross - v_damt;
          v_tamt := 0;
          if v_taxf then
            select t.net, t.tax into v_net, v_tamt from private.compute_tax(v_gross - v_damt, v_tax.rate, v_tax.is_inclusive) t;
          end if;
          v_total := v_total + v_net + v_tamt;
          v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'unit_id', v_unit, 'qty', v_qty, 'factor', v_factor,
            'base_qty', v_base, 'unit_cost', v_cost, 'discount', v_disc, 'tax_id', v_tax.id, 'tax_rate', v_tax.rate,
            'tax_inclusive', case when v_taxf then v_tax.is_inclusive end, 'gross', v_gross, 'discount_amount', v_damt, 'net', v_net,
            'tax_amount', v_tamt, 'line_total', v_net + v_tamt, 'batch_no', v_bno, 'expiry_date', v_exp, 'order_line_id', v_ol, 'note', v_lnote);
        end if;
      end loop;
    end if;

    -- the extra costs (q2: SDG, paid in cash from a box of the branch or added to the supplier)
    for v_e in select e from jsonb_array_elements(coalesce(case when jsonb_typeof(p_invoice -> 'extra_costs') = 'array' then p_invoice -> 'extra_costs' end, '[]'::jsonb)) e loop
      v_ei := v_ei + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_eamt := null; v_epaid := null; v_ebox := null; v_eacc := null; v_edesc := null;
      if jsonb_typeof(v_e) <> 'object' then
        v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_e) k loop
        if v_k not in ('description', 'amount', 'paid_by', 'cash_account_id', 'account_id', 'currency') then
          v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', v_k, 'code', 'unknown');
        end if;
      end loop;
      if coalesce(v_e ->> 'currency', 'SDG') <> 'SDG' then
        v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', 'currency', 'code', 'sdg_only');
      end if;
      v_txt := case when jsonb_typeof(v_e -> 'amount') in ('number', 'string') then v_e ->> 'amount' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,2})?$' and v_txt::numeric > 0 then
        v_eamt := v_txt::numeric;
      else
        v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', 'amount', 'code', 'invalid');
      end if;
      if coalesce(jsonb_typeof(v_e -> 'description'), 'null') <> 'null' then
        if jsonb_typeof(v_e -> 'description') = 'string' and char_length(btrim(v_e ->> 'description')) <= 200 then
          v_edesc := nullif(btrim(v_e ->> 'description'), '');
        else
          v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', 'description', 'code', 'invalid');
        end if;
      end if;
      -- the account that classifies it: default 5112 Freight-in; an active leaf expense account
      if coalesce(jsonb_typeof(v_e -> 'account_id'), 'null') <> 'null' then
        if jsonb_typeof(v_e -> 'account_id') = 'string' and (v_e ->> 'account_id') ~* c_uuid then
          select * into v_eacc from public.accounts a where a.company_id = p_company_id and a.id = (v_e ->> 'account_id')::uuid;
        end if;
      else
        select * into v_eacc from public.accounts a where a.company_id = p_company_id and a.code = '5112';
      end if;
      if v_eacc.id is null or v_eacc.is_group or not v_eacc.is_active or v_eacc.type <> 'expense' then
        v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', 'account_id',
                                                   'code', case when v_eacc.id is null then 'not_found' else 'invalid' end);
      end if;
      v_epaid := v_e ->> 'paid_by';
      if v_epaid is null or v_epaid not in ('cash', 'supplier') then
        v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', 'paid_by', 'code', 'invalid');
      elsif v_epaid = 'supplier' then
        if coalesce(jsonb_typeof(v_e -> 'cash_account_id'), 'null') <> 'null' then
          v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'key', 'cash_account_id', 'code', 'not_allowed');
        end if;
      elsif v_whf then
        if coalesce(jsonb_typeof(v_e -> 'cash_account_id'), 'null') <> 'null' then
          if jsonb_typeof(v_e -> 'cash_account_id') = 'string' and (v_e ->> 'cash_account_id') ~* c_uuid then
            select * into v_ebox from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_e ->> 'cash_account_id')::uuid;
          end if;
          if v_ebox.id is null then
            v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'code', 'cash_account_not_found');
          elsif not v_ebox.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'code', 'cash_account_inactive');
          elsif v_ebox.branch_id <> v_wh.branch_id then
            v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'code', 'cash_account_branch');
          elsif v_ebox.currency <> 'SDG' then
            v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'code', 'cash_account_currency');
          end if;
        else
          select x.* into v_ebox from public.cash_accounts x
           where x.company_id = p_company_id and x.branch_id = v_wh.branch_id and x.kind = 'cash' and x.currency = 'SDG' and x.is_active
           order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                               and mm.key = 'cash' and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
           limit 1;
          if v_ebox.id is null then
            v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', v_ei, 'code', 'cash_account_required');
          end if;
        end if;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_erows := v_erows || jsonb_build_object('line_no', v_ei, 'description', v_edesc, 'account_id', v_eacc.id, 'amount', v_eamt,
                                                 'paid_by', v_epaid, 'cash_account_id', v_ebox.id);
      end if;
    end loop;

    -- the payments (invoice currency, a cash or bank box of the branch in that currency); the rest stays on the supplier
    for v_p in select e from jsonb_array_elements(coalesce(case when jsonb_typeof(p_invoice -> 'payments') = 'array' then p_invoice -> 'payments' end, '[]'::jsonb)) e loop
      v_pi := v_pi + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_pamt := null; v_pbox := null; v_pref := null;
      if jsonb_typeof(v_p) <> 'object' then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_p) k loop
        if v_k not in ('method', 'amount', 'cash_account_id', 'reference', 'currency') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'key', v_k, 'code', 'unknown');
        end if;
      end loop;
      v_pm := v_p ->> 'method';
      if v_pm is null or v_pm not in ('cash', 'bank') then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_invalid');
      end if;
      if v_supf and coalesce(v_p ->> 'currency', v_sup.currency) <> v_sup.currency then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      end if;
      v_txt := case when jsonb_typeof(v_p -> 'amount') in ('number', 'string') then v_p ->> 'amount' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,2})?$' and v_txt::numeric > 0 then
        v_pamt := v_txt::numeric;
      else
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'key', 'amount', 'code', 'invalid');
      end if;
      if coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' then
        if jsonb_typeof(v_p -> 'reference') = 'string' and char_length(btrim(v_p ->> 'reference')) <= 120 then
          v_pref := nullif(btrim(v_p ->> 'reference'), '');
        else
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'key', 'reference', 'code', 'invalid');
        end if;
      end if;
      if v_whf and v_supf and v_pm in ('cash', 'bank') then
        if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
          if jsonb_typeof(v_p -> 'cash_account_id') = 'string' and (v_p ->> 'cash_account_id') ~* c_uuid then
            select * into v_pbox from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
          end if;
          if v_pbox.id is null then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
          elsif not v_pbox.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_inactive');
          elsif v_pbox.branch_id <> v_wh.branch_id then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_branch');
          elsif v_pbox.currency <> v_sup.currency then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_currency');
          elsif v_pbox.kind <> v_pm then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_kind');
          end if;
        else
          select x.* into v_pbox from public.cash_accounts x
           where x.company_id = p_company_id and x.branch_id = v_wh.branch_id and x.kind = v_pm and x.currency = v_sup.currency and x.is_active
           order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                               and mm.key in ('cash', 'bank_default') and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
           limit 1;
          if v_pbox.id is null then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_required');
          end if;
        end if;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_paid := v_paid + v_pamt;
        v_prows := v_prows || jsonb_build_object('line_no', v_pi, 'method', v_pm, 'cash_account_id', v_pbox.id, 'amount', v_pamt, 'reference', v_pref);
      end if;
    end loop;
    if jsonb_array_length(v_errors) = 0 and v_paid > v_total then
      v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'exceeds_total', 'total', v_total, 'paid', v_paid);
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    if v_id is null then
      insert into public.purchase_invoices (company_id, branch_id, warehouse_id, supplier_id, supplier_invoice_no, invoice_date, due_date, currency,
                                            exchange_rate, order_id, notes, draft_payments, request_id, request_hash, created_by, updated_by)
      values (p_company_id, v_wh.branch_id, v_wh.id, v_sup.id, v_sino, v_date, v_due, v_sup.currency, v_rate, v_order.id, v_notes, v_prows, v_req, v_hash,
              v_uid, v_uid)   -- M2: due_date
      returning * into v_doc;
    else
      update public.purchase_invoices i
         set branch_id = v_wh.branch_id, warehouse_id = v_wh.id, supplier_id = v_sup.id, supplier_invoice_no = v_sino, invoice_date = v_date,
             due_date = v_due,   -- M2
             currency = v_sup.currency, exchange_rate = v_rate, order_id = v_order.id, notes = v_notes, draft_payments = v_prows,
             updated_at = now(), updated_by = v_uid
       where i.company_id = p_company_id and i.id = v_id
       returning * into v_doc;
      delete from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_id;
      delete from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_id;
    end if;
    insert into public.purchase_invoice_lines (company_id, invoice_id, line_no, item_id, unit_id, qty, factor, base_qty, unit_cost, discount, tax_id,
                                               tax_rate, tax_inclusive, gross, discount_amount, net, tax_amount, line_total, batch_no, expiry_date,
                                               order_line_id, note)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'qty')::numeric,
           (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_cost')::numeric, (x ->> 'discount')::numeric, (x ->> 'tax_id')::uuid,
           (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'gross')::numeric, (x ->> 'discount_amount')::numeric,
           (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric, (x ->> 'line_total')::numeric, x ->> 'batch_no', (x ->> 'expiry_date')::date,
           (x ->> 'order_line_id')::uuid, x ->> 'note'
      from jsonb_array_elements(v_rows) x;
    insert into public.purchase_invoice_extra_costs (company_id, invoice_id, line_no, description, account_id, amount, paid_by, cash_account_id)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, x ->> 'description', (x ->> 'account_id')::uuid, (x ->> 'amount')::numeric, x ->> 'paid_by',
           (x ->> 'cash_account_id')::uuid
      from jsonb_array_elements(v_erows) x;
    update public.purchase_invoices i
       set subtotal = t.s, discount_total = t.d, tax_total = t.t, total = t.n + t.t,
           extra_costs_total = coalesce((select sum(x.amount) from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_doc.id), 0),
           paid_amount = v_paid
      from (select coalesce(sum(l.gross), 0) as s, coalesce(sum(l.discount_amount), 0) as d, coalesce(sum(l.tax_amount), 0) as t, coalesce(sum(l.net), 0) as n
              from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id) t
     where i.company_id = p_company_id and i.id = v_doc.id
     returning i.* into v_doc;
    perform private.audit_event(p_company_id, 'purchase_invoice_save_draft', 'purchase_invoices', v_doc.id, null,
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'created', v_id is null, 'due_date', v_doc.due_date, 'lines', jsonb_array_length(v_rows),
                         'extra_costs', jsonb_array_length(v_erows), 'total', v_doc.total, 'currency', v_doc.currency)
      || case when v_id is not null and v_pre.created_by is distinct from v_uid then jsonb_build_object('taken_over_from', v_pre.created_by) else '{}'::jsonb end);
  end if;

  -- M2: the day it falls due as the aging will count it (the replay's too): the stored one, else the invoice date (today without one) + the
  -- supplier's terms; no terms: that date itself (the post stores none, and the aging counts such an invoice due on its date: decision A)
  select coalesce(v_doc.due_date, coalesce(v_doc.invoice_date, (now() at time zone coalesce(co.timezone, 'Africa/Khartoum'))::date)
                                  + coalesce(s.payment_terms_days, 0))
    into v_eff
    from public.companies co, public.suppliers s
   where co.id = p_company_id and s.company_id = p_company_id and s.id = v_doc.supplier_id;
  return jsonb_build_object('id', v_doc.id,/*rq>*/ 'updated_at', v_doc.updated_at,/*<rq*/ 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id,
    'warehouse_id', v_doc.warehouse_id, 'supplier_id', v_doc.supplier_id, 'supplier_invoice_no', v_doc.supplier_invoice_no,
    'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'effective_due_date', v_eff, 'currency', v_doc.currency, 'exchange_rate', v_doc.exchange_rate, 'order_id', v_doc.order_id,
    'notes', v_doc.notes, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'extra_costs_total', v_doc.extra_costs_total, 'paid_amount', v_doc.paid_amount, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id,
                       'qty', l.qty, 'factor', l.factor, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'discount', l.discount, 'tax_id', l.tax_id,
                       'gross', l.gross, 'discount_amount', l.discount_amount, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total,
                       'batch_no', l.batch_no, 'expiry_date', l.expiry_date, 'order_line_id', l.order_line_id, 'note', l.note) order by l.line_no), '[]'::jsonb)
                from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'extra_costs', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'description', x.description, 'account_id', x.account_id,
                       'amount', x.amount, 'currency', x.currency, 'paid_by', x.paid_by, 'cash_account_id', x.cash_account_id) order by x.line_no), '[]'::jsonb)
                      from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_doc.id),
    'payments', coalesce(v_doc.draft_payments, '[]'::jsonb))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzpi_save$;

-- ================================================================ public.voucher_save_draft (body of 20270120000010_hr_cash_privacy.sql + the marked lines)
create or replace function public.voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rqv jsonb;   -- expected_updated_at/*<rq*/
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
  v_req uuid;                      -- T002A
  v_replay boolean := false;       -- T002A
  v_date_given boolean := false;   -- T002A
  v_cname text;                    -- T002A
  v_cur_to uuid;                   -- T002A
  v_soft int := 0;                 -- T002D: errors that only reflect today's state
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
/*rq>*/  v_rqv := p_voucher -> 'expected_updated_at';
  p_voucher := p_voucher - 'expected_updated_at';
/*<rq*/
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
  -- T002A: the request id (only for a new voucher; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_voucher -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_voucher ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
    -- T5-8b: a payroll / advance voucher the caller may not read is not found
    if not found or v_cur.id = any (private.hr_cash_hidden_ids(p_company_id)) then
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
/*rq>*/    perform private.draft_unchanged(v_rqv, v_cur.updated_at, coalesce(v_cur.updated_by, v_cur.created_by));
/*<rq*/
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
      v_soft := v_soft + 1;   -- T002D
      v_cash_id := null;
    else
      perform private.authorize(p_company_id, v_perm, v_cash.branch_id);
      if not v_cash.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        v_soft := v_soft + 1;   -- T002D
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
        v_soft := v_soft + 1;   -- T002D
        v_to_id := null;
      else
        perform private.authorize(p_company_id, v_perm, v_to.branch_id);
        if v_to.id = v_cash_id then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'same_account');
        elsif v_cash_id is not null and v_to.currency <> v_cash.currency then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'currency_mismatch');
        elsif not v_to.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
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
      v_date_given := true;   -- T002A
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
      -- T5-3 (P23): the party must exist in the company. customer: public.customers, supplier: public.suppliers (never deleted, so this
      -- is a payload error, not a soft one); T5-7: employee: public.employees (never deleted either).
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pid))
              or (v_ptype = 'employee' and not exists (select 1 from public.employees x where x.company_id = p_company_id and x.id = v_pid))) then   -- T5-7
        v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found');
      end if;
      -- T5-8b: an employee voucher is hidden from a caller without hr.payroll.view / hr.advances.manage: he does not write one (he could
      -- not read it back)
      if v_ptype = 'employee' and not (private.has_permission(p_company_id, 'hr.payroll.view')
                                       or private.has_permission(p_company_id, 'hr.advances.manage')) then
        -- fix round 1 (m4): its own field (party/not_allowed already means "no party on this type") and who may act
        v_errors := v_errors || jsonb_build_object('field', 'party_type', 'code', 'not_allowed',
                                                   'needs', jsonb_build_array('hr.payroll.view', 'hr.advances.manage'));
      end if;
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
          v_soft := v_soft + 1;   -- T002D
          v_counter := null;
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'group');
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        elsif v_type = 'expense' and v_acc.type <> 'expense' then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_expense');
        elsif v_type = 'expense' and v_acc.system_key is not null then
          -- final review S2: never an engine account (fx_loss 5511, cogs 5111, salaries 5211, ...)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        elsif v_type <> 'expense' and (v_acc.system_key is not null or v_acc.is_control   -- CA
              or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id)) then
          -- never a box / bank account (it would move another branch's cash) nor a system account (control accounts)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        end if;
      end if;
    end if;
  end if;

  -- allocations: only a customer receipt, a supplier payment or (T5-6) a receipt from a supplier settles documents (existence is checked at posting)
  if coalesce(jsonb_typeof(p_voucher -> 'allocations'), 'null') <> 'null' then
    if not ((v_type = 'receipt' and v_ptype = 'customer') or (v_type = 'payment' and v_ptype = 'supplier')
            or (v_type = 'receipt' and v_ptype = 'supplier')) then   -- T5-6 (A)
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
        elsif not exists (select 1 from private.settlement_sources s
                           where s.document_type = v_dtype
                             and coalesce(s.voucher_type, case s.party_type when 'customer' then 'receipt' else 'payment' end) = v_type) then
          -- T5-6 (A): the direction rule of private.allocate_settlement, judged at save too
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'wrong_direction', 'line', v_i);
          continue;
        end if;
        v_sum := v_sum + v_aamt;
        v_allocs := v_allocs || jsonb_build_object('document_type', v_dtype, 'document_id', v_did, 'amount', v_aamt);
      end loop;
      if jsonb_array_length(v_allocs) = 0 then
        v_allocs := null;
      end if;
      -- T5-6 fix round 1 (m1): naming a purchase document (an invoice, a supplier credit line, a return) also needs the rights of
      -- supplier_payment_post AND inventory.cost.view (q8), at the voucher's branch and at each document's branch
      if v_allocs is not null and exists (select 1 from jsonb_array_elements(v_allocs) e
                                           where e ->> 'document_type' in ('purchase_invoice', 'supplier_credit', 'purchase_return')) then
        perform private.authorize(p_company_id, 'purchases.payment.post', v_cash.branch_id);
        perform private.authorize(p_company_id, 'inventory.cost.view', v_cash.branch_id);
        perform private.authorize(p_company_id, 'purchases.payment.post', x.b)
           from (select coalesce(pi.branch_id, pr.branch_id, jl.branch_id) as b
                   from jsonb_array_elements(v_allocs) e
                   left join public.purchase_invoices pi on e ->> 'document_type' = 'purchase_invoice' and pi.company_id = p_company_id
                                                        and pi.id = (e ->> 'document_id')::uuid
                   left join public.purchase_returns pr on e ->> 'document_type' = 'purchase_return' and pr.company_id = p_company_id
                                                       and pr.id = (e ->> 'document_id')::uuid
                   left join public.journal_lines jl on e ->> 'document_type' = 'supplier_credit' and jl.company_id = p_company_id
                                                    and jl.id = (e ->> 'document_id')::uuid) x
          where x.b is not null;
      end if;
    end if;
  end if;

  -- T002D: payload-shape errors refuse at once; errors that only reflect today's state do not refuse a repeat of an
  -- earlier save of the same request (looked up first) and are raised only for a NEW voucher
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    -- T002A: a repeat of an earlier save of the same request
    if v_req is not null then
      select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
      v_replay := found;
    end if;
    if not v_replay and jsonb_array_length(v_errors) > 0 then   -- T002D
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, to_cash_account_id,
                                     counter_account_id, party_type, party_id, currency, exchange_rate, amount, reference, notes,
                                     attachment_path, draft_allocations, created_by, client_request_id)
        values (v_id, p_company_id, v_cash.branch_id, v_type, 'draft', v_date, v_cash.id, v_to_id, v_counter, v_ptype, v_pid,
                v_cash.currency, case when v_cash.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att, v_allocs, auth.uid(), v_req);
      exception when unique_violation then
        -- T002A: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'vouchers_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002A: the caller must cover the stored voucher's branches, as for an existing draft
      perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
      if v_cur.to_cash_account_id is not null then
        select c.branch_id into v_cur_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
        perform private.authorize(p_company_id, 'cash.vouchers.post', v_cur_to);
      end if;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_cur.status = 'cancelled'   -- T002D: a cancelled voucher is not "the same request": the form takes a new key
         or v_cur.type is distinct from v_type or v_cur.amount is distinct from v_amount
         or v_cur.cash_account_id is distinct from v_cash.id or v_cur.to_cash_account_id is distinct from v_to_id
         or v_cur.counter_account_id is distinct from v_counter
         or v_cur.party_type is distinct from v_ptype or v_cur.party_id is distinct from v_pid
         or (v_date_given and v_cur.voucher_date is distinct from v_date) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.vouchers v
       set branch_id = v_cash.branch_id, voucher_date = v_date, cash_account_id = v_cash.id, to_cash_account_id = v_to_id,
           counter_account_id = v_counter, party_type = v_ptype, party_id = v_pid, currency = v_cash.currency,
           exchange_rate = case when v_cash.currency = 'SDG' then 1 end, amount = v_amount, reference = v_ref, notes = v_notes,
           attachment_path = v_att, draft_allocations = v_allocs, updated_at = now(), updated_by = auth.uid()
     where v.company_id = p_company_id and v.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'status', 'draft'/*rq>*/, 'updated_at', (select v.updated_at from public.vouchers v where v.company_id = p_company_id and v.id = v_id)/*<rq*/);
end $$;

-- ================================================================ public.journal_save_draft (body of 20270120000007_hr_core.sql + the marked lines)
create or replace function public.journal_save_draft(p_company_id uuid, p_entry jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rqv jsonb;   -- expected_updated_at/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_date date;
  v_desc text;
  v_lines jsonb := '[]'::jsonb;
  v_line jsonb;
  v_i int := 0;
  v_lb uuid;
  v_acc public.accounts%rowtype;
  v_branches uuid[] := '{}';
  v_cur public.journal_entries%rowtype;
  v_b uuid;
  v_req uuid;                        -- T002D
  v_replay boolean := false;         -- T002D
  v_soft int := 0;                   -- T002D: errors that only reflect today's state (account not found / group / inactive)
  v_cname text;                      -- T002D
  v_canon jsonb[] := '{}';           -- T002D: canonical lines, [1] = the payload, [2] = the stored entry
  v_arr jsonb;                       -- T002D
  v_n int;                           -- T002D
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  if p_entry is null or jsonb_typeof(p_entry) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'entry', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rqv := p_entry -> 'expected_updated_at';
  p_entry := p_entry - 'expected_updated_at';
/*<rq*/

  if coalesce(jsonb_typeof(p_entry -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_entry -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_entry ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  -- T002D: the request id (only for a new entry; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_entry -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_entry -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_entry -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_entry ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  begin
    if jsonb_typeof(p_entry -> 'branch_id') is distinct from 'string' then raise exception 'x'; end if;
    v_branch := (p_entry ->> 'branch_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
  end;
  begin
    if jsonb_typeof(p_entry -> 'entry_date') is distinct from 'string'
       or (p_entry ->> 'entry_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'x';
    end if;
    v_date := (p_entry ->> 'entry_date')::date;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'entry_date', 'code', 'invalid');
  end;
  if coalesce(jsonb_typeof(p_entry -> 'description'), 'null') <> 'null' then
    if jsonb_typeof(p_entry -> 'description') = 'string' and char_length(btrim(p_entry ->> 'description')) <= 500 then
      v_desc := nullif(btrim(p_entry ->> 'description'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'description', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_entry -> 'lines'), 'null') <> 'null' then
    if jsonb_typeof(p_entry -> 'lines') <> 'array' or jsonb_array_length(p_entry -> 'lines') > 1000 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    else
      v_lines := p_entry -> 'lines';
    end if;
  end if;

  for v_line in select e from jsonb_array_elements(v_lines) e loop
    v_i := v_i + 1;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'line', 'code', 'invalid', 'line', v_i);
      continue;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'branch_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'branch_id') <> 'string' then raise exception 'x'; end if;
        v_lb := (v_line ->> 'branch_id')::uuid;
        v_branches := v_branches || v_lb;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'account_key'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'account_key') <> 'string' then
        v_errors := v_errors || jsonb_build_object('field', 'account_key', 'code', 'invalid', 'line', v_i);
      elsif v_line ->> 'account_key' in ('current_year_earnings', 'interbranch') then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
      -- CA: a key whose mapping (company-level or any branch's) is a control account (ar / ap / inventory by default)
      elsif exists (select 1 from public.account_mappings m
                      join public.accounts ca on ca.company_id = m.company_id and ca.id = m.account_id
                     where m.company_id = p_company_id and m.key = v_line ->> 'account_key' and ca.is_control) then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', v_i);
        v_soft := v_soft + 1;
      end if;
    elsif coalesce(jsonb_typeof(v_line -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'account_id') <> 'string' then raise exception 'x'; end if;
        select * into v_acc from public.accounts a
         where a.company_id = p_company_id and a.id = (v_line ->> 'account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'not_found', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif v_acc.system_key in ('current_year_earnings', 'interbranch') then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'group', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'inactive', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif v_acc.is_control then
          -- CA: control accounts (1141 / 1131 / 2111 / 1133) take no manual line; today's state like the checks above,
          -- so a repeat of an earlier save of the same request is still answered by the replay
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', v_i);
          v_soft := v_soft + 1;
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
    -- T5-3 (P23, fix round 1 I2): a well-formed customer / supplier party must exist in the company, refused at save with its line
    -- (the shape of the party stays post_journal's check at posting; parties are never deleted, so this is a payload error, not a soft one;
    -- T5-7: and an employee party, in public.employees)
    if jsonb_typeof(v_line -> 'party_type') = 'string' and (v_line ->> 'party_type') in ('customer', 'supplier', 'employee')   -- T5-7
       and jsonb_typeof(v_line -> 'party_id') = 'string'
       and (v_line ->> 'party_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and ((v_line ->> 'party_type') = 'customer'
            and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = (v_line ->> 'party_id')::uuid)
            or (v_line ->> 'party_type') = 'supplier'
            and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = (v_line ->> 'party_id')::uuid)
            or (v_line ->> 'party_type') = 'employee'   -- T5-7
            and not exists (select 1 from public.employees x where x.company_id = p_company_id and x.id = (v_line ->> 'party_id')::uuid)) then
      v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found', 'line', v_i);
    end if;
  end loop;

  -- T002D: payload-shape errors refuse at once. Errors that only reflect today's state of an account do not refuse a repeat
  -- of an earlier save of the same request: it is looked up first, and they are raised only for a NEW entry.
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_id is null and v_req is not null then
    select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.client_request_id = v_req;
    v_replay := found;
    if not v_replay and jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
  end if;

  -- an existing draft: the caller must also cover the branches it already has
  if v_id is not null then
    select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    v_branches := v_branches || v_cur.branch_id
      || array(select (e ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_cur.draft_lines, '[]'::jsonb)) e
                where jsonb_typeof(e -> 'branch_id') = 'string');
  end if;
  for v_b in select distinct u from unnest(v_branches || v_branch) u loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;

  -- CC (R22): an existing restricted draft of somebody else is not overwritten by a caller without inventory.cost.view (and answers
  -- nothing about its content); the creator keeps full use of his own draft
  if v_id is not null
     and (v_cur.created_by is distinct from auth.uid() or coalesce(v_cur.updated_by, v_cur.created_by) is distinct from auth.uid())
     and not private.has_permission(p_company_id, 'inventory.cost.view')
     and private.entry_cost_restricted(p_company_id, v_cur.id, v_cur.draft_lines) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

/*rq>*/  if v_id is not null then
    perform private.draft_unchanged(v_rqv, v_cur.updated_at, coalesce(v_cur.updated_by, v_cur.created_by));
  end if;
/*<rq*/
  if v_id is null then
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id,
                                            description, draft_lines, created_by, client_request_id)
        values (v_id, p_company_id, v_branch, v_date, 'draft', 'manual', v_id, v_desc, v_lines, auth.uid(), v_req);
      exception when unique_violation then
        -- T002D: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'journal_entries_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002D: the caller must cover the stored entry's branches (its own, its draft lines', its posted lines'), as for an
      -- existing draft
      for v_b in
        select v_cur.branch_id
        union
        select (e ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_cur.draft_lines, '[]'::jsonb)) e
         where jsonb_typeof(e -> 'branch_id') = 'string'
        union
        select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_cur.id
      loop
        perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
      end loop;
      -- CC (R22): a replay never says anything about a restricted entry that somebody else created
      if (v_cur.created_by is distinct from auth.uid() or coalesce(v_cur.updated_by, v_cur.created_by) is distinct from auth.uid())
         and not private.has_permission(p_company_id, 'inventory.cost.view')
         and private.entry_cost_restricted(p_company_id, v_cur.id, v_cur.draft_lines) then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
      end if;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      -- the lines compared on what the books keep: account, branch (default the entry's), side, amount in the line
      -- currency, currency (default the account's) and party. A draft keeps its lines as sent; a posted entry keeps them as
      -- its first lines, followed only by the engine's rounding / inter-branch lines.
      v_n := jsonb_array_length(v_lines);
      foreach v_arr in array array[v_lines, coalesce(v_cur.draft_lines, '[]'::jsonb)] loop
        v_canon := v_canon || (
          select coalesce(jsonb_agg(jsonb_build_object(
                   'a', x.acc,
                   'b', coalesce(case when jsonb_typeof(x.l -> 'branch_id') = 'string' then (x.l ->> 'branch_id')::uuid::text end, v_branch::text),
                   's', case when jsonb_typeof(x.l -> 'debit') = 'number' and (x.l ->> 'debit')::numeric > 0 then 'd' else 'c' end,
                   'm', case when jsonb_typeof(x.l -> 'debit') = 'number' and (x.l ->> 'debit')::numeric > 0 then (x.l ->> 'debit')::numeric
                             when jsonb_typeof(x.l -> 'credit') = 'number' then (x.l ->> 'credit')::numeric else 0 end,
                   'c', coalesce(case when jsonb_typeof(x.l -> 'currency') = 'string' then x.l ->> 'currency' end,
                                 (select a.currency from public.accounts a where a.company_id = p_company_id and a.id::text = x.acc)),
                   'pt', x.l ->> 'party_type', 'pi', lower(x.l ->> 'party_id')) order by x.n), '[]'::jsonb)
            from (select t.l, t.n,
                         case when jsonb_typeof(t.l -> 'account_key') = 'string'
                              then private.mapped_account(p_company_id,
                                     coalesce(case when jsonb_typeof(t.l -> 'branch_id') = 'string' then (t.l ->> 'branch_id')::uuid end, v_branch),
                                     t.l ->> 'account_key')::text
                              else lower(t.l ->> 'account_id') end as acc
                    from jsonb_array_elements(v_arr) with ordinality t(l, n)) x);
      end loop;
      if v_cur.status <> 'draft' then
        v_canon[2] := (select coalesce(jsonb_agg(jsonb_build_object(
                          'a', l.account_id::text, 'b', l.branch_id::text, 's', case when l.debit > 0 then 'd' else 'c' end,
                          'm', l.amount_currency, 'c', l.currency, 'pt', l.party_type, 'pi', l.party_id::text) order by l.line_no), '[]'::jsonb)
                         from public.journal_lines l
                        where l.company_id = p_company_id and l.entry_id = v_cur.id and l.line_no <= v_n);
      end if;
      if v_cur.status = 'reversed' or v_cur.entry_date is distinct from v_date or v_cur.branch_id is distinct from v_branch
         or v_canon[1] is distinct from v_canon[2]
         or (v_cur.status = 'posted' and exists (
               select 1 from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                where l.company_id = p_company_id and l.entry_id = v_cur.id and l.line_no > v_n
                  and l.counterparty_branch_id is null and a.system_key is distinct from 'rounding')) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.journal_entries e
       set branch_id = v_branch, entry_date = v_date, description = v_desc, draft_lines = v_lines,
           updated_at = now(), updated_by = auth.uid()
     where e.company_id = p_company_id and e.id = v_id;
  end if;

  return jsonb_build_object('id', v_id, 'status', 'draft'/*rq>*/, 'updated_at', (select e.updated_at from public.journal_entries e where e.company_id = p_company_id and e.id = v_id)/*<rq*/);
end $$;

-- ================================================================ public.onboarding_create_company (body of 20270120000007_hr_core.sql + the marked lines)
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz13_onboarding$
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
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch/*rq>*/, 'replayed', true/*<rq*/);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  -- N5 (owner decision O37, 2026-12-10): negative stock is NOT allowed by default; the key is written explicitly so every reader
  -- (the engine, allocate_fefo, the screens) sees false, and the owner may turn it on in the inventory settings
  v_settings := jsonb_build_object('tax_enabled', v_tax, 'allow_negative_stock', false);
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
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key, c.is_control, c.is_cost_sensitive,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive, v_uid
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

  -- ---------------------------------------------------------------- T003 Task 1: price lists and units
  -- «قطاعي» (the default list) and «جملة»; the units a Sudanese shop starts with.
  insert into public.price_lists (company_id, name_ar, name_en, is_default, created_by)
  values (v_company, 'قطاعي', 'Retail', true, v_uid),
         (v_company, 'جملة', 'Wholesale', false, v_uid);
  insert into public.units (company_id, name_ar, name_en, allows_fractions, created_by)   -- T003 9c (O22): weight and volume take fractions
  values (v_company, 'حبة', 'Piece', false, v_uid),
         (v_company, 'كرتونة', 'Carton', false, v_uid),
         (v_company, 'كيلو', 'Kilogram', true, v_uid),
         (v_company, 'جرام', 'Gram', true, v_uid),
         (v_company, 'لتر', 'Liter', true, v_uid);
  -- ---------------------------------------------------------------- end T003 Task 1

  -- ---------------------------------------------------------------- T004 Task 1: the cash customer
  -- «عميل نقدي»: open to every branch, SDG, no credit limit, never deactivated; on the default price list.
  insert into public.customers (company_id, code, name, currency, all_branches, is_cash_customer, price_list_id, created_by)
  select v_company, 'CASH', 'عميل نقدي', 'SDG', true, true, l.id, v_uid
    from public.price_lists l where l.company_id = v_company and l.is_default;
  -- ---------------------------------------------------------------- end T004 Task 1

  -- ---------------------------------------------------------------- T005 Task 7 (J): HR settings, leave types and the pay components template
  -- q6: everyone present by default; the template's rates are 0 until the legal accountant's review (PRD 06 §3); the accounts are the new chart's
  insert into public.hr_settings (company_id, created_by, updated_by) values (v_company, v_uid, v_uid);
  insert into public.leave_types (company_id, code, name_ar, name_en, annual_days, paid, created_by, updated_by)
  values (v_company, 'ANNUAL', 'سنوية', 'Annual', 20, true, v_uid, v_uid),
         (v_company, 'SICK', 'مرضية', 'Sick', null, true, v_uid, v_uid),
         (v_company, 'UNPAID', 'بدون راتب', 'Unpaid', null, false, v_uid, v_uid);
  insert into public.pay_components (company_id, code, name_ar, kind, calc, rate, expense_account_id, liability_account_id, created_by, updated_by)
  select v_company, t.code, t.name_ar, t.kind, 'percent_of_basic', 0,
         (select a.id from public.accounts a where a.company_id = v_company and a.code = t.exp),
         (select a.id from public.accounts a where a.company_id = v_company and a.code = t.lia), v_uid, v_uid
    from (values ('HOUSING', 'بدل سكن', 'allowance', '5212', null),
                 ('TRANSPORT', 'بدل مواصلات', 'allowance', '5212', null),
                 ('SI_EMPLOYEE', 'تأمينات اجتماعية - حصة الموظف', 'deduction', null, '2125'),
                 ('SI_EMPLOYER', 'تأمينات اجتماعية - حصة صاحب العمل', 'employer_contribution', '5213', '2125'),
                 ('INCOME_TAX', 'ضريبة الدخل الشخصي', 'deduction', null, '2133')) as t(code, name_ar, kind, exp, lia);
  -- ---------------------------------------------------------------- end T005 Task 7

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $mz13_onboarding$;
