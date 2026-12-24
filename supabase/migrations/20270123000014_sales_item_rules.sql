-- T009 PR B, 5: sales keep to the items' «for sale» flag and lowest price (قابل للبيع، أدنى سعر بيع).
-- Marks as 20270123000010.
--
-- Decisions
--   A. Not for sale: refused {line, field: item_id, code: not_sellable} when an invoice draft or a quote is saved, when a quote becomes an invoice and
--      when an invoice is posted, as a stopped item is. A draft that holds such an item stays as it is until then; what is posted, and its returns, stand.
--   B. The lowest price is compared per line with what the line is sold for after its own discount and its share of the invoice's, tax as the list price
--      has it: (gross - discount - header_discount) < round_money(qty x lowest price of the unit). The lowest price of a unit is min_sale_price x factor,
--      converted at the document's price rate and rounded exactly as the list price is, so a sale at a list price equal to the lowest never asks.
--      A dollar item in a company with no rate cannot be compared and is not asked about.
--   C. An invoice draft and a quote are saved, with the warning BELOW_MIN_PRICE {lines: [{line, item_id, min_price, net_price, short}]}. The post of the
--      invoice needs sales.discount.approve: the poster's own right, or a manager's token (approval_request_v2). It is ONE approval with the branch's
--      discount limit when both are crossed; the context's reason carries both figures, the total and the draft's version, so a token for one never
--      passes for the other. APPROVAL_REQUIRED {reason: min_price | discount, min_price_lines, context}. The audit row names the lines and who approved.
--   D. A device invoice (p_pos) is never refused: MIN_PRICE_DEVICE_APPROVED or MIN_PRICE_UNAPPROVED, reviewed, as its DISCOUNT_ twins; closing such a
--      review needs sales.discount.approve.
-- New: private.min_price_lines(uuid, text, numeric, jsonb) (the one comparison, for the draft, the quote and the post).
-- Redefined (same signatures, volatility, security, settings and grants): public.sales_invoice_save_draft, public.sales_quote_save,
--   public.sales_quote_to_invoice, private.sales_invoice_post_core, private.pos_invoice_apply, public.sync_issue_resolve.
set local lock_timeout = '5s';

-- ================================================================ private.min_price_lines (new)
-- p_lines: rows of private.sales_doc_lines or of sales_invoice_lines. short = what the line lacks, in the document's currency.
create or replace function private.min_price_lines(p_company uuid, p_currency text, p_rate numeric, p_lines jsonb)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('line', y.line_no, 'item_id', y.item_id, 'min_price', trim_scale(y.mp),
                                               'net_price', trim_scale(round(y.after / y.qty, 4)), 'short', private.round_money(y.mp * y.qty) - y.after)
                            order by y.line_no), '[]'::jsonb)
    from (select l.line_no, l.item_id, l.qty, l.gross - l.discount - l.header_discount as after,
                 case when i.price_currency = p_currency then case when p_currency = 'SDG' then private.round_money(i.min_sale_price * l.factor) else i.min_sale_price * l.factor end
                      when p_currency = 'SDG' then private.round_to_step(i.min_sale_price * l.factor * p_rate,
                             (select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number' then (c.settings ->> 'price_rounding_step')::numeric end
                                from public.companies c where c.id = p_company))
                      else round(i.min_sale_price * l.factor / p_rate, 2) end as mp
            from jsonb_to_recordset(p_lines) as l(line_no int, item_id uuid, qty numeric, factor numeric, gross numeric, discount numeric, header_discount numeric)
            join public.items i on i.company_id = p_company and i.id = l.item_id and i.min_sale_price is not null) y
   where y.after < private.round_money(y.mp * y.qty);
$$;
revoke all on function private.min_price_lines(uuid, text, numeric, jsonb) from public, anon, authenticated;

-- ================================================================ public.sales_invoice_save_draft (latest earlier body: 20270122000008_draft_expected_version.sql)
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

-- ================================================================ public.sales_quote_save (latest earlier body: 20270112000002_sales_invoices.sql)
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
    if v_k not in ('id', 'request_id', 'branch_id', 'customer_id', 'quote_date', 'valid_until', 'price_list_id', 'currency', 'discount', 'notes', 'status', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif not v_has_lines and v_k not in ('id', 'request_id', 'valid_until', 'notes', 'status') then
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
                                       subtotal, discount_total, tax_total, total, notes, client_request_id, request_hash, created_by, updated_by)
      values (p_company_id, v_branch, v_number, v_cust.id, coalesce(v_qd, (now() at time zone v_tz)::date), v_vu, v_cust.currency, v_pl, v_prate, coalesce(v_status, 'draft'), v_disc,
              (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
              v_notes, v_req, v_hash, v_uid, v_uid)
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
               notes = case when p_quote ? 'notes' then v_notes else q.notes end, updated_at = now(), updated_by = v_uid
         where q.company_id = p_company_id and q.id = v_id
         returning * into v_doc;
        delete from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_doc.id;
      else
        update public.sales_quotes q
           set valid_until = case when p_quote ? 'valid_until' then v_vu else q.valid_until end, status = coalesce(v_status, q.status),
               notes = case when p_quote ? 'notes' then v_notes else q.notes end, updated_at = now(), updated_by = v_uid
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
    'total', v_doc.total, 'notes', v_doc.notes, 'created', (v_id is null and not v_replay), 'warnings', v_warn,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item_unit_id', l.item_unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_price', l.unit_price, 'list_price', l.list_price, 'discount', l.discount, 'header_discount', l.header_discount,
                       'tax_id', l.tax_id, 'tax_rate', l.tax_rate, 'tax_amount', l.tax_amount, 'net', l.net, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_quote_lines l where l.company_id = p_company_id and l.quote_id = v_doc.id))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsi_qsave$;

-- ================================================================ public.sales_quote_to_invoice (latest earlier body: 20270112000002_sales_invoices.sql)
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
                                     total, status, quote_id, draft_payments, notes, created_by, updated_by)
  values (p_company_id, v_q.branch_id, v_wh.id, v_q.customer_id, v_q.price_list_id, v_q.currency, v_q.price_rate, v_q.invoice_discount, v_q.subtotal, v_q.discount_total, v_q.tax_total,
          v_q.total, 'draft', v_q.id, '[]'::jsonb, v_q.notes, v_uid, v_uid)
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

-- ================================================================ private.sales_invoice_post_core (latest earlier body: 20270112000006_pos_server.sql)
create or replace function private.sales_invoice_post_core(p_company_id uuid, p_invoice_id uuid, p_approval jsonb, p_pos jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_core$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_cost boolean;
  v_pre public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_wh public.warehouses%rowtype;
  v_cust public.customers%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_tz text;
  v_at timestamptz := now();
  v_inst timestamptz := clock_timestamp();
  v_date date;
  v_today date;
  v_mat timestamptz;
  v_derr jsonb;
  v_items uuid[];
  r record;
  a record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_cur text;
  v_rate numeric := 1;
  v_age int;
  v_prn numeric;
  v_max numeric;
  v_eff numeric := 0;
  v_rd text;
  v_rc text;
  v_ver text;
  v_need_d boolean := false;
  v_need_c boolean := false;
/*T9-B>*/  v_need_l boolean := false;     -- a discount over the branch limit (v_need_d: that, or a price under an item's lowest)
  v_need_m boolean := false;
  v_min jsonb := '[]'::jsonb;    -- the lines under the items' lowest price
  v_short numeric := 0;          -- by how much, together
  v_mrate numeric;/*<T9-B*/
  v_own_d boolean;
  v_own_c boolean;
  v_tok_d text;
  v_tok_c text;
  v_appr_d uuid;
  v_appr_c uuid;
  v_dev uuid;
  v_upl uuid;
  v_cg boolean;
  v_via_d text;
  v_via_c text;
  v_ap_d jsonb;
  v_ap_c jsonb;
  v_cc jsonb;
  -- payments
  v_dp jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_m text;
  v_pc text;
  v_amt numeric;
  v_box public.cash_accounts%rowtype;
  v_boxf boolean;
  v_kind text;
  v_prows jsonb := '[]'::jsonb;
  v_others numeric := 0;
  v_credit numeric := 0;
  v_credit_n int := 0;
  v_usd_n int := 0;
  v_usd_amt numeric := 0;
  v_usd_idx int;
  v_t numeric;
  v_rem numeric;
  v_change numeric := 0;
  v_d numeric := 0;
  v_step numeric;
  v_chbox public.cash_accounts%rowtype;
  v_n0 int;
  -- journal
  v_number text;
  v_jl jsonb := '[]'::jsonb;
  v_fx jsonb;
  v_entry uuid;
  v_cogs uuid;
  v_cost_total numeric := 0;
  v_net numeric;
  v_dsc numeric;
  v_desc text;
  v_due date;
begin
  if p_pos is null then
    v_member := private.authorize(p_company_id, 'sales.invoice.post');
    v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  else
    v_member := (p_pos ->> 'member_id')::uuid;                                   -- the cashier of the device invoice (judged by the caller)
    v_cost := false;
  end if;
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if p_pos is null then
    perform private.authorize(p_company_id, 'sales.invoice.post', v_pre.branch_id);
  end if;

  -- ---------------------------------------------------------------- the approval shape
  if p_approval is not null then
    if jsonb_typeof(p_approval) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
    else
      for v_k in select k from jsonb_object_keys(p_approval) k loop
        if v_k not in ('token', 'discount_token', 'credit_token') or jsonb_typeof(p_approval -> v_k) <> 'string' then
          v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
          exit;
        end if;
      end loop;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- the document row lock, then the state (the scope is judged again on the locked row)
  select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if p_pos is null and v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.post', v_doc.branch_id);
  end if;
  if v_doc.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_dp := coalesce(v_doc.draft_payments, '[]'::jsonb);
  select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id for key share;
  if v_wh.kind = 'transit' or not v_wh.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                 'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end, 'warehouse_id', v_wh.id)))::text;
  end if;

  -- ---------------------------------------------------------------- the customer: locked (no key update) when a credit portion exists, before the credit check
  if exists (select 1 from jsonb_array_elements(v_dp) e where e ->> 'method' = 'credit') then
    select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_doc.customer_id for no key update;
  else
    select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_doc.customer_id for key share;
  end if;
  if not v_cust.is_active then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
  elsif not v_cust.all_branches
        and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_doc.branch_id) then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
  end if;
  if v_cust.currency <> v_doc.currency then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
  end if;
  v_cur := v_doc.currency;
  if v_doc.total <= 0 then
    v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
  end if;

  -- ---------------------------------------------------------------- the items ascending, the date, the period
  select array_agg(distinct l.item_id) into v_items from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
  perform private.lock_items(v_items);
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
  v_today := (v_at at time zone v_tz)::date;
  v_date := coalesce(v_doc.invoice_date, v_today);
  if v_date > v_today then
    v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
  else
    select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'invoice_date')), '[]'::jsonb) into v_derr
      from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
             (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
               where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock'))) e;
    v_errors := v_errors || v_derr;
  end if;

  -- ---------------------------------------------------------------- the lines as they are now (active item / tax, R54)
  for r in select l.line_no, l.item_id, l.qty, l.factor, l.tax_id, i.is_active as item_active, iu.unit_id/*T9-B>*/, i.is_sellable/*<T9-B*/, t.is_active as tax_active
             from public.sales_invoice_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
             join public.item_units iu on iu.company_id = l.company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
             left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
    if not r.item_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
    end if;
/*T9-B>*/    if p_pos is null and not r.is_sellable then      -- a device invoice is a sale already made: never refused for this
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'not_sellable');
    end if;/*<T9-B*/
    if r.tax_id is not null and not r.tax_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', r.tax_id);
    end if;
    v_w := private.qty_fraction_check(p_company_id, r.item_id, r.unit_id, r.qty, r.factor);
    if v_w is not null then
      v_errors := v_errors || (jsonb_build_object('line', r.line_no, 'field', 'qty') || v_w);
    end if;
  end loop;

  -- ---------------------------------------------------------------- the rate (a USD invoice, or a dollar payment)
  if v_cur = 'USD' or exists (select 1 from jsonb_array_elements(v_dp) e where e ->> 'method' = 'cash_usd') then
    if p_pos ? 'rate' then
      v_rate := (p_pos ->> 'rate')::numeric;                                     -- a device invoice: the rate the device sold at (judged by the caller, E2-I5)
    else
    v_inst := private.sales_rate_at(p_company_id, v_date);                       -- the rate in force on the invoice date (today's for today)
    v_rate := private.current_rate(p_company_id, 'USD', v_inst);
    v_age := private.rate_age_minutes(p_company_id, 'USD', v_inst);
    if v_age > 1440 then
      v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
    end if;
    end if;
  end if;
  -- the prices of USD-priced items were resolved at save at v_doc.price_rate; when the rate in force for this posting differs, say so (a warning, never a refusal;
  -- the saved prices stand). No cost figure is involved.
  if v_doc.price_rate is not null then
    v_prn := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
    if v_prn is distinct from v_doc.price_rate then
      v_warn := v_warn || jsonb_build_object('code', 'PRICE_RATE_CHANGED', 'detail', jsonb_build_object('saved_rate', v_doc.price_rate, 'current_rate', v_prn));
    end if;
  end if;

  -- ---------------------------------------------------------------- the payments: boxes, methods, the sum
  if jsonb_array_length(v_dp) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'required');
  end if;
  for v_p in select e from jsonb_array_elements(v_dp) e loop
    v_pi := v_pi + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_m := v_p ->> 'method';
    v_pc := v_p ->> 'currency';
    v_amt := (v_p ->> 'amount')::numeric;
    v_box := null; v_boxf := false;
    if v_m = 'credit' then
      if v_cust.is_cash_customer then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'credit_cash_customer');
      end if;
      if v_credit_n > 0 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_credit');
      end if;
      if v_pc <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      end if;
      v_credit_n := v_credit_n + 1;
      v_credit := v_credit + v_amt;
      v_others := v_others + v_amt;
    else
      if v_m = 'cash_usd' then
        if v_cur <> 'SDG' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_not_allowed');
        end if;
        if v_pc <> 'USD' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
        end if;
        if v_usd_n > 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_cash_usd');
        end if;
        v_usd_n := v_usd_n + 1;
        v_usd_amt := v_amt;
        v_usd_idx := v_pi;
      elsif v_pc <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      else
        v_others := v_others + v_amt;
      end if;
      v_kind := case when v_m = 'bank' then 'bank' else 'cash' end;
      if v_p ? 'cash_account_id' then
        select * into v_box from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
        elsif not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_inactive');
        elsif v_box.branch_id <> v_doc.branch_id then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_branch');
        elsif v_box.currency <> v_pc then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_currency');
        elsif v_box.kind <> v_kind then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_kind');
        else
          v_boxf := true;
        end if;
      else
        select x.* into v_box from public.cash_accounts x
         where x.company_id = p_company_id and x.branch_id = v_doc.branch_id and x.kind = v_kind and x.currency = v_pc and x.is_active
         order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                             and mm.key in ('cash', 'bank_default') and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
         limit 1;
        v_boxf := found;
        if not v_boxf then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_required');
        end if;
      end if;
    end if;
    if jsonb_array_length(v_errors) = v_n0 then
      v_prows := v_prows || jsonb_build_object('line_no', v_pi, 'method', v_m, 'cash_account_id', v_box.id, 'account_id', v_box.account_id, 'currency', v_pc,
        'amount', v_amt, 'reference', v_p -> 'reference', 'attachment_path', v_p -> 'attachment_path');
    end if;
  end loop;
  -- the sum: the payments cover the total exactly; a dollar payment covers the rest and the change leaves the SDG box. Change is paid out of CASH tendered only
  -- (I-4): never beside a credit portion (change_with_credit), never as much as the whole dollar tender or when the dollars are not needed (overtender).
  if jsonb_array_length(v_errors) = 0 then
    if v_usd_n = 0 then
      if v_others <> v_doc.total then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others);
      end if;
    else
      v_rem := v_doc.total - v_others;
      v_t := private.round_money(v_usd_amt * v_rate);
      if v_others > v_doc.total then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others);   -- the non-dollar methods alone exceed the total
      elsif v_rem <= 0 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'overtender');                          -- the dollars are not needed
      elsif v_t < v_rem then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others + v_t);
      else
        select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number' then (c.settings ->> 'price_rounding_step')::numeric end
          into v_step from public.companies c where c.id = p_company_id;
        v_change := private.round_to_step(v_t - v_rem, v_step);
        v_d := v_t - v_change - v_rem;
        if v_change >= v_t then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'overtender');
        elsif v_change > 0 and v_credit_n > 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'change_with_credit');
        elsif v_change > 0 then
          select x.* into v_chbox from public.cash_accounts x
           where x.company_id = p_company_id and x.branch_id = v_doc.branch_id and x.kind = 'cash' and x.currency = 'SDG' and x.is_active
           order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                               and mm.key = 'cash' and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
           limit 1;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'change_box_missing');
          end if;
        end if;
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the approvals: a discount above the branch limit, a credit the check refuses
  -- The discount of a line is its EFFECTIVE percentage against the list price frozen at save (ruling S18), measured NET OF TAX on both sides so a tax basis
  -- (inclusive / exclusive) can never hide a reduction: 1 - line net / net of (list_price x qty) (the line net is after the line and invoice discounts); a line with no list price is measured against its own gross; a price above the list is never a discount. The line and the
  -- invoice discount count together (10% + 10% is about 19%). The limit is branches.settings.max_discount_pct; absent, malformed or above 100 = 0, so any
  -- discount needs approval (provisional ruling S19). The amounts are the stored ones: post does not re-resolve the list price.
  select case when (b.settings ->> 'max_discount_pct') ~ '^[0-9]{1,3}(\.[0-9]{1,4})?$' and (b.settings ->> 'max_discount_pct')::numeric <= 100
              then (b.settings ->> 'max_discount_pct')::numeric end into v_max
    from public.branches b where b.company_id = p_company_id and b.id = v_doc.branch_id;
  v_max := coalesce(v_max, 0);
  select coalesce(max(case when x.base > 0 and x.after < x.base then (x.base - x.after) * 100 / x.base else 0 end), 0),
         coalesce(bool_or(x.base > 0 and (x.base - x.after) * 100 > v_max * x.base), false)
    into v_eff, v_need_d
    from (select case when y.tax_rate is null then y.b0 else (select t.net from private.compute_tax(y.b0, y.tax_rate, y.tax_inclusive) t) end as base,
                 y.net as after
            from (select l.net, l.tax_rate, l.tax_inclusive,
                         case when l.list_price is null then l.gross else private.round_money(l.list_price * l.qty) end as b0
                    from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id) y) x;
/*T9-B>*/  -- a price under the item's lowest one (items.min_sale_price) asks for the same approval as the discount: one permission, one token, whose context
  -- names both. The prices were made at v_doc.price_rate (a device's: its own rate); with neither, the rate in force.
  if exists (select 1 from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.min_sale_price is not null) then
    v_mrate := coalesce((p_pos ->> 'rate')::numeric, v_doc.price_rate);
    if v_mrate is null then
      begin
        v_mrate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
      exception when sqlstate 'P0001' then
        v_mrate := null;
      end;
    end if;
    v_min := private.min_price_lines(p_company_id, v_cur, v_mrate,
               (select jsonb_agg(to_jsonb(l) order by l.line_no) from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id));
    v_need_m := v_min <> '[]'::jsonb;
    v_short := coalesce((select sum((e ->> 'short')::numeric) from jsonb_array_elements(v_min) e), 0);
  end if;
  v_need_l := v_need_d;
  v_need_d := v_need_d or v_need_m;/*<T9-B*/
  if v_credit > 0 then
    v_cc := private.check_credit(p_company_id, v_cust.id, v_credit);
    v_need_c := not (v_cc ->> 'ok')::boolean;
  end if;
  if p_pos is null then
    v_own_d := v_need_d and private.has_permission(p_company_id, 'sales.discount.approve');
    v_own_c := v_need_c and private.has_permission(p_company_id, 'sales.credit.override');
    -- a token is bound to the FIGURES it approved and to the draft's version (I-2): the context's reason carries the maximum effective percentage (discount) or
    -- the credit amount, the invoice total and the draft's updated_at (microseconds); any save after the request changes it, so the token no longer matches.
    -- The context the app must request the token with is returned in the refusal (detail.context).
    v_ver := (extract(epoch from v_doc.updated_at) * 1000000)::bigint::text;
    v_rd := 'discount:' || round(v_eff, 4)::text || ':' || v_doc.total::text || ':' || v_ver;
/*T9-B>*/    if v_need_m then
      v_rd := case when v_need_l then v_rd || ':min_price:' || v_short::text else 'min_price:' || v_short::text || ':' || v_doc.total::text || ':' || v_ver end;
    end if;/*<T9-B*/
    v_rc := 'credit:' || v_credit::text || ':' || v_doc.total::text || ':' || v_ver;
    if v_need_d then
      if v_own_d then
        v_appr_d := v_member;
      else
        v_tok_d := coalesce(p_approval ->> 'discount_token', case when not (v_need_c and not v_own_c) then p_approval ->> 'token' end);
        if v_tok_d is null then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED',
            /*T9-B was "detail = jsonb_build_object('reason', 'discount', "*/detail = (case when v_need_m then jsonb_build_object('min_price_lines', v_min) else '{}'::jsonb end
                      || jsonb_build_object('reason', case when v_need_l then 'discount' else 'min_price' end, /*<T9-B*/'max_discount_pct', v_max, 'effective_pct', round(v_eff, 4),
                                        'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, /*T9-B was "'reason', v_rd))::text;"*/'reason', v_rd)))::text;/*<T9-B*/
        end if;
        v_ap_d := jsonb_build_object('token', v_tok_d);
        v_appr_d := private.verify_approval(p_company_id, v_ap_d, 'sales.discount.approve', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rd));
      end if;
    end if;
    if v_need_c then
      if v_own_c then
        v_appr_c := v_member;
      else
        v_tok_c := coalesce(p_approval ->> 'credit_token', case when not (v_need_d and not v_own_d) then p_approval ->> 'token' end);
        if v_tok_c is null then
          raise exception using errcode = 'P0001', message = 'CREDIT_LIMIT_EXCEEDED',
            detail = jsonb_build_object('limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit, 'overdue', v_cc -> 'overdue',
                                        'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rc))::text;
        end if;
        v_ap_c := jsonb_build_object('token', v_tok_c);
        v_appr_c := private.verify_approval(p_company_id, v_ap_c, 'sales.credit.override', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rc));
      end if;
    end if;
  else
    -- a device invoice (TRD 04 §4): the sale happened, so a missing approval never refuses it. Fix round 1, ruling A: the privileges of a device document
    -- are the MINIMUM of the named cashier and the uploader (the signed-in member who sent it; on a resolver retry the ORIGINAL uploader, never the resolver).
    --   * both hold the permission at the branch: clean, approved by the cashier (approved_via 'cashier');
    --   * only the named cashier holds it (another member's session uploaded it: the cashier was identified on the device by the POS PIN): approved by the
    --     cashier, approved_via 'device_pin', reviewed DISCOUNT_DEVICE_APPROVED / CREDIT_DEVICE_APPROVED;
    --   * else a member the DEVICE names (approver_member_id) who holds the permission AND pos.use at the branch AND a POS PIN (E2-C2, m2): approved by that
    --     member, approved_via 'device_pin', reviewed the same way;
    --   * else DISCOUNT_UNAPPROVED / CREDIT_UNAPPROVED (reviewed).
    -- pos_sync opens one review sync_issue for any of these.
    v_upl := coalesce(nullif(p_pos ->> 'uploader_member_id', '')::uuid, v_member);
    v_dev := nullif(p_pos ->> 'approver_member_id', '')::uuid;
    if v_dev is not null and (v_dev = v_member
         or not exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_dev and m.pos_pin_hash is not null)
         or not private.pos_member_grants(p_company_id, v_dev, v_doc.branch_id, 'pos.use')) then
      v_dev := null;                                                             -- the cashier named itself, or the named member cannot approve on this device
    end if;
    if v_need_d then
      v_cg := private.pos_member_grants(p_company_id, v_member, v_doc.branch_id, 'sales.discount.approve');
      if v_cg and (v_upl = v_member or private.pos_member_grants(p_company_id, v_upl, v_doc.branch_id, 'sales.discount.approve')) then
        v_appr_d := v_member; v_via_d := 'cashier';
      elsif v_cg or (v_dev is not null and private.pos_member_grants(p_company_id, v_dev, v_doc.branch_id, 'sales.discount.approve')) then
        v_appr_d := case when v_cg then v_member else v_dev end; v_via_d := 'device_pin';
/*T9-B>*/        if v_need_l then/*<T9-B*/
        v_warn := v_warn || jsonb_build_object('code', 'DISCOUNT_DEVICE_APPROVED',
                    'detail', jsonb_build_object('approver_member_id', v_appr_d, 'max_discount_pct', v_max, 'effective_pct', round(v_eff, 4)));
/*T9-B>*/        end if;
        if v_need_m then
          v_warn := v_warn || jsonb_build_object('code', 'MIN_PRICE_DEVICE_APPROVED', 'detail', jsonb_build_object('approver_member_id', v_appr_d, 'lines', v_min));
        end if;/*<T9-B*/
      else
/*T9-B>*/        if v_need_l then/*<T9-B*/
        v_warn := v_warn || jsonb_build_object('code', 'DISCOUNT_UNAPPROVED', 'detail', jsonb_build_object('max_discount_pct', v_max, 'effective_pct', round(v_eff, 4)));
/*T9-B>*/        end if;
        if v_need_m then
          v_warn := v_warn || jsonb_build_object('code', 'MIN_PRICE_UNAPPROVED', 'detail', jsonb_build_object('lines', v_min));
        end if;/*<T9-B*/
      end if;
    end if;
    if v_need_c then
      v_cg := private.pos_member_grants(p_company_id, v_member, v_doc.branch_id, 'sales.credit.override');
      if v_cg and (v_upl = v_member or private.pos_member_grants(p_company_id, v_upl, v_doc.branch_id, 'sales.credit.override')) then
        v_appr_c := v_member; v_via_c := 'cashier';
      elsif v_cg or (v_dev is not null and private.pos_member_grants(p_company_id, v_dev, v_doc.branch_id, 'sales.credit.override')) then
        v_appr_c := case when v_cg then v_member else v_dev end; v_via_c := 'device_pin';
        v_warn := v_warn || jsonb_build_object('code', 'CREDIT_DEVICE_APPROVED',
                    'detail', jsonb_build_object('approver_member_id', v_appr_c, 'limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit,
                                                 'overdue', v_cc -> 'overdue'));
      else
        v_warn := v_warn || jsonb_build_object('code', 'CREDIT_UNAPPROVED',
                    'detail', jsonb_build_object('limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit, 'overdue', v_cc -> 'overdue'));
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- the fiscal period, then the moves (the engine returns the amounts; the entry posts them)
  perform private.assert_period_open(p_company_id, v_date);
  v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
  for r in select l.id, l.line_no, l.item_id, l.base_qty, l.batch_id, i.track_batches
             from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock'
            order by l.item_id, l.batch_id nulls first, l.line_no loop
    if r.batch_id is null and r.track_batches then
      for a in select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, v_doc.warehouse_id, r.item_id, r.base_qty, v_date) f loop
        v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, a.batch_id, - a.base_qty, null,
                  'sale', 'sales_invoice', v_doc.id, r.id, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total - (v_mv ->> 'cost_amount')::numeric;
        insert into public.sales_invoice_line_batches (company_id, invoice_id, line_id, item_id, batch_id, base_qty)
        values (p_company_id, v_doc.id, r.id, r.item_id, a.batch_id, a.base_qty)
        on conflict (company_id, line_id, batch_id) do update set base_qty = public.sales_invoice_line_batches.base_qty + excluded.base_qty;
      end loop;
    else
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
                'sale', 'sales_invoice', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_cost_total := v_cost_total - (v_mv ->> 'cost_amount')::numeric;
      if r.batch_id is not null then
        insert into public.sales_invoice_line_batches (company_id, invoice_id, line_id, item_id, batch_id, base_qty)
        values (p_company_id, v_doc.id, r.id, r.item_id, r.batch_id, r.base_qty);
      end if;
    end if;
  end loop;

  -- ---------------------------------------------------------------- the number (late: the sequence row is held to the end), then the entries
  v_number := coalesce(p_pos ->> 'number', private.next_number(p_company_id, v_doc.branch_id, 'sales_invoice'));   -- a device invoice keeps its device number
  v_desc := 'فاتورة مبيعات ' || v_number;
  v_fx := case when v_cur = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
  for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' in ('cash', 'bank') loop
    v_jl := v_jl || (jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'debit', (v_p ->> 'amount')::numeric, 'branch_id', v_doc.branch_id,
                                        'memo', v_desc) || v_fx);
  end loop;
  if v_usd_n > 0 then
    for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' = 'cash_usd' loop
      v_jl := v_jl || jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'debit', v_usd_amt, 'currency', 'USD', 'exchange_rate', v_rate,
                                         'branch_id', v_doc.branch_id, 'memo', v_desc);
    end loop;
    if v_change > 0 then
      v_jl := v_jl || jsonb_build_object('account_id', v_chbox.account_id, 'credit', v_change, 'currency', 'SDG', 'branch_id', v_doc.branch_id,
                                         'memo', v_desc || ' - الباقي');
    end if;
    if v_d > 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', 'credit', v_d, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    elsif v_d < 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', 'debit', - v_d, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    end if;
  end if;
  if v_credit > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'ar', 'debit', v_credit, 'branch_id', v_doc.branch_id, 'party_type', 'customer', 'party_id', v_cust.id,
                                        'memo', v_desc) || v_fx);
  end if;
  -- the revenue legs (decision O34): revenue is credited GROSS of the explicit discounts (net of tax) and the discounts are debited to the Discounts Allowed
  -- account (key 'sales_discount', 4122; unmapped = VALIDATION_FAILED account_mapping/missing from the engine). v_dsc = sum over the lines of
  -- (net of tax of the gross) - (the line's net), i.e. the line discounts and the invoice-discount shares taken out of the tax; so Cr sales = v_net + v_dsc
  -- balances against the Dr leg and every other leg exactly (a rounding remainder stays with the revenue leg). A price lowered by pos.price.override is not a
  -- discount: the line's gross is already the lower price. Zero discount = no discount leg. Cancel reverses the whole entry.
  select coalesce(sum(l.net), 0),
         coalesce(sum(case when l.tax_rate is null then l.gross else (select t.net from private.compute_tax(l.gross, l.tax_rate, l.tax_inclusive) t) end - l.net), 0)
    into v_net, v_dsc
    from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
  if v_net + v_dsc > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'sales', 'credit', v_net + v_dsc, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end if;
  if v_dsc > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'sales_discount', 'debit', v_dsc, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end if;
  for r in select t.account_out as acc, sum(l.tax_amount) as amt
             from public.sales_invoice_lines l left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id and l.tax_amount > 0
            group by t.account_out order by t.account_out nulls last loop
    v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_output') else jsonb_build_object('account_id', r.acc) end
                     || jsonb_build_object('credit', r.amt, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end loop;
  v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'sales_invoice', v_doc.id, v_desc, v_jl);
  if v_cost_total > 0 then
    v_cogs := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'sales_invoice_cogs', v_doc.id, 'تكلفة مبيعات ' || v_number,
      jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'branch_id', v_doc.branch_id, 'debit', v_cost_total, 'memo', v_desc),
                        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_cost_total, 'memo', v_desc)));
  end if;

  -- ---------------------------------------------------------------- the payment rows and the document
  for v_p in select e from jsonb_array_elements(v_prows) e loop
    insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base,
                                          change_amount, reference, attachment_path, created_by)
    values (p_company_id, v_doc.branch_id, 'sales_invoice', v_doc.id, (v_p ->> 'line_no')::int, v_p ->> 'method', nullif(v_p ->> 'cash_account_id', '')::uuid,
            v_p ->> 'currency', (v_p ->> 'amount')::numeric,
            case when v_p ->> 'currency' = 'USD' then v_rate else 1 end,
            case when v_p ->> 'method' = 'cash_usd' then v_t else private.round_money((v_p ->> 'amount')::numeric * case when v_p ->> 'currency' = 'USD' then v_rate else 1 end) end,
            case when v_p ->> 'method' = 'cash_usd' then v_change else 0 end, v_p ->> 'reference', v_p ->> 'attachment_path', v_uid);
  end loop;
  v_due := coalesce(v_doc.due_date, case when v_credit > 0 and v_cust.payment_terms_days is not null then v_date + v_cust.payment_terms_days end);
  update public.sales_invoices i
     -- fix round 1 (F): an SDG invoice is at rate 1 and total_base = total, whatever its payments (spec D of 000002); the rate of a dollar payment lives on
     -- its payment row. Only a USD invoice carries the USD rate.
     set status = 'posted', number = v_number, invoice_date = v_date, due_date = v_due, exchange_rate = case when v_cur = 'USD' then v_rate else 1 end,
         total_base = private.round_money(i.total * case when v_cur = 'USD' then v_rate else 1 end), paid_amount = i.total - v_credit, balance_due = v_credit, change_amount = v_change,
         approved_by = coalesce(v_appr_c, v_appr_d), journal_entry_id = v_entry, cogs_entry_id = v_cogs, draft_payments = null,
         posted_at = v_at, posted_by = v_uid, updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = 'draft'
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
  end if;
  perform private.audit_event(p_company_id, 'sales_invoice_post', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'currency', v_doc.currency, 'balance_due', v_doc.balance_due,
                       'entry_id', v_entry, 'approved_by', v_doc.approved_by, 'self_approved_discount', coalesce(v_need_d/*T9-B>*/ and v_need_l/*<T9-B*/ and v_appr_d = v_member, false),
                       'self_approved_credit', coalesce(v_need_c and v_appr_c = v_member, false))/*T9-B>*/
    || case when v_need_m then jsonb_build_object('min_price_lines', v_min, 'min_price_approved_by', v_appr_d,
                                                  'self_approved_min_price', coalesce(v_appr_d = v_member, false)) else '{}'::jsonb end/*<T9-B*/
    || case when p_pos is null then '{}'::jsonb
            else jsonb_build_object('origin', 'pos', 'uploader_member_id', p_pos -> 'uploader_member_id', 'cashier_member_id', v_member,
                                    'resolver_member_id', p_pos -> 'resolver_member_id',
                                    'approved_via', case when 'device_pin' in (v_via_d, v_via_c) then 'device_pin' else coalesce(v_via_d, v_via_c) end,
                                    'discount_approved_by', v_appr_d, 'approved_via_discount', v_via_d,
                                    'credit_approved_by', v_appr_c, 'approved_via_credit', v_via_c) end);

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'warehouse_id', v_doc.warehouse_id,
    'customer_id', v_doc.customer_id, 'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'currency', v_doc.currency,
    'exchange_rate', v_doc.exchange_rate, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', v_doc.total_base, 'paid_amount', v_doc.paid_amount, 'balance_due', v_doc.balance_due, 'change_amount', v_doc.change_amount,
    'journal_entry_id', v_doc.journal_entry_id, 'approved_by', v_doc.approved_by,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'qty', l.qty, 'base_qty', l.base_qty,
                       'unit_price', l.unit_price, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'batch_id', b.batch_id, 'base_qty', b.base_qty)
                                         order by l.line_no, bt.expiry_date nulls last, bt.batch_no), '[]'::jsonb)
                  from public.sales_invoice_line_batches b join public.sales_invoice_lines l on l.company_id = b.company_id and l.id = b.line_id
                  join public.batches bt on bt.company_id = b.company_id and bt.id = b.batch_id
                 where b.company_id = p_company_id and b.invoice_id = v_doc.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'cash_account_id', x.cash_account_id, 'currency', x.currency,
                       'amount', x.amount, 'rate', x.rate, 'amount_base', x.amount_base, 'change_amount', x.change_amount) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'sales_invoice' and x.document_id = v_doc.id),
    'warnings', v_warn)
    || case when v_cost then jsonb_build_object('cogs_entry_id', v_doc.cogs_entry_id) else '{}'::jsonb end;
end $mzsi_core$;

-- ================================================================ private.pos_invoice_apply (latest earlier body: 20270112000006_pos_server.sql)
create or replace function private.pos_invoice_apply(p_company uuid, p_term public.pos_terminals, p_doc jsonb, p_batch uuid, p_uploader uuid,
                                                     p_resolver uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_review constant text[] := array['DISCOUNT_UNAPPROVED', 'CREDIT_UNAPPROVED', 'DISCOUNT_DEVICE_APPROVED', 'CREDIT_DEVICE_APPROVED',/*T9-B>*/ 'MIN_PRICE_UNAPPROVED', 'MIN_PRICE_DEVICE_APPROVED',/*<T9-B*/ 'PRICE_OVERRIDE_UNAPPROVED',
                                    'SHIFT_CLOSED', 'SHIFT_UNKNOWN', 'RATE_OUT_OF_RANGE', 'TOTAL_MISMATCH', 'STOCK_DATE_MOVED'];
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid := private.pos_uuid(p_doc -> 'client_uuid');
  v_cashier uuid := private.pos_uuid(p_doc -> 'cashier_member_id');
  v_cat timestamptz := private.pos_ts(p_doc -> 'client_created_at');
  v_at timestamptz;
  v_floor timestamptz;
  v_number text;
  v_cust public.customers%rowtype;
  v_wh uuid;
  v_dd jsonb;
  v_date date;
  v_new date;
  v_tz text;
  v_warn jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_l jsonb;
  v_disc numeric := 0;
  v_calc jsonb;
  v_rows jsonb;
  v_r jsonb;
  v_n int;
  v_lr numeric;
  v_drate numeric;
  v_sr numeric;
  v_prate numeric;
  v_pays jsonb := '[]'::jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_amt numeric;
  v_change numeric := 0;
  v_done boolean := false;
  v_total numeric;
  v_sum numeric;
  v_tsum numeric;
  v_dtax numeric;
  v_dtot numeric;
  v_after numeric;
  v_net numeric;
  v_base numeric;
  v_tax public.taxes%rowtype;
  v_tid uuid;
  v_bad jsonb;
  v_derr jsonb;
  v_shift public.pos_shifts%rowtype;
  v_cash numeric;
  v_late uuid;
  v_post jsonb;
  v_review jsonb;
  v_issue uuid;
begin
  if jsonb_typeof(p_doc) is distinct from 'object' then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'invoice', 'code', 'invalid')));
  end if;
  for v_k in select k from jsonb_object_keys(p_doc) k loop
    if v_k not in ('client_uuid', 'number', 'shift_client_uuid', 'cashier_member_id', 'approver_member_id', 'client_created_at', 'customer_id',
                   'customer_snapshot', 'currency', 'rate_used', 'lines', 'discount', 'totals', 'payments', 'change_due', 'type', 'share_token', 'notes',
                   'original_client_uuid', 'original_invoice_id') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(p_doc ->> 'type', 'invoice') <> 'invoice' then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'not_supported');               -- returns are made online in this version
  end if;
  if v_id is null then v_errors := v_errors || jsonb_build_object('field', 'client_uuid', 'code', 'invalid'); end if;
  if jsonb_typeof(p_doc -> 'number') = 'string' and left(p_doc ->> 'number', char_length(p_term.code) + 1) = p_term.code || '-'
     and substr(p_doc ->> 'number', char_length(p_term.code) + 2) ~ '^[0-9]{6,9}$' then
    v_number := p_doc ->> 'number';
  else
    v_errors := v_errors || jsonb_build_object('field', 'number', 'code', 'invalid');                   -- <this terminal's code>-<6..9 digits>
  end if;
  if v_cashier is null then v_errors := v_errors || jsonb_build_object('field', 'cashier_member_id', 'code', 'invalid'); end if;
  if coalesce(jsonb_typeof(p_doc -> 'approver_member_id'), 'null') <> 'null' and private.pos_uuid(p_doc -> 'approver_member_id') is null then
    v_errors := v_errors || jsonb_build_object('field', 'approver_member_id', 'code', 'invalid');
  end if;
  if v_cat is null then v_errors := v_errors || jsonb_build_object('field', 'client_created_at', 'code', 'invalid'); end if;
  if coalesce(p_doc ->> 'currency', 'SDG') <> 'SDG' then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'not_supported');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'customer_id'), 'null') <> 'null' and private.pos_uuid(p_doc -> 'customer_id') is null then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'shift_client_uuid'), 'null') <> 'null' and private.pos_uuid(p_doc -> 'shift_client_uuid') is null then
    v_errors := v_errors || jsonb_build_object('field', 'shift_client_uuid', 'code', 'invalid');
  end if;
  if jsonb_typeof(p_doc -> 'lines') is distinct from 'array' or jsonb_array_length(p_doc -> 'lines') not between 1 and 500 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'discount'), 'null') <> 'null' then
    v_disc := private.pos_money(p_doc -> 'discount');
    if v_disc is null then v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid'); end if;
  end if;
  v_total := private.pos_money(p_doc -> 'totals' -> 'total');
  if v_total is null then v_errors := v_errors || jsonb_build_object('field', 'totals', 'code', 'invalid'); end if;
  if coalesce(jsonb_typeof(p_doc -> 'change_due'), 'null') <> 'null' then
    v_change := private.pos_money(p_doc -> 'change_due');
    if v_change is null then v_errors := v_errors || jsonb_build_object('field', 'change_due', 'code', 'invalid'); end if;
  end if;
  -- the device rate (E2-I5): {USD: a positive number (8 decimals at most), effective_at?}
  if coalesce(jsonb_typeof(p_doc -> 'rate_used'), 'null') <> 'null' then
    if jsonb_typeof(p_doc -> 'rate_used') = 'object' and jsonb_typeof(p_doc -> 'rate_used' -> 'USD') in ('number', 'string')
       and (p_doc -> 'rate_used' ->> 'USD') ~ '^[0-9]{1,12}(\.[0-9]{1,8})?$' and (p_doc -> 'rate_used' ->> 'USD')::numeric > 0 then
      v_drate := (p_doc -> 'rate_used' ->> 'USD')::numeric;
    elsif not (jsonb_typeof(p_doc -> 'rate_used') = 'object' and coalesce(jsonb_typeof(p_doc -> 'rate_used' -> 'USD'), 'null') = 'null') then
      v_errors := v_errors || jsonb_build_object('field', 'rate_used', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'share_token'), 'null') <> 'null' and jsonb_typeof(p_doc -> 'share_token') <> 'string' then
    v_errors := v_errors || jsonb_build_object('field', 'share_token', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'notes'), 'null') <> 'null' and (jsonb_typeof(p_doc -> 'notes') <> 'string' or char_length(p_doc ->> 'notes') > 400) then
    v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
  end if;
  -- the payments: their shape (the engine judges the boxes and the sum)
  if jsonb_typeof(p_doc -> 'payments') is distinct from 'array' or jsonb_array_length(p_doc -> 'payments') not between 1 and 10 then
    v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid');
  else
    for v_p in select e from jsonb_array_elements(p_doc -> 'payments') e loop
      v_pi := v_pi + 1;
      v_amt := private.pos_money(v_p -> 'amount');
      if jsonb_typeof(v_p) <> 'object' or (v_p ->> 'method') is null or (v_p ->> 'method') not in ('cash', 'bank', 'credit', 'cash_usd')
         or v_amt is null or v_amt <= 0 or (v_p ->> 'currency') is null or (v_p ->> 'currency') not in ('SDG', 'USD')
         or (coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' and (jsonb_typeof(v_p -> 'reference') <> 'string' or char_length(v_p ->> 'reference') > 120))
         or exists (select 1 from jsonb_object_keys(v_p) k where k not in ('method', 'amount', 'currency', 'reference')) then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
      else
        v_pays := v_pays || (jsonb_build_object('method', v_p ->> 'method', 'amount', v_amt, 'currency', v_p ->> 'currency')
                             || case when jsonb_typeof(v_p -> 'reference') = 'string' then jsonb_build_object('reference', v_p ->> 'reference') else '{}'::jsonb end);
      end if;
    end loop;
  end if;
  perform private.pos_fail(v_errors);

  -- the cashier: an active member with pos.use at the terminal's branch (round 1, ruling A: not necessarily the uploader; privileges = minimum of both)
  if not private.pos_member_grants(p_company, v_cashier, p_term.branch_id, 'pos.use') then
    raise exception using errcode = 'P0001', message = 'CASHIER_NOT_ALLOWED', detail = jsonb_build_object('member_id', v_cashier)::text;
  end if;
  -- the customer: none = the cash customer (the engine judges active / branch / currency)
  if coalesce(jsonb_typeof(p_doc -> 'customer_id'), 'null') = 'null' then
    select * into v_cust from public.customers c where c.company_id = p_company and c.is_cash_customer;
  else
    select * into v_cust from public.customers c where c.company_id = p_company and c.id = (p_doc ->> 'customer_id')::uuid;
  end if;
  if not found then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'customer_id', 'code', 'not_found')));
  end if;
  -- the warehouse: the branch's sales warehouse
  select w.id into v_wh from public.warehouses w
   where w.company_id = p_company and w.branch_id = p_term.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active;
  if v_wh is null then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'required')));
  end if;
  -- the shift: one the server does not know (its upload was rejected) or already closed never stops the sale, but it is reviewed (E2-I2)
  if coalesce(jsonb_typeof(p_doc -> 'shift_client_uuid'), 'null') <> 'null' then
    select * into v_shift from public.pos_shifts s
     where s.company_id = p_company and s.id = (p_doc ->> 'shift_client_uuid')::uuid and s.terminal_id = p_term.id for update;
    if v_shift.id is null then
      v_warn := v_warn || jsonb_build_object('code', 'SHIFT_UNKNOWN', 'detail', jsonb_build_object('shift_client_uuid', p_doc ->> 'shift_client_uuid'));
    elsif v_shift.status = 'closed' then
      v_warn := v_warn || jsonb_build_object('code', 'SHIFT_CLOSED', 'detail', jsonb_build_object('shift_id', v_shift.id, 'closed_at', v_shift.closed_at));
    end if;
  end if;
  -- the date (E2-I9): the device time, never before the shift's opening (or the terminal's approval without a shift)
  v_floor := coalesce(v_shift.opened_at, p_term.approved_at, p_term.created_at);
  v_at := v_cat;
  if v_at < v_floor then
    v_warn := v_warn || jsonb_build_object('code', 'CLOCK_SKEW', 'detail', jsonb_build_object('field', 'client_created_at', 'device', v_cat, 'used', v_floor));
    v_at := v_floor;
  end if;
  v_dd := private.pos_doc_date(p_company, v_at);
  v_date := (v_dd ->> 'date')::date;
  v_warn := v_warn || (v_dd -> 'warnings');

  -- the rate (E2-I5): the device's rate_used prices the USD items and values a dollar payment. It is expected to be one of the company's USD rates in force
  -- between 48 hours before the sale and now; another rate still posts (the sale happened at it) with RATE_OUT_OF_RANGE for review. No rate sent = the
  -- server's rate of the posting date.
  begin
    v_sr := private.current_rate(p_company, 'USD', private.sales_rate_at(p_company, v_date));
  exception when sqlstate 'P0001' then
    v_sr := null;
  end;
  v_lr := coalesce(v_drate, v_sr);

  -- the lines, priced as sold (only the keys the line engine knows; the line's tax is the item's (S22): a device tax is judged with the totals below)
  for v_l in select e from jsonb_array_elements(p_doc -> 'lines') e loop
    v_lines := v_lines || case when jsonb_typeof(v_l) = 'object'
                               then (select coalesce(jsonb_object_agg(x.key, x.value), '{}'::jsonb) from jsonb_each(v_l) x
                                      where x.key in ('item_id', 'item_unit_id', 'qty', 'unit_price', 'discount', 'batch_id', 'weight_from_barcode'))
                               else v_l end;
  end loop;
  v_calc := private.sales_doc_lines(p_company, v_lines, v_disc, true, p_term.branch_id, v_cust.price_list_id, 'SDG', v_lr, true);
  perform private.pos_fail(v_calc -> 'errors');
  v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;
  v_rows := v_calc -> 'rows';
  -- the device rate is judged only when it is used (a USD-priced line, or a dollar payment): round 1, m3
  if v_drate is not null and (v_prate is not null or exists (select 1 from jsonb_array_elements(v_pays) e where e ->> 'method' = 'cash_usd'))
     and not exists (select 1 from public.exchange_rates x
                      where x.company_id = p_company and x.currency = 'USD' and x.rate = v_drate
                        and x.effective_at <= clock_timestamp()
                        and (x.effective_at > v_at - interval '48 hours'
                             or x.id = (select y.id from public.exchange_rates y
                                         where y.company_id = p_company and y.currency = 'USD' and y.effective_at <= v_at - interval '48 hours'
                                         order by y.effective_at desc, y.created_at desc, y.id desc limit 1))) then
    v_warn := v_warn || jsonb_build_object('code', 'RATE_OUT_OF_RANGE', 'detail', jsonb_build_object('device_rate', v_drate, 'server_rate', v_sr));
  end if;
  -- the device total differs from the server's arithmetic (E2-I5, round 1 ruling C): accepted with the DEVICE's tax figures only when the difference is the tax.
  -- Every line must carry tax_amount and line_total; a line naming no tax has tax 0; a line naming a tax names a tax of the company that is the item's
  -- current tax or still active, and its tax_amount is compute_tax(the line's amount after discounts, that tax) within 0.01 (else TAX_UNEXPLAINED, refused);
  -- the line's own arithmetic holds (net + tax = line_total) and the lines add up to the device total (else TOTAL_MISMATCH, refused).
  if v_total <> (v_calc ->> 'total')::numeric then
    v_bad := null; v_sum := 0; v_tsum := 0;
    for v_r, v_n in select e, n from jsonb_array_elements(v_rows) with ordinality t(e, n) order by n loop
      v_l := p_doc -> 'lines' -> (v_n - 1);
      v_dtax := private.pos_money(v_l -> 'tax_amount');
      v_dtot := private.pos_money(v_l -> 'line_total');
      v_tid := private.pos_uuid(v_l -> 'tax_id');
      v_tax := null;
      v_after := (v_r ->> 'gross')::numeric - (v_r ->> 'discount')::numeric - (v_r ->> 'header_discount')::numeric;
      if v_dtax is null or v_dtot is null then
        v_bad := jsonb_build_object('line', v_n, 'code', 'TOTAL_MISMATCH', 'device_line_total', v_l -> 'line_total', 'device_tax_amount', v_l -> 'tax_amount');
        exit;
      end if;
      if v_tid is not null then
        select * into v_tax from public.taxes t
         where t.company_id = p_company and t.id = v_tid and (t.is_active or t.id is not distinct from (v_r ->> 'tax_id')::uuid);
      end if;
      if (v_tid is not null and v_tax.id is null)
         or (v_tax.id is null and v_dtax <> 0)
         or (v_tax.id is not null and abs(v_dtax - (select t.tax from private.compute_tax(v_after, v_tax.rate, v_tax.is_inclusive) t)) > 0.01) then
        v_bad := jsonb_build_object('line', v_n, 'code', 'TAX_UNEXPLAINED', 'tax_id', v_tid, 'device_tax_amount', v_dtax, 'amount', v_after,
                                    'expected_tax', case when v_tax.id is not null then (select t.tax from private.compute_tax(v_after, v_tax.rate, v_tax.is_inclusive) t) end);
        exit;
      end if;
      v_net := v_after - case when v_tax.is_inclusive then v_dtax else 0 end;
      v_base := case when v_tax.id is null then (v_r ->> 'gross')::numeric
                     else (select t.net from private.compute_tax((v_r ->> 'gross')::numeric, v_tax.rate, v_tax.is_inclusive) t) end;
      if v_net < 0 or v_net + v_dtax <> v_dtot or v_base < v_net then
        v_bad := jsonb_build_object('line', v_n, 'code', 'TOTAL_MISMATCH', 'device_line_total', v_l -> 'line_total', 'device_tax_amount', v_l -> 'tax_amount', 'amount', v_after);
        exit;
      end if;
      v_rows := jsonb_set(v_rows, array[(v_n - 1)::text],
                  v_r || jsonb_build_object('tax_id', case when v_tax.is_active then v_tax.id end, 'tax_rate', v_tax.rate, 'tax_inclusive', v_tax.is_inclusive,
                                            'net', v_net, 'tax_amount', v_dtax, 'line_total', v_dtot));
      v_sum := v_sum + v_dtot;
      v_tsum := v_tsum + v_dtax;
    end loop;
    if v_bad ->> 'code' = 'TAX_UNEXPLAINED' then
      raise exception using errcode = 'P0001', message = 'TAX_UNEXPLAINED',
        detail = (jsonb_build_object('device_total', v_total, 'server_total', (v_calc ->> 'total')::numeric) || (v_bad - 'code'))::text;
    end if;
    if v_bad is not null or v_sum <> v_total then
      raise exception using errcode = 'P0001', message = 'TOTAL_MISMATCH',
        detail = (jsonb_build_object('device_total', v_total, 'server_total', (v_calc ->> 'total')::numeric) || coalesce(v_bad - 'code', '{}'::jsonb))::text;
    end if;
    v_warn := v_warn || jsonb_build_object('code', 'TOTAL_MISMATCH', 'detail', jsonb_build_object('device_total', v_total, 'server_total', (v_calc ->> 'total')::numeric,
                                                                                                  'device_tax_total', v_tsum, 'server_tax_total', (v_calc ->> 'tax_total')::numeric));
    v_calc := v_calc || jsonb_build_object('tax_total', v_tsum, 'total', v_total);
  end if;
  -- a price that is not the list price (or an item with none) needs pos.price.override (S18); clean only when BOTH the named cashier and the uploader hold it
  -- (round 1, ruling A); else it posts, for review (E2-I6)
  if not (private.pos_member_grants(p_company, v_cashier, p_term.branch_id, 'pos.price.override')
          and (p_uploader = v_cashier or private.pos_member_grants(p_company, p_uploader, p_term.branch_id, 'pos.price.override'))) then
    select jsonb_agg(jsonb_build_object('line', (r ->> 'line_no')::int, 'unit_price', (r ->> 'unit_price')::numeric, 'list_price', (r ->> 'list_price')::numeric)
                     order by (r ->> 'line_no')::int) into v_review
      from jsonb_array_elements(v_rows) r
     where r ->> 'list_price' is null or (r ->> 'unit_price')::numeric <> (r ->> 'list_price')::numeric;
    if v_review is not null then
      v_warn := v_warn || jsonb_build_object('code', 'PRICE_OVERRIDE_UNAPPROVED', 'detail', jsonb_build_object('lines', v_review));
    end if;
    v_review := null;
  end if;
  -- a stock count / an opening posted after the device day blocks that date for the stock lines (stock_doc_date_errors): the sale posts on the first day it
  -- allows (never after today) and is reviewed (E2-I9: STOCK_DATE_MOVED)
  select coalesce(jsonb_agg(jsonb_build_object('line', (r ->> 'line_no')::int, 'item_id', r ->> 'item_id') order by (r ->> 'line_no')::int), '[]'::jsonb) into v_l
    from jsonb_array_elements(v_rows) r where r ->> 'kind' = 'stock';
  v_derr := private.stock_doc_date_errors(p_company, v_wh, v_date, v_l);
  if exists (select 1 from jsonb_array_elements(v_derr) e where e ->> 'code' in ('before_count', 'before_opening')) then
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company;
    select least(max(case when e ->> 'code' = 'before_count' then (e ->> 'count_date')::date + 1 else (e ->> 'opening_date')::date end),
                 (now() at time zone v_tz)::date)
      into v_new from jsonb_array_elements(v_derr) e where e ->> 'code' in ('before_count', 'before_opening');
    v_new := private.first_open_date(p_company, v_new);
    if v_new > v_date then
      v_warn := v_warn || jsonb_build_object('code', 'STOCK_DATE_MOVED', 'detail', jsonb_build_object('device_date', v_date, 'posted_date', v_new, 'errors', v_derr));
      v_date := v_new;
    end if;
  end if;

  -- the change comes back out of the SDG cash handed over (with a dollar payment the engine computes the change itself)
  if v_change > 0 and not exists (select 1 from jsonb_array_elements(v_pays) e where e ->> 'method' = 'cash_usd') then
    v_l := '[]'::jsonb;
    for v_p in select e from jsonb_array_elements(v_pays) with ordinality t(e, n) order by n loop
      if not v_done and v_p ->> 'method' = 'cash' and v_p ->> 'currency' = 'SDG' and (v_p ->> 'amount')::numeric > v_change then
        v_p := v_p || jsonb_build_object('amount', (v_p ->> 'amount')::numeric - v_change);   -- only the first such cash line gives the change
        v_done := true;
      end if;
      v_l := v_l || jsonb_build_array(v_p);
    end loop;
    if not v_done then
      perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'change_due', 'code', 'invalid')));
    end if;
    v_pays := v_l;
  end if;

  -- the draft under the device id, then the shared engine with the device number
  insert into public.sales_invoices (id, company_id, branch_id, warehouse_id, invoice_date, customer_id, price_list_id, currency, price_rate, invoice_discount,
                                     subtotal, discount_total, tax_total, total, status, draft_payments, notes, origin, terminal_id, shift_id, cashier_member_id,
                                     client_created_at, pos_shift_client_uuid, created_by, updated_by)
  values (v_id, p_company, p_term.branch_id, v_wh, v_date, v_cust.id, v_cust.price_list_id, 'SDG', v_prate, v_disc,
          (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
          'draft', v_pays, nullif(btrim(p_doc ->> 'notes'), ''), 'pos', p_term.id, v_shift.id, v_cashier, v_cat,
          private.pos_uuid(p_doc -> 'shift_client_uuid'), v_uid, v_uid);
  insert into public.sales_invoice_lines (company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                          tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total, batch_id, weight_from_barcode)
  select p_company, v_id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
         (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric, (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric,
         (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
         (x ->> 'line_total')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'weight_from_barcode')::boolean
    from jsonb_array_elements(v_rows) x;
  v_post := private.sales_invoice_post_core(p_company, v_id, null,
              jsonb_build_object('member_id', v_cashier, 'number', v_number, 'approver_member_id', p_doc ->> 'approver_member_id', 'uploader_member_id', p_uploader,
                                 'resolver_member_id', p_resolver)
              || case when v_drate is not null then jsonb_build_object('rate', v_drate) else '{}'::jsonb end);
  v_warn := v_warn || coalesce(v_post -> 'warnings', '[]'::jsonb);
  -- the device share token: a token the server refuses (format, taken) is a warning, never the sale's refusal (E2-M5)
  if jsonb_typeof(p_doc -> 'share_token') = 'string' then
    begin
      perform private.register_share_token(p_company, 'sales_invoice', v_id, p_doc ->> 'share_token', v_cashier);
    exception when sqlstate 'P0001' then
      v_warn := v_warn || jsonb_build_object('code', 'SHARE_TOKEN_REJECTED', 'detail', jsonb_build_object('reason', sqlerrm));
    end;
  end if;
  -- a sale into a CLOSED shift: the close counted its cash as over / short; reverse that cash out of cash_over_short (E2-I2), so the drawer holds it once
  if v_shift.status = 'closed' then
    select coalesce(sum(case when p.method = 'cash' and p.currency = 'SDG' then p.amount else 0 end), 0)
           - coalesce(sum(case when p.method = 'cash_usd' then p.change_amount else 0 end), 0)
      into v_cash from public.document_payments p
     where p.company_id = p_company and p.document_type = 'sales_invoice' and p.document_id = v_id;
    v_late := private.pos_late_cash(p_company, v_shift, v_id, v_cash, 'بيع ' || v_number, v_date);
  end if;
  -- posted, but someone must look at it
  select jsonb_agg(w) into v_review from jsonb_array_elements(v_warn) w where w ->> 'code' = any (c_review);
  if v_review is not null then
    v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, 'invoice', v_id, 'review', v_review -> 0 ->> 'code',
                                      jsonb_build_object('warnings', v_review), p_doc, v_id, p_uploader);
  end if;
  return jsonb_build_object('client_uuid', v_id, 'status', 'posted', 'id', v_id, 'number', v_post ->> 'number', 'warnings', v_warn)
         || case when v_late is not null then jsonb_build_object('late_cash_entry_id', v_late) else '{}'::jsonb end
         || case when v_issue is not null then jsonb_build_object('issue_id', v_issue) else '{}'::jsonb end;
end $$;

-- ================================================================ public.sync_issue_resolve (latest earlier body: 20270113000012_pos_cashier_is_uploader.sql)
create or replace function public.sync_issue_resolve(p_company_id uuid, p_issue_id uuid, p_action text, p_payload jsonb default null, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_i public.sync_issues%rowtype;
  v_t public.pos_terminals%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_doc jsonb;
  v_r jsonb;
  v_inv uuid;
  v_reason text := nullif(btrim(p_reason), '');
  v_upl uuid;
  v_items uuid[];
begin
  v_member := private.authorize(p_company_id, 'pos.sync.resolve');
  select * into v_i from public.sync_issues i where i.company_id = p_company_id and i.id = p_issue_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.sync.resolve', v_i.branch_id);
  if p_action is null or p_action not in ('retry', 'discard', 'accept') then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_discardable');
  elsif p_action = 'accept' and v_i.kind <> 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_applicable');
  end if;
  if v_i.status <> 'open' then
    v_errors := v_errors || jsonb_build_object('field', 'issue_id', 'code', 'not_open');
  end if;
  -- N6 (O41): a CASHIER_NOT_UPLOADER document is judged as its original uploader whoever retries it and its cashier cannot be edited: not retryable
  if p_action = 'retry' and (v_i.kind = 'review' or v_i.error_code in ('CLIENT_UUID_CONFLICT', 'CASHIER_NOT_UPLOADER')) then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_retryable');
  end if;
  if v_reason is not null and char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'rejected' and (v_i.doc_type = 'invoice' or v_i.error_code = 'CASHIER_NOT_UPLOADER') and v_reason is null then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
  end if;
  if p_payload is not null then
    if p_action is distinct from 'retry' or jsonb_typeof(p_payload) <> 'object'
       or private.pos_uuid(case when v_i.doc_type = 'shift_close' then p_payload -> 'shift_client_uuid' else p_payload -> 'client_uuid' end) is distinct from v_i.client_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'invalid');
    elsif v_i.doc_type <> 'invoice'
       or (p_payload - array['customer_id', 'number', 'lines']) is distinct from (v_i.device_payload - array['customer_id', 'number', 'lines'])
       or jsonb_typeof(p_payload -> 'lines') is distinct from jsonb_typeof(v_i.device_payload -> 'lines')
       or (jsonb_typeof(p_payload -> 'lines') = 'array'
           and exists (select 1
                         from jsonb_array_elements(v_i.device_payload -> 'lines') with ordinality o(e, n)
                         full join jsonb_array_elements(p_payload -> 'lines') with ordinality q(e, n) on q.n = o.n
                        where case when jsonb_typeof(o.e) = 'object' then o.e - array['item_id', 'item_unit_id', 'batch_id'] else o.e end
                              is distinct from case when jsonb_typeof(q.e) = 'object' then q.e - array['item_id', 'item_unit_id', 'batch_id'] else q.e end))
       or (jsonb_typeof(p_payload -> 'lines') is distinct from 'array' and p_payload -> 'lines' is distinct from v_i.device_payload -> 'lines') then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'edit_not_allowed');
    end if;
  end if;
  perform private.pos_fail(v_errors);

  if p_action = 'retry' then
    v_doc := coalesce(p_payload, v_i.payload);
    -- the locks in pos_sync's order (round 1, m5): the credit customer, then the items, then the document's advisory lock
    if v_i.doc_type = 'invoice' then
      perform 1 from public.customers c
       where c.company_id = p_company_id
         and c.id = case when (v_doc ->> 'customer_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (v_doc ->> 'customer_id')::uuid end
         and jsonb_typeof(v_doc -> 'payments') = 'array'
         and exists (select 1 from jsonb_array_elements(v_doc -> 'payments') p where jsonb_typeof(p) = 'object' and p ->> 'method' = 'credit')
       for no key update;
      select array_agg(i.id order by i.id) into v_items from public.items i
       where i.company_id = p_company_id
         and i.id in (select case when jsonb_typeof(l) = 'object' and (l ->> 'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                  then (l ->> 'item_id')::uuid end
                        from jsonb_array_elements(case when jsonb_typeof(v_doc -> 'lines') = 'array' then v_doc -> 'lines' else '[]'::jsonb end) l);
      perform private.lock_items(v_items);
    end if;
    perform pg_advisory_xact_lock(hashtextextended('pos:' || p_company_id::text || ':' || v_i.client_uuid::text, 0));   -- as pos_doc_sync (E2-I1)
    select * into v_t from public.pos_terminals t where t.company_id = p_company_id and t.id = v_i.terminal_id;
    v_upl := v_i.uploader_member_id;                                            -- not null (round 2, r-m3)
    v_r := private.pos_doc_apply(p_company_id, v_t, v_i.doc_type, v_doc, v_i.batch_id, v_upl, v_member);
    v_inv := case when v_i.doc_type = 'invoice' then (v_r ->> 'id')::uuid end;
    update public.sync_issues i
       set status = 'resolved', resolution = 'retry', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, invoice_id = v_inv,
           payload = v_doc, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'retry', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'uploader_member_id', v_upl,
                         'resolver_member_id', v_member, 'review_issue_id', v_r -> 'issue_id', 'review', v_r -> 'warnings', 'reason', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'retry', 'invoice_id', v_inv, 'invoice_number', v_r ->> 'number',
                              'warnings', coalesce(v_r -> 'warnings', '[]'::jsonb))
           || case when v_r ? 'issue_id' then jsonb_build_object('review_issue_id', v_r -> 'issue_id') else '{}'::jsonb end;
  end if;
  -- round 2 (R-3): accepting a review of a discount / credit / price needs the matching approval right at the branch, besides pos.sync.resolve
  if p_action = 'accept' then
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'DISCOUNT\_%'/*T9-B>*/ or w ->> 'code' like 'MIN\_PRICE\_%'/*<T9-B*/) then
      perform private.authorize(p_company_id, 'sales.discount.approve', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'CREDIT\_%') then
      perform private.authorize(p_company_id, 'sales.credit.override', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'PRICE_OVERRIDE_UNAPPROVED') then
      perform private.authorize(p_company_id, 'pos.price.override', v_i.branch_id);
    end if;
    -- N5: a device sale that took the stock below zero in a company that does not allow it is accepted by who may adjust stock at the branch
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'NEGATIVE_STOCK_SOLD') then
      perform private.authorize(p_company_id, 'inventory.adjust', v_i.branch_id);
    end if;
  end if;
  if p_action = 'accept' then
    update public.sync_issues i
       set status = 'resolved', resolution = 'reviewed', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'accept', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                         'warnings', v_i.error_detail -> 'warnings', 'resolver_member_id', v_member, 'note', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'reviewed', 'invoice_id', v_i.invoice_id);
  end if;
  update public.sync_issues i
     set status = 'discarded', resolution = 'discard', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
   where i.company_id = p_company_id and i.id = v_i.id;
  perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
    jsonb_build_object('action', 'discard', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                       'resolver_member_id', v_member, 'reason', v_reason));
  return jsonb_build_object('id', v_i.id, 'status', 'discarded', 'resolution', 'discard');
end $$;
