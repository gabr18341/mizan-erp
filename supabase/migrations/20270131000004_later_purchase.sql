-- T013 file 4 of PR 2: a purchase invoice whose goods are received later: saved, posted, cancelled; its order; and what may not change while its goods are awaited.
-- An IMMEDIATE purchase posts, cancels and is returned exactly as before (scripts/db-purchase-compare.sql): the same moves, costs, entry and answers.
-- Decisions:
--  A. purchase_invoice_save_draft takes receipt_mode ('immediate', 'later') and expected_arrival_date (of a later invoice only). Absent on a new draft: immediate. A page
--     older than the system sends neither: when the stored draft is 'later' its save is refused (lines / stale, «… refresh the page …», as a line's warehouse in
--     20270130000002), for that page would say that the goods came in. It never makes the draft immediate. On a later invoice no batch is written: it is on the receipt note.
--  B. purchase_invoice_post of a later invoice books the debt, the tax and what was paid, and puts the goods (each line's net at the invoice's rate) and the extra costs on
--     1144; no goods move, no average moves, no count or opening is asked. The rest of the entry is bounded: 0.005 a line and 0.005 a dollar line of the entry, and 0.005 x
--     the rate when the supplier himself carries extra costs; above it UNBALANCED_ENTRY. A draft order that it names becomes 'sent'.
--  C. The order's awaited quantity is qty - received - in transit, everywhere. ORDER_QTY_EXCEEDED is judged at the invoice, on received + in transit, never at a receipt.
--  D. purchase_invoice_cancel of a later invoice: only while no receipt note of it stands. Its entry is reversed, and its rows of what is on the way go.
--  E. New refusals that a page older than the system can meet speak the one word it knows for them, lines / stale, and say in `reason` what they are: has_receipts (cancel),
--     later_invoice (a return or a credit note on such an invoice, until the next part of T013), has_invoices (an order whose goods are invoiced is not edited).
--  F. purchase_order_save: the lines of CANCELLED invoices let go of the order's lines, which are written anew.
--  G. While goods are awaited: the item keeps its base unit, batches and weighing; its units keep their fractions; the warehouse and the branch are not stopped (IN_USE, kind
--     purchase_open, with the invoices' numbers). purchase_order_from_shortages counts them as on order.
-- Redefined, same signatures, security, settings and grants; what is added stands between the marks T13-2 (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ public.purchase_invoice_save_draft (latest earlier body: 20270130000002_purchase_line_warehouse.sql)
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
/*T9-C>*/  v_sidate date;       -- the date on the supplier's own invoice (null = not given)/*<T9-C*/
/*T13-1>*/  v_lwh uuid;                   -- the line's own warehouse (null = the invoice's)
  v_whs jsonb := '[]'::jsonb;   -- the lines that have one/*<T13-1*/
/*T13-2>*/  v_mode text := 'immediate';   -- when its goods are received
  v_arrive date;                -- when they are expected (later only)/*<T13-2*/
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
                   'notes', 'lines', 'extra_costs', 'payments'/*T9-C>*/, 'supplier_invoice_date'/*<T9-C*//*T13-2>*/, 'receipt_mode', 'expected_arrival_date'/*<T13-2*/) then   -- M2: due_date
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
/*T9-C>*/    -- the date on the supplier's invoice (decision B): never after today, at most 3,650 days before the invoice date; not sent = as stored
    if p_invoice ? 'supplier_invoice_date' then
      if jsonb_typeof(p_invoice -> 'supplier_invoice_date') = 'string' and (p_invoice ->> 'supplier_invoice_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_sidate := (p_invoice ->> 'supplier_invoice_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'supplier_invoice_date', 'code', 'invalid');
        end;
      elsif jsonb_typeof(p_invoice -> 'supplier_invoice_date') <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_invoice_date', 'code', 'invalid');
      end if;
    elsif v_id is not null then
      v_sidate := v_pre.supplier_invoice_date;
    end if;
    if v_sidate > v_today then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_invoice_date', 'code', 'future');
    elsif v_sidate < coalesce(v_date, v_today) - 3650 then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_invoice_date', 'code', 'too_old', 'max', 3650);
    end if;/*<T9-C*/
/*T13-2>*/    -- when the goods are received. A page that does not know of it must not save over a later invoice: it would say that the goods came in
    if p_invoice ? 'receipt_mode' then
      if jsonb_typeof(p_invoice -> 'receipt_mode') = 'string' and p_invoice ->> 'receipt_mode' in ('immediate', 'later') then
        v_mode := p_invoice ->> 'receipt_mode';
      else
        v_errors := v_errors || jsonb_build_object('field', 'receipt_mode', 'code', 'invalid');
      end if;
    elsif v_id is not null and v_pre.receipt_mode = 'later' then
      v_mode := 'later';
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'stale');
    end if;
    if coalesce(jsonb_typeof(p_invoice -> 'expected_arrival_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_invoice -> 'expected_arrival_date') <> 'string' or (p_invoice ->> 'expected_arrival_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_arrive := (p_invoice ->> 'expected_arrival_date')::date;
        if v_mode <> 'later' then
          v_errors := v_errors || jsonb_build_object('field', 'expected_arrival_date', 'code', 'later_only');
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'expected_arrival_date', 'code', 'invalid');
      end;
    elsif v_id is not null and v_mode = 'later' and not p_invoice ? 'expected_arrival_date' then
      v_arrive := v_pre.expected_arrival_date;
    end if;/*<T13-2*/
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
    if v_due is not null and (/*T9-C>*/ v_sidate is not null or /*<T9-C*/v_date is not null or coalesce(jsonb_typeof(p_invoice -> 'invoice_date'), 'null') = 'null') then
      if v_due < coalesce(/*T9-C>*/v_sidate, /*<T9-C*/v_date, v_today) then
        v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', coalesce(/*T9-C>*/v_sidate, /*<T9-C*/v_date, v_today));
      elsif v_due > coalesce(/*T9-C>*/v_sidate, /*<T9-C*/v_date, v_today) + 3650 then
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
/*T13-1>*/        v_lwh := null;/*<T13-1*/
        v_n0 := jsonb_array_length(v_errors);
        if jsonb_typeof(v_line) <> 'object' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_line) k loop
          if v_k not in ('item_id', 'unit_id', 'qty', 'unit_cost', 'discount', 'tax_id', 'batch_no', 'expiry_date', 'order_line_id', 'note'/*T13-1>*/, 'warehouse_id'/*<T13-1*/) then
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
/*T9-B>*/          elsif not v_item.is_purchasable
                -- the goods of an order sent to this supplier before the item was marked are still received
                and not exists (select 1 from public.purchase_order_lines l join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
                                 where l.company_id = p_company_id and l.id = case when v_line ->> 'order_line_id' ~* c_uuid then (v_line ->> 'order_line_id')::uuid end and l.item_id = v_item.id
                                   and v_supf and o.supplier_id = v_sup.id and o.status in ('sent', 'partly_received') and l.received_qty/*T13-2>*/ + l.in_transit_qty/*<T13-2*/ < l.qty) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_purchasable');
            v_itemf := false;/*<T9-B*/
          end if;
        end if;
/*T13-1>*/        if coalesce(jsonb_typeof(v_line -> 'warehouse_id'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'warehouse_id') <> 'string' or (v_line ->> 'warehouse_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'warehouse_id', 'code', 'invalid');
          else
            v_lwh := (v_line ->> 'warehouse_id')::uuid;
            -- the invoice's own is judged above, once
            if v_lwh is distinct from v_wh.id then v_whs := v_whs || jsonb_build_object('line', v_i, 'warehouse_id', v_lwh); end if;
          end if;
        end if;/*<T13-1*/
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
/*T13-2>*/        if v_mode = 'later' and p_invoice ? 'receipt_mode' and v_itemf and v_item.track_batches and (v_bno is not null or v_exp is not null) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bno is not null then 'batch_no' else 'expiry_date' end, 'code', 'chosen_at_receipt');
        end if;/*<T13-2*/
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
            'tax_amount', v_tamt, 'line_total', v_net + v_tamt, 'batch_no', v_bno, 'expiry_date', v_exp, 'order_line_id', v_ol, 'note', v_lnote/*T13-1>*/, 'warehouse_id', coalesce(v_lwh, v_wh.id)/*<T13-1*/);
        end if;
      end loop;
    end if;

/*T13-1>*/    -- the lines' warehouses, once the invoice's branch is known
    if v_whf and v_whs <> '[]'::jsonb then
      v_errors := v_errors || private.line_warehouse_errors(p_company_id, v_wh.branch_id, v_whs);
    end if;
    -- a page older than the system: it does not know that this draft goes into several warehouses, and its save would undo that
    if v_id is not null and jsonb_typeof(v_lines) = 'array'
       and not exists (select 1 from jsonb_array_elements(v_lines) e where jsonb_typeof(e) = 'object' and e ? 'warehouse_id')
       and exists (select 1 from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_id and l.warehouse_id <> v_pre.warehouse_id) then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'stale');
    end if;/*<T13-1*/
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
                                            exchange_rate, order_id, notes, draft_payments, request_id, request_hash, created_by, updated_by/*T9-C>*/, supplier_invoice_date/*<T9-C*//*T13-2>*/, receipt_mode, expected_arrival_date/*<T13-2*/)
      values (p_company_id, v_wh.branch_id, v_wh.id, v_sup.id, v_sino, v_date, v_due, v_sup.currency, v_rate, v_order.id, v_notes, v_prows, v_req, v_hash,
              v_uid, v_uid/*T9-C>*/, v_sidate/*<T9-C*//*T13-2>*/, v_mode, v_arrive/*<T13-2*/)   -- M2: due_date
      returning * into v_doc;
    else
      update public.purchase_invoices i
         set branch_id = v_wh.branch_id, warehouse_id = v_wh.id, supplier_id = v_sup.id, supplier_invoice_no = v_sino, invoice_date = v_date,
             due_date = v_due,/*T9-C>*/ supplier_invoice_date = v_sidate,/*<T9-C*//*T13-2>*/ receipt_mode = v_mode, expected_arrival_date = v_arrive,/*<T13-2*/   -- M2
             currency = v_sup.currency, exchange_rate = v_rate, order_id = v_order.id, notes = v_notes, draft_payments = v_prows,
             updated_at = now(), updated_by = v_uid
       where i.company_id = p_company_id and i.id = v_id
       returning * into v_doc;
      delete from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_id;
      delete from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_id;
    end if;
    insert into public.purchase_invoice_lines (company_id, invoice_id, line_no, item_id, unit_id, qty, factor, base_qty, unit_cost, discount, tax_id,
                                               tax_rate, tax_inclusive, gross, discount_amount, net, tax_amount, line_total, batch_no, expiry_date,
                                               order_line_id, note/*T13-1>*/, warehouse_id/*<T13-1*/)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'qty')::numeric,
           (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_cost')::numeric, (x ->> 'discount')::numeric, (x ->> 'tax_id')::uuid,
           (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'gross')::numeric, (x ->> 'discount_amount')::numeric,
           (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric, (x ->> 'line_total')::numeric, x ->> 'batch_no', (x ->> 'expiry_date')::date,
           (x ->> 'order_line_id')::uuid, x ->> 'note'/*T13-1>*/, (x ->> 'warehouse_id')::uuid/*<T13-1*/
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
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'created', v_id is null, 'due_date', v_doc.due_date,/*T9-C>*/ 'supplier_invoice_date', v_doc.supplier_invoice_date,/*<T9-C*/ 'lines', jsonb_array_length(v_rows),
                         'extra_costs', jsonb_array_length(v_erows), 'total', v_doc.total, 'currency', v_doc.currency)
      || case when v_id is not null and v_pre.created_by is distinct from v_uid then jsonb_build_object('taken_over_from', v_pre.created_by) else '{}'::jsonb end);
  end if;

  -- M2: the day it falls due as the aging will count it (the replay's too): the stored one, else the invoice date (today without one) + the
  -- supplier's terms; no terms: that date itself (the post stores none, and the aging counts such an invoice due on its date: decision A)
  select coalesce(v_doc.due_date, coalesce(/*T9-C>*/v_doc.supplier_invoice_date, /*<T9-C*/v_doc.invoice_date, (now() at time zone coalesce(co.timezone, 'Africa/Khartoum'))::date)
                                  + coalesce(s.payment_terms_days, 0))
    into v_eff
    from public.companies co, public.suppliers s
   where co.id = p_company_id and s.company_id = p_company_id and s.id = v_doc.supplier_id;
  return jsonb_build_object('id', v_doc.id,/*rq>*/ 'updated_at', v_doc.updated_at,/*<rq*/ 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id,
    'warehouse_id', v_doc.warehouse_id, 'supplier_id', v_doc.supplier_id, 'supplier_invoice_no', v_doc.supplier_invoice_no,
    'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'effective_due_date', v_eff,/*T9-C>*/ 'supplier_invoice_date', v_doc.supplier_invoice_date,/*<T9-C*/ 'currency', v_doc.currency, 'exchange_rate', v_doc.exchange_rate, 'order_id', v_doc.order_id,
    'notes', v_doc.notes, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'extra_costs_total', v_doc.extra_costs_total, 'paid_amount', v_doc.paid_amount, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id,
                       'qty', l.qty, 'factor', l.factor, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'discount', l.discount, 'tax_id', l.tax_id,
                       'gross', l.gross, 'discount_amount', l.discount_amount, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total,
                       'batch_no', l.batch_no, 'expiry_date', l.expiry_date, 'order_line_id', l.order_line_id, 'note', l.note)/*T13-1>*/ || case when l.warehouse_id <> v_doc.warehouse_id then jsonb_build_object('warehouse_id', l.warehouse_id) else '{}'::jsonb end/*<T13-1*/ order by l.line_no), '[]'::jsonb)
                from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'extra_costs', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'description', x.description, 'account_id', x.account_id,
                       'amount', x.amount, 'currency', x.currency, 'paid_by', x.paid_by, 'cash_account_id', x.cash_account_id) order by x.line_no), '[]'::jsonb)
                      from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_doc.id),
    'payments', coalesce(v_doc.draft_payments, '[]'::jsonb))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end/*T13-2>*/
    || case when v_doc.receipt_mode = 'later' then jsonb_build_object('receipt_mode', v_doc.receipt_mode, 'expected_arrival_date', v_doc.expected_arrival_date) else '{}'::jsonb end/*<T13-2*/;
end $mzpi_save$;

-- ================================================================ public.purchase_invoice_post (latest earlier body: 20270130000002_purchase_line_warehouse.sql)
create or replace function public.purchase_invoice_post(p_company_id uuid, p_invoice_id uuid, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpi_post$
declare
  v_uid uuid := auth.uid();
  v_prev public.purchase_invoices%rowtype;
  v_pre public.purchase_invoices%rowtype;
  v_doc public.purchase_invoices%rowtype;
  v_replay boolean := false;
  v_sup public.suppliers%rowtype;
  v_wh public.warehouses%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_mat timestamptz;
  v_items uuid[];
  v_rate numeric;
  v_def numeric;
  v_age int;
  r record;
  v_dup record;
  v_bt public.batches%rowtype;
  v_bid uuid;
  v_vals numeric := 0;
  v_extra numeric := 0;
  v_sup_extra numeric := 0;
  v_sup_extra_cur numeric := 0;
  v_bound numeric := 0;
  v_ucb numeric;
  v_mv jsonb;
  v_w jsonb;
  v_inv numeric := 0;
  v_number text;
  v_desc text;
  v_fx jsonb;
  v_jl jsonb := '[]'::jsonb;
  v_dr numeric := 0;
  v_cr numeric := 0;
  v_ap numeric;
  v_p jsonb;
  v_box public.cash_accounts%rowtype;
  v_entry uuid;
  v_n int := 0;
  v_usd numeric;
  v_due date;   -- M2: the due date the invoice is posted with
/*T13-2>*/  v_later boolean := false;     -- its goods are received later, by receipt notes
  v_tacc uuid;                  -- ... and wait on this account
  v_way numeric := 0;           -- ... at this value/*<T13-2*/
begin
  perform private.authorize(p_company_id, 'purchases.invoice.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');   -- q8: posting a purchase is cost
  if p_request_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  end if;
  if p_invoice_id is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  -- ---------------------------------------------------------------- replay (Review Focus 2): one request id = one posting, serialized per request id
  perform pg_advisory_xact_lock(hashtextextended('purchase_invoice_post:' || p_company_id::text || ':' || p_request_id::text, 0));
  select * into v_prev from public.purchase_invoices i where i.company_id = p_company_id and i.post_request_id = p_request_id;
  if found then
    perform private.authorize(p_company_id, 'purchases.invoice.post', v_prev.branch_id);
    if v_prev.id <> p_invoice_id then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    if v_prev.posted_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    v_replay := true;
    v_doc := v_prev;
  end if;

  if not v_replay then
    select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'purchases.invoice.post', v_pre.branch_id);

    -- ---------------------------------------------------------------- the locks: the invoice row, the supplier, the items (decision E)
    select * into v_doc from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
    if v_doc.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'purchases.invoice.post', v_doc.branch_id);
    end if;
    if v_doc.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
    end if;
/*T13-2>*/    v_later := v_doc.receipt_mode = 'later';
    -- a branch is stopped only when nothing is on its way to it: the stop waits for this post, or is seen below
    perform 1 from public.branches b where v_later and b.company_id = p_company_id and b.id = v_doc.branch_id for key share;/*<T13-2*/
    select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_doc.supplier_id for no key update;
    if not v_sup.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'inactive');
    end if;
    if v_sup.currency <> v_doc.currency then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
    end if;
/*T13-1>*/    -- every warehouse the goods go into, in the order of their ids
    perform 1 from public.warehouses w
     where w.company_id = p_company_id
       and (w.id = v_doc.warehouse_id or w.id in (select l.warehouse_id from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id))
     order by w.id for key share;/*<T13-1*/
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id for key share;
    if v_wh.kind = 'transit' or not v_wh.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end,
                                                 'warehouse_id', v_wh.id);
    end if;
/*T13-1>*/    v_errors := v_errors || private.line_warehouse_errors(p_company_id, v_doc.branch_id,
      (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'warehouse_id', l.warehouse_id) order by l.line_no), '[]'::jsonb)
         from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id and l.warehouse_id <> v_doc.warehouse_id));/*<T13-1*/
    select array_agg(distinct l.item_id) into v_items from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
    perform private.lock_items(v_items);
    -- the orders the lines receive into, in id order (they change received_qty and status below)
    perform 1 from public.purchase_orders o
     where o.company_id = p_company_id
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id)
     order by o.id for update;

    -- ---------------------------------------------------------------- the date (O32, O33)
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    v_date := coalesce(v_doc.invoice_date, v_today);
    if v_date > v_today then
      v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
    else
/*T13-1 was "      v_errors := v_errors || (select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'invoice_date')), '[]'::jsonb)
        from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
               (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                  from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id))) e);"*/      -- each warehouse with its own lines (a count or an opening is of one warehouse); what is wrong with the day itself has no line and is said once
      v_errors := v_errors || (select coalesce(jsonb_agg((q.e - 'field') || jsonb_build_object('field', 'invoice_date') order by (q.e ->> 'line')::int, q.n), '[]'::jsonb)
        from (select x.e, min(x.n) as n
                from (select coalesce(l.warehouse_id, v_doc.warehouse_id) as wh, jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no) as ls
                        from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id group by 1) g
               cross join lateral jsonb_array_elements(/*T13-2 was "private.stock_doc_date_errors(p_company_id, g.wh, v_date, g.ls)"*/private.stock_doc_date_errors(p_company_id, g.wh, v_date, case when v_later then '[]'::jsonb else g.ls end)/*<T13-2*/) with ordinality x(e, n)
               group by x.e) q);/*<T13-1*/
    end if;

    -- M2: an explicit due date is judged again against the posted date (a draft without a date is posted with today's)
    if v_doc.due_date is not null and v_doc.due_date < /*T9-C>*/coalesce(v_doc.supplier_invoice_date, /*<T9-C*/v_date/*T9-C>*/)/*<T9-C*/ then
      v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', /*T9-C>*/coalesce(v_doc.supplier_invoice_date, /*<T9-C*/v_date/*T9-C>*/)/*<T9-C*/);
    end if;

    -- ---------------------------------------------------------------- the lines as they are now
    if not exists (select 1 from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id) then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
    end if;
    for r in select l.*, i.is_active as item_active,/*T9-B>*/
                    i.is_purchasable, i.name_ar as item_name, ol.item_id as ol_item, ol.qty - ol.received_qty/*T13-2>*/ - ol.in_transit_qty/*<T13-2*/ as ol_awaited,
                    -- this line and the ones above it on the same order line, in its unit, rounded as received_qty is
                    sum(round(l.base_qty / ol.factor, 6)) over (partition by l.order_line_id order by l.line_no) as ol_taken,
                    (select u.name_ar from public.units u where u.company_id = p_company_id and u.id = ol.unit_id) as ol_unit,/*<T9-B*/ i.track_batches, t.is_active as tax_active,
                    ol.id as ol_id, o.supplier_id as ol_supplier, o.status as ol_status
               from public.purchase_invoice_lines l
               join public.items i on i.company_id = l.company_id and i.id = l.item_id
               left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
               left join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
               left join public.purchase_orders o on o.company_id = ol.company_id and o.id = ol.order_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
      -- a batch-tracked item names its batch and its expiry date (PRD 05 §8)
      if r.track_batches and /*T13-2>*/not v_later and /*<T13-2*/(r.batch_no is null or r.expiry_date is null) then
        raise exception using errcode = 'P0001', message = 'BATCH_REQUIRED',
          detail = jsonb_build_object('line', r.line_no, 'item_id', r.item_id, 'field', case when r.batch_no is null then 'batch_no' else 'expiry_date' end)::text;
      end if;
      if not r.track_batches and r.batch_no is not null then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'batch_no', 'code', 'not_tracked');
      end if;
      if not r.item_active then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
      end if;
/*T9-B>*/      -- as in the draft: free, or of an order that is not (or no longer) awaited from this supplier
      if not r.is_purchasable and not coalesce(r.ol_item = r.item_id and r.ol_supplier = v_doc.supplier_id and r.ol_status in ('sent', 'partly_received'), false) then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'not_purchasable');
      -- such an item comes in up to what the order line still awaits (0.0001: the thirds and sixths of a carton that received_qty rounds)
      elsif not r.is_purchasable and r.ol_taken > r.ol_awaited + 0.0001 then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'qty', 'code', 'order_awaits', 'item_id', r.item_id, 'item', r.item_name,
                                                   'awaited', trim_scale(greatest(r.ol_awaited, 0)), 'unit', r.ol_unit);
      end if;/*<T9-B*/
      if r.tax_id is not null and not r.tax_active then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'tax_id', 'code', 'inactive');
      end if;
      v_w := private.qty_fraction_check(p_company_id, r.item_id, r.unit_id, r.qty, r.factor);
      if v_w is not null then
        v_errors := v_errors || (jsonb_build_object('line', r.line_no, 'field', 'qty') || v_w);
      end if;
      if r.track_batches and r.batch_no is not null then
        select * into v_bt from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
        if found and v_bt.expiry_date is distinct from r.expiry_date then
          v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'expiry_date', 'code', 'batch_expiry_mismatch', 'existing', v_bt.expiry_date);
        end if;
      end if;
      if r.order_line_id is not null then
        if r.ol_supplier <> v_doc.supplier_id then
          v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'order_line_id', 'code', 'supplier_mismatch');
        elsif r.ol_status in ('closed', 'cancelled') then
          v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'order_line_id', 'code', 'order_closed', 'status', r.ol_status);
        end if;
      end if;
    end loop;
    if v_doc.total <= 0 then
      v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
    end if;

    -- ---------------------------------------------------------------- the supplier's invoice number (P19), under the supplier lock
    if v_doc.supplier_invoice_no is not null then
      select i.id, i.number into v_dup from public.purchase_invoices i
       where i.company_id = p_company_id and i.supplier_id = v_doc.supplier_id and i.status = 'posted' and i.id <> v_doc.id
         and i.supplier_invoice_no is not null and lower(btrim(i.supplier_invoice_no)) = lower(btrim(v_doc.supplier_invoice_no))
       order by i.posted_at, i.id limit 1;
      if found then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_invoice_no', 'code', 'duplicate', 'invoice_id', v_dup.id, 'number', v_dup.number);
      end if;
    end if;

    -- ---------------------------------------------------------------- the boxes as they are now
    for v_p in select e from jsonb_array_elements(coalesce(v_doc.draft_payments, '[]'::jsonb)) e loop
      select * into v_box from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
      if v_box.id is null or not v_box.is_active or v_box.branch_id <> v_doc.branch_id or v_box.currency <> v_doc.currency
         or v_box.kind <> (v_p ->> 'method') then   -- fix round 1: the kind is judged again (a box may change between save and post)
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', (v_p ->> 'line_no')::int, 'code',
                                                   case when v_box.id is null then 'cash_account_not_found' when not v_box.is_active then 'cash_account_inactive'
                                                        when v_box.branch_id <> v_doc.branch_id then 'cash_account_branch'
                                                        when v_box.currency <> v_doc.currency then 'cash_account_currency' else 'cash_account_kind' end);
      end if;
    end loop;
    for r in select x.line_no, b.is_active, b.branch_id from public.purchase_invoice_extra_costs x
               join public.cash_accounts b on b.company_id = x.company_id and b.id = x.cash_account_id
              where x.company_id = p_company_id and x.invoice_id = v_doc.id order by x.line_no loop
      if not r.is_active or r.branch_id <> v_doc.branch_id then
        v_errors := v_errors || jsonb_build_object('field', 'extra_costs', 'line', r.line_no,
                                                   'code', case when not r.is_active then 'cash_account_inactive' else 'cash_account_branch' end);
      end if;
    end loop;
    if v_doc.paid_amount > v_doc.total then
      v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'exceeds_total', 'total', v_doc.total, 'paid', v_doc.paid_amount);
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- ---------------------------------------------------------------- the rate (Review Focus 1): the rate of the invoice date, an override needs the right
    if v_doc.currency = 'SDG' then
      v_rate := 1;
    else
      if v_doc.exchange_rate is not null then
        begin
          v_def := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
        exception when others then
          v_def := null;   -- no rate at all: the override is the rate, and it needs the right
        end;
      else
        v_def := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));   -- none = exchange_rate/missing
      end if;
      if v_doc.exchange_rate is not null and v_doc.exchange_rate is distinct from v_def then
        perform private.authorize(p_company_id, 'purchases.rate.override', v_doc.branch_id);
        v_rate := v_doc.exchange_rate;
      else
        v_rate := v_def;
        v_age := private.rate_age_minutes(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
        if v_age > 1440 then
          v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
        end if;
      end if;
    end if;

    perform private.assert_period_open(p_company_id, v_date);

    -- ---------------------------------------------------------------- the cost (decision F): extra costs allocated by line value in SDG, never x rate
    select coalesce(sum(x.amount), 0), coalesce(sum(x.amount) filter (where x.paid_by = 'supplier'), 0) into v_extra, v_sup_extra
      from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_doc.id;
    select coalesce(sum(l.net * v_rate), 0) into v_vals
      from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
    -- fix round 1: the LARGEST-REMAINDER allocation. Each line with a value takes its share rounded DOWN to the cent; the cents left (fewer than the
    -- number of such lines) go one each to the largest fractional parts (then line order). The allocations add up to the extra costs exactly and none
    -- is negative (the former "last line takes the remainder" could go below zero: 100/100/100/10 with 0.05 gave 0.02 x 3 and -0.01).
    update public.purchase_invoice_lines l set allocated_extra_cost_base = 0 where l.company_id = p_company_id and l.invoice_id = v_doc.id;
    if v_extra > 0 and v_vals > 0 then
      update public.purchase_invoice_lines l
         set allocated_extra_cost_base = z.f + case when z.rn <= round((v_extra - z.sf) * 100) then 0.01 else 0 end
        from (select y.id, y.f, row_number() over (order by y.a - y.f desc, y.line_no) as rn, sum(y.f) over () as sf
                from (select l2.id, l2.line_no, v_extra * l2.net * v_rate / v_vals as a, floor(v_extra * l2.net * v_rate / v_vals * 100) / 100 as f
                        from public.purchase_invoice_lines l2
                       where l2.company_id = p_company_id and l2.invoice_id = v_doc.id and l2.net > 0) y) z
       where l.company_id = p_company_id and l.id = z.id;
    end if;
    -- the unit cost, and the bound of what rounding can leave between the entry's two sides (fix round 1, decision G): per line, the engine's
    -- amount round(base_qty x unit cost, 2) (0.005) and the 6-decimal unit cost (0.0000005 x base_qty), plus, in the invoice currency times the rate,
    -- the rounding of gross (0.005), of the discount (0.005, when there is one) and of the net out of an inclusive tax (0.005, when inclusive)
    v_bound := 0;
    for r in select l.* from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
      v_ucb := private.round_money(r.unit_cost / r.factor * (1 - r.discount)
                                   / case when coalesce(r.tax_inclusive, false) then 1 + r.tax_rate / 100 else 1 end
                                   * v_rate + r.allocated_extra_cost_base / r.base_qty, 6);
      update public.purchase_invoice_lines l set unit_cost_base = v_ucb where l.company_id = p_company_id and l.id = r.id;
      v_bound := v_bound + 0.005 + 0.0000005 * r.base_qty
                 + v_rate * (0.005 + case when r.discount > 0 then 0.005 else 0 end + case when coalesce(r.tax_inclusive, false) then 0.005 else 0 end);
    end loop;

/*T13-2>*/    -- ---------------------------------------------------------------- received later: the goods wait on their account, line by line, and nothing moves
    if v_later then
      v_tacc := private.mapped_account(p_company_id, v_doc.branch_id, 'purchases_in_transit');
      insert into public.purchase_line_receipts (line_id, company_id, invoice_id, branch_id, warehouse_id, item_id, ordered_qty, created_by)
      select l.id, p_company_id, v_doc.id, v_doc.branch_id, coalesce(l.warehouse_id, v_doc.warehouse_id), l.item_id, l.base_qty, v_uid
        from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
      insert into public.purchase_line_costs (line_id, company_id, goods_total, goods_transit, expense_total, expense_transit, created_by)
      select l.id, p_company_id, private.round_money(l.net * v_rate), private.round_money(l.net * v_rate), l.allocated_extra_cost_base, l.allocated_extra_cost_base, v_uid
        from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
      select coalesce(sum(c.goods_transit + c.expense_transit), 0), 0.005 * count(*) into v_way, v_bound
        from public.purchase_line_costs c join public.purchase_invoice_lines l on l.company_id = c.company_id and l.id = c.line_id
       where l.company_id = p_company_id and l.invoice_id = v_doc.id;
      perform private.purchase_receipt_refresh(p_company_id, v_doc.id);
    end if;/*<T13-2*/
    -- ---------------------------------------------------------------- the moves ('purchase_receipt'; the engine returns the amounts the entry posts)
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
    for r in select l.* from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id/*T13-2>*/ and not v_later/*<T13-2*/
              order by l.item_id, l.batch_no nulls first, l.line_no loop
      v_bid := null;
      if r.batch_no is not null then
        -- a new batch number is created now (the item row is locked); the same number keeps its expiry date (checked above)
        insert into public.batches (company_id, item_id, batch_no, expiry_date, created_by, updated_by)
        values (p_company_id, r.item_id, r.batch_no, r.expiry_date, v_uid, v_uid)
        on conflict (company_id, item_id, batch_no) do nothing;
        select b.id into v_bid from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
        update public.purchase_invoice_lines l set batch_id = v_bid where l.company_id = p_company_id and l.id = r.id;
      end if;
      v_mv := /*T13-1 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, v_bid,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, coalesce(r.warehouse_id, v_doc.warehouse_id), r.item_id, v_bid,/*<T13-1*/ r.base_qty, r.unit_cost_base,
                'purchase_receipt', 'purchase_invoice', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_inv := v_inv + (v_mv ->> 'cost_amount')::numeric;
    end loop;

    -- ---------------------------------------------------------------- the orders (decision H): received_qty and status; a quantity above the order warns
    for r in select l.line_no, l.base_qty, ol.id as ol_id, ol.qty as ol_qty, ol.factor as ol_factor, ol.received_qty/*T13-2>*/, ol.in_transit_qty/*<T13-2*/
               from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id/*T13-2>*/ and not v_later/*<T13-2*/ order by l.line_no loop
      update public.purchase_order_lines ol set received_qty = ol.received_qty + round(r.base_qty / r.ol_factor, 6)
       where ol.company_id = p_company_id and ol.id = r.ol_id
       returning ol.received_qty into v_ucb;
/*T13-2 was "      if v_ucb > r.ol_qty then
"*/      if v_ucb + greatest(r.in_transit_qty - 0.000001, 0) > r.ol_qty then
/*<T13-2*/        v_warn := v_warn || jsonb_build_object('code', 'ORDER_QTY_EXCEEDED', 'line', r.line_no,
                    'detail', jsonb_build_object('order_line_id', r.ol_id, 'ordered', r.ol_qty, 'received', v_ucb)/*T13-2>*/ || case when r.in_transit_qty > 0 then jsonb_build_object('in_transit', r.in_transit_qty) else '{}'::jsonb end/*<T13-2*/);
      end if;
    end loop;
    update public.purchase_orders o
       set status = case when not exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                      and ol.received_qty < ol.qty)
                         then 'received' else 'partly_received' end,
           updated_at = now(), updated_by = v_uid
     where o.company_id = p_company_id and o.status in ('draft', 'sent', 'partly_received', 'received')
/*T13-2>*/       and not v_later
/*<T13-2*/       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id);

    -- ---------------------------------------------------------------- the number, then the entry (decision G)
    v_number := private.next_number(p_company_id, v_doc.branch_id, 'purchase_invoice');
    v_desc := 'فاتورة مشتريات ' || v_number || coalesce(' - ' || v_doc.supplier_invoice_no, '');
    v_fx := case when v_doc.currency = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
    v_sup_extra_cur := case when v_doc.currency = 'USD' then private.round_money(v_sup_extra / v_rate) else v_sup_extra end;
    v_ap := v_doc.total - v_doc.paid_amount + v_sup_extra_cur;
/*T13-2>*/    if v_way > 0 then
      v_jl := v_jl || jsonb_build_object('account_id', v_tacc, 'debit', v_way, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
      v_dr := v_dr + v_way;
    end if;/*<T13-2*/
    if v_inv > 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'inventory', 'debit', v_inv, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
      v_dr := v_dr + v_inv;
    end if;
    for r in select t.account_in as acc, sum(l.tax_amount) as amt
               from public.purchase_invoice_lines l left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id and l.tax_amount > 0
              group by t.account_in order by t.account_in nulls last loop
      v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_input') else jsonb_build_object('account_id', r.acc) end
                       || jsonb_build_object('debit', r.amt, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
      v_dr := v_dr + private.round_money(r.amt * v_rate);
    end loop;
    if v_ap > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'ap', 'credit', v_ap, 'branch_id', v_doc.branch_id, 'party_type', 'supplier',
                                          'party_id', v_doc.supplier_id, 'memo', v_desc) || v_fx);
      v_cr := v_cr + private.round_money(v_ap * v_rate);
    end if;
    for v_p in select e from jsonb_array_elements(coalesce(v_doc.draft_payments, '[]'::jsonb)) e order by (e ->> 'line_no')::int loop
      v_jl := v_jl || (jsonb_build_object('account_id', (select x.account_id from public.cash_accounts x where x.company_id = p_company_id
                                                           and x.id = (v_p ->> 'cash_account_id')::uuid),
                                          'credit', (v_p ->> 'amount')::numeric, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
      v_cr := v_cr + private.round_money((v_p ->> 'amount')::numeric * v_rate);
    end loop;
    for r in select b.account_id, sum(x.amount) as amt from public.purchase_invoice_extra_costs x
               join public.cash_accounts b on b.company_id = x.company_id and b.id = x.cash_account_id
              where x.company_id = p_company_id and x.invoice_id = v_doc.id and x.paid_by = 'cash'
              group by b.account_id order by b.account_id loop
      v_jl := v_jl || jsonb_build_object('account_id', r.account_id, 'credit', r.amt, 'currency', 'SDG', 'branch_id', v_doc.branch_id,
                                         'memo', v_desc || ' - مصاريف إضافية');
      v_cr := v_cr + r.amt;
    end loop;
    -- what rounding leaves (the 6-decimal unit cost, the conversions): the rounding key, so the entry always balances exactly; BOUNDED (fix
    -- round 1): the line roundings above, plus 0.005 per line converted from USD (tax, suppliers, payments) and, for a USD invoice with extra
    -- costs on the supplier, 0.005 x rate for their conversion into dollars; rounded up to the cent. More than that is not rounding:
    -- UNBALANCED_ENTRY, nothing is written.
    if v_doc.currency = 'USD' then
      v_bound := v_bound + 0.005 * (select count(*) from jsonb_array_elements(v_jl) e where e ->> 'currency' = 'USD')
                 + case when v_sup_extra > 0 then 0.005 * v_rate else 0 end;
    end if;
    v_bound := ceil(v_bound * 100) / 100;
    if abs(v_dr - v_cr) > v_bound then
      raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY',
        detail = jsonb_build_object('debit', v_dr, 'credit', v_cr, 'difference', v_dr - v_cr, 'bound', v_bound)::text;
    end if;
    if v_dr <> v_cr then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', case when v_dr > v_cr then 'credit' else 'debit' end, abs(v_dr - v_cr),
                                         'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    end if;
    v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'purchase_invoice', v_doc.id, v_desc, v_jl);

    -- ---------------------------------------------------------------- the payment rows and the document
    for v_p in select e from jsonb_array_elements(coalesce(v_doc.draft_payments, '[]'::jsonb)) e order by (e ->> 'line_no')::int loop
      v_n := v_n + 1;
      insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate,
                                            amount_base, reference, created_by)
      values (p_company_id, v_doc.branch_id, 'purchase_invoice', v_doc.id, v_n, v_p ->> 'method', (v_p ->> 'cash_account_id')::uuid, v_doc.currency,
              (v_p ->> 'amount')::numeric, v_rate, private.round_money((v_p ->> 'amount')::numeric * v_rate), v_p ->> 'reference', v_uid);
    end loop;
    -- the credit row = what the supplier is owed for this invoice: balance_due, the suppliers line of the entry (fix round 1: the extra costs put on
    -- the supplier included)
    if v_ap > 0 then
      v_n := v_n + 1;
      insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate,
                                            amount_base, created_by)
      values (p_company_id, v_doc.branch_id, 'purchase_invoice', v_doc.id, v_n, 'credit', null, v_doc.currency, v_ap, v_rate,
              private.round_money(v_ap * v_rate), v_uid);
    end if;
    -- M2: the explicit due date, else the posted date + the supplier's terms of that day; stored, so a later change of the supplier's terms
    -- never moves it. A supplier without terms: null, as sales_invoice_post and as before M2 (decision A: due on its date, ordered by date)
    v_due := coalesce(v_doc.due_date,/*T9-C>*/ v_doc.supplier_invoice_date + v_sup.payment_terms_days,   -- the supplier's own invoice date + his terms; no terms: none stored (decision D)
                     /*<T9-C*/ v_date + v_sup.payment_terms_days);
    update public.purchase_invoices i
       set status = 'posted', number = v_number, invoice_date = v_date, due_date = v_due, exchange_rate = v_rate,
           total_base = private.round_money(i.total * v_rate), supplier_extra_amount = v_sup_extra_cur, balance_due = v_ap, draft_payments = null,
           journal_entry_id = v_entry,/*T13-2>*/ transit_account_id = v_tacc,/*<T13-2*/ post_request_id = p_request_id, posted_at = v_at, posted_by = v_uid, updated_at = now(), updated_by = v_uid
     where i.company_id = p_company_id and i.id = v_doc.id and i.status = 'draft'
     returning * into v_doc;
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
    end if;
/*T13-2>*/    -- the order lines that a later invoice names, this one or another: computed from their invoices
    perform private.order_line_refresh(p_company_id, v_doc.id);
    for r in select min(l.line_no) as line_no, ol.id as ol_id, ol.qty as ol_qty, ol.received_qty, ol.in_transit_qty
               from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
              where v_later and l.company_id = p_company_id and l.invoice_id = v_doc.id and ol.received_qty + ol.in_transit_qty > ol.qty + 0.000001 group by ol.id order by 1 loop
      v_warn := v_warn || jsonb_build_object('code', 'ORDER_QTY_EXCEEDED', 'line', r.line_no,
                  'detail', jsonb_build_object('order_line_id', r.ol_id, 'ordered', r.ol_qty, 'received', r.received_qty, 'in_transit', r.in_transit_qty));
    end loop;/*<T13-2*/
/*T13-1>*/    perform private.receipt_note_issue(p_company_id, v_doc.id, v_date)/*T13-2>*/ where not v_later/*<T13-2*/;      -- its papers, after the entry/*<T13-1*/
    perform private.audit_event(p_company_id, 'purchase_invoice_post', 'purchase_invoices', v_doc.id, v_doc.number,
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'supplier_invoice_no', v_doc.supplier_invoice_no, 'due_date', v_due,/*T9-C>*/ 'supplier_invoice_date', v_doc.supplier_invoice_date,/*<T9-C*/ 'total', v_doc.total,
                         'currency', v_doc.currency, 'exchange_rate', v_rate, 'rate_overridden', v_rate is distinct from coalesce(v_def, 1),
                         'extra_costs_total', v_doc.extra_costs_total, 'balance_due', v_doc.balance_due, 'entry_id', v_entry,
                         'request_id', p_request_id)/*T13-2>*/ || case when v_later then jsonb_build_object('receipt_mode', 'later') else '{}'::jsonb end/*<T13-2*/);
  end if;

  -- ---------------------------------------------------------------- the result (also the replay's): the invoice, its lines and the price suggestions (I)
  select x.rate into v_usd from public.exchange_rates x where x.company_id = p_company_id and x.currency = 'USD' and x.effective_at <= now()
   order by x.effective_at desc, x.created_at desc, x.id desc limit 1;
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id,
    'warehouse_id', v_doc.warehouse_id, 'supplier_id', v_doc.supplier_id, 'supplier_invoice_no', v_doc.supplier_invoice_no,
    'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date,/*T9-C>*/ 'supplier_invoice_date', v_doc.supplier_invoice_date,/*<T9-C*/ 'currency', v_doc.currency, 'exchange_rate', v_doc.exchange_rate,
    'order_id', v_doc.order_id, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', v_doc.total_base, 'extra_costs_total', v_doc.extra_costs_total, 'supplier_extra_amount', v_doc.supplier_extra_amount,
    'paid_amount', v_doc.paid_amount, 'balance_due', v_doc.balance_due, 'entry_id', v_doc.journal_entry_id,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'discount', l.discount, 'net', l.net, 'tax_amount', l.tax_amount,
                       'line_total', l.line_total, 'batch_id', l.batch_id, 'batch_no', l.batch_no, 'expiry_date', l.expiry_date,
                       'order_line_id', l.order_line_id, 'allocated_extra_cost_base', l.allocated_extra_cost_base, 'unit_cost_base', l.unit_cost_base)/*T13-1>*/ || case when l.warehouse_id <> v_doc.warehouse_id then jsonb_build_object('warehouse_id', l.warehouse_id) else '{}'::jsonb end/*<T13-1*/
                       order by l.line_no), '[]'::jsonb)
                from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'extra_costs', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'description', x.description, 'account_id', x.account_id,
                       'amount', x.amount, 'currency', x.currency, 'paid_by', x.paid_by, 'cash_account_id', x.cash_account_id) order by x.line_no), '[]'::jsonb)
                      from public.purchase_invoice_extra_costs x where x.company_id = p_company_id and x.invoice_id = v_doc.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'cash_account_id', x.cash_account_id,
                       'currency', x.currency, 'amount', x.amount, 'rate', x.rate, 'amount_base', x.amount_base) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'purchase_invoice' and x.document_id = v_doc.id),
    'price_suggestions', (
      select coalesce(jsonb_agg(jsonb_build_object('item_id', s.item_id, 'unit_id', s.unit_id, 'old_cost', s.old_cost, 'new_cost', s.new_cost,
                                                   'current_price', s.price, 'price_currency', s.price_currency,
                                                   'margin_pct', case when s.price_sdg > 0 then round((s.price_sdg - s.new_cost) * 100 / s.price_sdg, 2) end)
                                order by s.first_line), '[]'::jsonb)
        from (select g.item_id, g.unit_id, g.first_line, it.price_currency,
                     round(coalesce(k.avg_cost_before, 0) * iu.factor, 4) as old_cost, round(ic.avg_cost_base * iu.factor, 4) as new_cost,
                     ip.price, ip.price * case when it.price_currency = 'USD' then v_usd else 1 end as price_sdg
                from (select l.item_id, l.unit_id, min(l.line_no) as first_line from public.purchase_invoice_lines l
                       where l.company_id = p_company_id and l.invoice_id = v_doc.id group by l.item_id, l.unit_id) g
                join public.items it on it.company_id = p_company_id and it.id = g.item_id
                join public.item_units iu on iu.company_id = p_company_id and iu.item_id = g.item_id and iu.unit_id = g.unit_id
                join public.item_costs ic on ic.company_id = p_company_id and ic.item_id = g.item_id
                left join lateral (select c.avg_cost_before from public.stock_moves m join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
                                    where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id
                                      and m.move_type = 'purchase_receipt' and m.item_id = g.item_id
                                    order by m.created_at, m.id limit 1) k on true
                left join lateral (select p.price from public.item_prices p join public.price_lists pl on pl.company_id = p.company_id and pl.id = p.price_list_id
                                    where p.company_id = p_company_id and p.item_unit_id = iu.id and pl.is_default limit 1) ip on true
               where v_doc.status <> 'draft'/*T13-2>*/ and v_doc.receipt_mode <> 'later'/*<T13-2*/) s
       where s.old_cost is distinct from s.new_cost),
    'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end/*T13-2>*/
    || case when v_doc.receipt_mode = 'later' then jsonb_build_object('receipt_mode', v_doc.receipt_mode, 'expected_arrival_date', v_doc.expected_arrival_date,
         'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_doc.id)) else '{}'::jsonb end/*<T13-2*/;
end $mzpi_post$;

-- ================================================================ public.purchase_invoice_cancel (latest earlier body: 20270130000002_purchase_line_warehouse.sql)
create or replace function public.purchase_invoice_cancel(p_company_id uuid, p_invoice_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpi_cancel$
declare
  v_uid uuid := auth.uid();
  v_perm text;
  v_pre public.purchase_invoices%rowtype;
  v_doc public.purchase_invoices%rowtype;
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_items uuid[];
  v_ret boolean := false;
  r record;
  v_rev uuid;
  v_was text;
/*T13-2>*/  v_grn jsonb;   -- the receipt notes of a later invoice that stand/*<T13-2*/
begin
  v_perm := case when not private.has_permission(p_company_id, 'purchases.invoice.post') and private.has_permission(p_company_id, 'purchases.order.create')
                 then 'purchases.order.create' else 'purchases.invoice.post' end;
  perform private.authorize(p_company_id, v_perm);
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_invoice_id is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, case when v_pre.status = 'draft' then v_perm else 'purchases.invoice.post' end, v_pre.branch_id);
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'too_long', 'max', 400)))::text;
  end if;

  -- T5-6 fix round 1 (I1): the supplier row BEFORE the invoice row, the order of supplier_payment_post (supplier -> the invoices it settles),
  -- so a cancel and a payment allocating to the invoice cannot deadlock. A posted invoice's supplier never changes (a draft's may: the lock
  -- below, on the locked row's supplier, stays as before and is a no-op when it is the same row)
  perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
  select * into v_doc from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id or v_doc.status is distinct from v_pre.status then
    perform private.authorize(p_company_id, case when v_doc.status = 'draft' then v_perm else 'purchases.invoice.post' end, v_doc.branch_id);
  end if;
  if v_doc.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_was := v_doc.status;

  if v_doc.status = 'draft' then
    -- a draft: the creator, or a member who holds purchases.invoice.post at its branch (DRAFT_NOT_OWN); no reason needed
    if v_doc.created_by is distinct from v_uid
       and not (private.has_permission(p_company_id, 'purchases.invoice.post') and private.can_access_branch(p_company_id, v_doc.branch_id)) then
      raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
    end if;
  else
    if v_reason is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
    end if;
    perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_doc.supplier_id for no key update;
    select array_agg(distinct m.item_id) into v_items from public.stock_moves m
     where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id;
    perform private.lock_items(v_items);
    perform 1 from public.purchase_orders o
     where o.company_id = p_company_id
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id)
     order by o.id for update;
    -- 1. returns. final fix wave A4: a static query (purchase_returns exists since 20270120000005; the to_regclass + execute of 000004
    -- was for the time before it)
    select exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_doc.id) into v_ret;
    if v_ret then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
    end if;
    -- 2. settlements (a posted voucher allocated to it)
    if exists (select 1 from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
                where va.company_id = p_company_id and va.document_type = 'purchase_invoice' and va.document_id = v_doc.id and v.status = 'posted') then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements')::text;
    end if;
/*T13-2>*/    -- 2b. received later: its goods come in and go back by their notes, and those go first
    select jsonb_agg(n.number order by n.number) into v_grn from public.receipt_notes n
     where v_doc.receipt_mode = 'later' and n.company_id = p_company_id and n.invoice_id = v_doc.id and n.kind = 'later' and n.status = 'posted';
    if v_grn is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_receipts', 'numbers', v_grn)))::text;
    end if;/*<T13-2*/
    -- 3. consumed (Review Focus 3): the goods are gone when the warehouse (batch) holds less than the invoice received there, or the company less
    --    than it received of the item; refused whatever allow_negative_stock says (read under the item locks)
    for r in select l.line_no, x.item_id, x.batch_id, x.q, x.bal
               /*T13-1 was "from (select m.item_id, m.batch_id, sum(m.qty) as q,"*/from (select m.warehouse_id, m.item_id, m.batch_id, sum(m.qty) as q,/*<T13-1*/ min(m.source_line_id::text)::uuid as line_id,
                            coalesce((select sb.qty from public.stock_balances sb /*T13-1 was "where sb.company_id = p_company_id and sb.warehouse_id = v_doc.warehouse_id
                                        and sb.item_id = m.item_id"*/where sb.company_id = p_company_id and sb.warehouse_id = m.warehouse_id
                                        and sb.item_id = m.item_id/*<T13-1*/ and sb.batch_id is not distinct from m.batch_id), 0) as bal
                       from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
/*T13-1 was "                      group by m.item_id, m.batch_id) x
"*/                      group by m.warehouse_id, m.item_id, m.batch_id) x
/*<T13-1*/               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.bal < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_strip_nulls(jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'batch_id', r.batch_id,
                                                        'received', trim_scale(r.q), 'available', trim_scale(greatest(r.bal, 0))))::text;
      end if;
    end loop;
    for r in select l.line_no, x.item_id, x.q,
                    coalesce((select sum(sb.qty) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
                               where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit'), 0)/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = x.item_id)/*<T12*/ as cq
               from (select m.item_id, sum(m.qty) as q, min(m.source_line_id::text)::uuid as line_id from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
                      group by m.item_id) x
               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.cq < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'received', trim_scale(r.q),
                                      'available', trim_scale(greatest(r.cq, 0)))::text;
      end if;
    end loop;
/*T12>*/    --    and the goods of this warehouse that customers have bought and not taken yet are not there to go back
    for r in select min(l.line_no) as line_no, x.item_id, sum(x.qty) as q, /*T13-1 was "private.stock_available(p_company_id, v_doc.warehouse_id, x.item_id) as av"*/private.stock_available(p_company_id, x.warehouse_id, x.item_id) as av/*<T13-1*/
               from public.stock_moves x join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.source_line_id
              where x.company_id = p_company_id and x.source_type = 'purchase_invoice' and x.source_id = v_doc.id and x.move_type = 'purchase_receipt'
                and exists (select 1 from public.stock_reserved sr /*T13-1 was "where sr.warehouse_id = v_doc.warehouse_id and sr.item_id = x.item_id and sr.qty > 0)
              group by x.item_id order by 1 loop"*/where sr.warehouse_id = x.warehouse_id and sr.item_id = x.item_id and sr.qty > 0)
              group by x.warehouse_id, x.item_id order by 1 loop/*<T13-1*/
      if r.av < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'received', trim_scale(r.q), 'available', trim_scale(greatest(r.av, 0)))::text;
      end if;
    end loop;/*<T12*/
    -- 4. the period of today
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    perform private.assert_period_open(p_company_id, v_today);

    -- the goods back to the supplier, move for move, at EXACTLY the cost they came in at (decision J)
    /*T13-1 was "for r in select m.item_id, m.batch_id, m.source_line_id, m.qty, k.cost_amount"*/for r in select m.warehouse_id, m.item_id, m.batch_id, m.source_line_id, m.qty, k.cost_amount/*<T13-1*/
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      -- the receipt's own amount: the invoice entry is reversed below; when the item's value cannot carry it, the engine itself posts and records
      -- the shortfall (its cost difference on this move, decision J)
      perform /*T13-1 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.qty,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, r.warehouse_id, r.item_id, r.batch_id, - r.qty,/*<T13-1*/ null,
                'purchase_return', 'purchase_invoice', v_doc.id, r.source_line_id, v_at, r.cost_amount);
    end loop;
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);
/*T13-1>*/    -- its papers with it (an invoice posted before there were any has none)
    update public.receipt_notes n
       set status = 'reversed', reversed_at = v_at, reversed_by = v_uid, reverse_date = v_today, reverse_reason = v_reason, updated_at = now()
     where n.company_id = p_company_id and n.invoice_id = v_doc.id and n.kind = 'immediate' and n.status = 'posted';/*<T13-1*/

    -- the orders take back what this invoice received (decision H)
    update public.purchase_order_lines ol
       set received_qty = greatest(ol.received_qty - x.q, 0)
      from (select l.order_line_id, sum(round(l.base_qty / pl.factor, 6)) as q
              from public.purchase_invoice_lines l join public.purchase_order_lines pl on pl.company_id = l.company_id and pl.id = l.order_line_id
             where l.company_id = p_company_id and l.invoice_id = v_doc.id/*T13-2>*/ and v_doc.receipt_mode <> 'later'/*<T13-2*/ group by l.order_line_id) x
     where ol.company_id = p_company_id and ol.id = x.order_line_id;
    update public.purchase_orders o
       set status = case when not exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                       and ol.received_qty < ol.qty) then 'received'
                         when exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                  and ol.received_qty > 0) then 'partly_received'
                         else 'sent' end,
           updated_at = now(), updated_by = v_uid
     where o.company_id = p_company_id and o.status in ('partly_received', 'received')
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id);
  end if;

  update public.purchase_invoices i
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = v_at, cancelled_by = v_uid, reversal_entry_id = v_rev, draft_payments = null,
         updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = v_doc.status
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'cancelled')::text;
  end if;
/*T13-2>*/  if v_was = 'posted' then
    -- nothing of it is awaited any more; and the order lines that a later invoice names, computed again
    delete from public.purchase_line_costs c using public.purchase_line_receipts x
     where x.company_id = p_company_id and x.invoice_id = v_doc.id and c.company_id = x.company_id and c.line_id = x.line_id;
    delete from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_doc.id;
    delete from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_doc.id;
    perform private.order_line_refresh(p_company_id, v_doc.id);
  end if;/*<T13-2*/
  perform private.audit_event(p_company_id, 'purchase_invoice_cancel', 'purchase_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was', v_was, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzpi_cancel$;

-- ================================================================ public.purchase_return_post (latest earlier body: 20270130000002_purchase_line_warehouse.sql)
create or replace function public.purchase_return_post(p_company_id uuid, p_return jsonb, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpr_post$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  c_inv_keys constant text[] := array['original_line_id', 'qty', 'batch_id', 'note'];
  c_free_keys constant text[] := array['item_id', 'unit_id', 'qty', 'unit_cost', 'tax_id', 'batch_id', 'note'];
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_kind text;
  v_hash text;
  v_replay boolean := false;
  v_prev public.purchase_returns%rowtype;
  v_ret public.purchase_returns%rowtype;
  v_has_inv boolean;
  v_inv_id uuid;
  v_pre public.purchase_invoices%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_sup public.suppliers%rowtype;
  v_sup_id uuid;
  v_wh public.warehouses%rowtype;
  v_wh_id uuid;
/*T13-1>*/  v_whs uuid[];                -- the warehouses the lines of this return went into/*<T13-1*/
  v_branch uuid;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_mat timestamptz;
  v_rate numeric;
  v_ref text;
  v_notes text;
  v_lines jsonb;
  v_line jsonb;
  v_i int;
  v_ol record;
  v_item public.items%rowtype;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_cost numeric;
  v_disc numeric;
  v_tax public.taxes%rowtype;
  v_batch uuid;
  v_seen uuid[] := '{}';
  v_prior record;
  v_gross numeric;
  v_damt numeric;
  v_net numeric;
  v_tamt numeric;
  v_rows jsonb := '[]'::jsonb;
  v_items uuid[] := '{}';
  v_sub numeric := 0;
  v_dt numeric := 0;
  v_tt numeric := 0;
  v_total numeric := 0;
  v_amount numeric;
  v_left numeric;
  v_w jsonb;
  v_mv jsonb;
  v_bal numeric;
  v_inv_amt numeric := 0;
  v_cogs numeric := 0;
  v_alloc jsonb;
  v_nbase numeric;
  r record;
  v_q numeric;
  v_ic public.item_costs%rowtype;
  v_part numeric;
  v_id uuid := gen_random_uuid();
  v_number text;
  v_desc text;
  v_fx jsonb;
  v_jl jsonb := '[]'::jsonb;
  v_taxb numeric := 0;
  v_entry uuid;
  v_cn numeric;
  v_ct numeric;
  v_un numeric;
  v_ut numeric;
  v_rn numeric;
  v_rt numeric;
  v_on numeric;
  v_ot numeric;
  v_dtot numeric;
  v_dtax numeric;
  v_pi record;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');   -- q8: a purchase return is cost

  -- ---------------------------------------------------------------- shape (nothing is read yet)
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if p_return is null or jsonb_typeof(p_return) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors || jsonb_build_object('field', 'return', 'code', 'invalid'))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_return) k order by k collate "C" loop
    if v_k <> all (array['kind', 'invoice_id', 'supplier_id', 'warehouse_id', 'branch_id', 'return_date', 'supplier_ref', 'notes', 'lines',
                         'amount', 'tax_id']) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  v_kind := coalesce(nullif(p_return ->> 'kind', ''), 'goods');
  if v_kind not in ('goods', 'price_credit') then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
  end if;
  foreach v_k in array array['invoice_id', 'supplier_id', 'warehouse_id', 'branch_id', 'tax_id'] loop
    if coalesce(jsonb_typeof(p_return -> v_k), 'null') <> 'null'
       and (jsonb_typeof(p_return -> v_k) <> 'string' or (p_return ->> v_k) !~* c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  v_has_inv := coalesce(jsonb_typeof(p_return -> 'invoice_id'), 'null') <> 'null';
  if coalesce(jsonb_typeof(p_return -> 'return_date'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_return -> 'return_date') <> 'string' or (p_return ->> 'return_date') !~ '^\d{4}-\d{2}-\d{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_return ->> 'return_date')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'invalid');
    end;
  end if;
  v_ref := nullif(btrim(coalesce(p_return ->> 'supplier_ref', '')), '');
  if v_ref is not null and char_length(v_ref) > 60 then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_ref', 'code', 'too_long', 'max', 60);
  end if;
  v_notes := nullif(btrim(coalesce(p_return ->> 'notes', '')), '');
  if v_notes is not null and char_length(v_notes) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'too_long', 'max', 400);
  end if;
  if v_kind = 'goods' then
    foreach v_k in array array['amount', 'tax_id', 'branch_id'] loop
      if p_return ? v_k then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_allowed');
      end if;
    end loop;
    v_lines := p_return -> 'lines';
    if v_lines is null or jsonb_typeof(v_lines) <> 'array' or jsonb_array_length(v_lines) = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
      v_lines := '[]'::jsonb;
    elsif jsonb_array_length(v_lines) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
      v_lines := '[]'::jsonb;
    end if;
    -- the line shapes (the database checks come after the locks)
    v_i := 0;
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'lines', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k order by k collate "C" loop
        if v_k <> all (case when v_has_inv then c_inv_keys else c_free_keys end) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k,
                                                     'code', case when v_k = any (c_inv_keys || c_free_keys) then 'not_allowed' else 'unknown' end);
        end if;
      end loop;
      foreach v_k in array case when v_has_inv then array['original_line_id', 'batch_id'] else array['item_id', 'unit_id', 'tax_id', 'batch_id'] end loop
        if coalesce(jsonb_typeof(v_line -> v_k), 'null') <> 'null' and (jsonb_typeof(v_line -> v_k) <> 'string' or (v_line ->> v_k) !~* c_uuid) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'invalid');
        end if;
      end loop;
      if coalesce(jsonb_typeof(v_line -> case when v_has_inv then 'original_line_id' else 'item_id' end), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_has_inv then 'original_line_id' else 'item_id' end, 'code', 'required');
      end if;
      if jsonb_typeof(v_line -> 'qty') is distinct from 'number' or (v_line ->> 'qty')::numeric <= 0
         or (v_line ->> 'qty')::numeric <> round((v_line ->> 'qty')::numeric, 6) or (v_line ->> 'qty')::numeric >= 100000000000 then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      if not v_has_inv and (jsonb_typeof(v_line -> 'unit_cost') is distinct from 'number' or (v_line ->> 'unit_cost')::numeric < 0
                            or (v_line ->> 'unit_cost')::numeric <> round((v_line ->> 'unit_cost')::numeric, 4)
                            or (v_line ->> 'unit_cost')::numeric >= 1000000000000) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_cost', 'code', 'invalid');
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null'
         and (jsonb_typeof(v_line -> 'note') <> 'string' or char_length(v_line ->> 'note') > 400) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
      end if;
    end loop;
  else
    foreach v_k in array array['lines', 'warehouse_id'] loop
      if p_return ? v_k then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_allowed');
      end if;
    end loop;
    if jsonb_typeof(p_return -> 'amount') is distinct from 'number' or (p_return ->> 'amount')::numeric <= 0
       or (p_return ->> 'amount')::numeric <> round((p_return ->> 'amount')::numeric, 2) or (p_return ->> 'amount')::numeric >= 1000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_return ->> 'amount')::numeric;
    end if;
    if not v_has_inv and coalesce(jsonb_typeof(p_return -> 'branch_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    end if;
  end if;
  if not v_has_inv and coalesce(jsonb_typeof(p_return -> 'supplier_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
  end if;
  if v_kind = 'goods' and not v_has_inv and coalesce(jsonb_typeof(p_return -> 'warehouse_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the document's branch (pre-read), then the replay (Review Focus 2)
  if v_has_inv then
    v_inv_id := (p_return ->> 'invoice_id')::uuid;
    select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_inv_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_branch := v_pre.branch_id;
  elsif v_kind = 'goods' then
    select w.branch_id into v_branch from public.warehouses w where w.company_id = p_company_id and w.id = (p_return ->> 'warehouse_id')::uuid;
  else
    select b.id into v_branch from public.branches b where b.company_id = p_company_id and b.id = (p_return ->> 'branch_id')::uuid;
  end if;
  if v_branch is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', case when v_kind = 'goods' then 'warehouse_id' else 'branch_id' end,
                                                                                 'code', 'not_found')))::text;
  end if;
  perform private.authorize(p_company_id, 'purchases.return.post', v_branch);

  v_hash := md5(p_return::text);
  perform pg_advisory_xact_lock(hashtextextended('purchase_return_post:' || p_company_id::text || ':' || p_request_id::text, 0));
  select * into v_prev from public.purchase_returns x where x.company_id = p_company_id and x.request_id = p_request_id;
  if found then
    perform private.authorize(p_company_id, 'purchases.return.post', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_ret := v_prev;
  end if;

  if not v_replay then
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    v_date := coalesce(v_date, v_today);

    -- -------------------------------------------------------------- the locks (decision I): the invoice, the supplier, the warehouse
    if v_has_inv then
      select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_inv_id for update;
      if v_inv.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'purchases.return.post', v_inv.branch_id);
      end if;
      if v_inv.status <> 'posted' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)))::text;
      end if;
/*T13-2>*/      -- a purchase received later: its returns and credit notes come with the next part of T013
      if v_inv.receipt_mode = 'later' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'later_invoice')))::text;
      end if;/*<T13-2*/
      v_branch := v_inv.branch_id;
      if coalesce(jsonb_typeof(p_return -> 'supplier_id'), 'null') <> 'null' and (p_return ->> 'supplier_id')::uuid <> v_inv.supplier_id then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'mismatch');
      end if;
      v_sup_id := v_inv.supplier_id;
    else
      v_sup_id := (p_return ->> 'supplier_id')::uuid;
    end if;
    select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_sup_id for key share;
    if not found then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'supplier_id', 'code', 'not_found')))::text;
    end if;
    if v_kind = 'goods' then
/*T13-1 was "      v_wh_id := coalesce((p_return ->> 'warehouse_id')::uuid, v_inv.warehouse_id);
"*/      v_wh_id := (p_return ->> 'warehouse_id')::uuid;
      if v_wh_id is null then
        -- not sent (so there is an invoice): where the goods of these lines went in
        select array_agg(distinct coalesce(l.warehouse_id, v_inv.warehouse_id)) into v_whs from public.purchase_invoice_lines l
         where l.company_id = p_company_id and l.invoice_id = v_inv.id and l.id in (select (e ->> 'original_line_id')::uuid from jsonb_array_elements(v_lines) e);
        if cardinality(v_whs) > 1 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', v_errors || jsonb_build_object('field', 'lines', 'code', 'stale'))::text;
        end if;
        v_wh_id := coalesce(v_whs[1], v_inv.warehouse_id);
      end if;
/*<T13-1*/      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_wh_id for key share;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
      elsif v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
      elsif v_wh.branch_id <> v_branch then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'branch_mismatch');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the rate (decision D) and the date (decision H)
    if v_has_inv then
      v_rate := v_inv.exchange_rate;
    elsif v_sup.currency = 'SDG' then
      v_rate := 1;
    elsif v_date <= v_today then
      v_rate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));   -- none = exchange_rate/missing
    end if;
    if v_date > v_today then
      v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'future');
    elsif v_has_inv and v_date < v_inv.invoice_date then
      v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
    end if;

    -- -------------------------------------------------------------- the goods lines (decisions C, D)
    if v_kind = 'goods' then
      v_i := 0;
      for v_line in select e from jsonb_array_elements(v_lines) e loop
        v_i := v_i + 1;
        v_qty := (v_line ->> 'qty')::numeric;
        v_tax := null;
        if v_has_inv then
          select l.*, i.track_batches into v_ol from public.purchase_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
           where l.company_id = p_company_id and l.invoice_id = v_inv.id and l.id = (v_line ->> 'original_line_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'not_found');
            continue;
          end if;
          if v_ol.id = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'duplicate');
            continue;
          end if;
          v_seen := v_seen || v_ol.id;
          if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' and (v_line ->> 'batch_id')::uuid is distinct from v_ol.batch_id then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_original');
          end if;
          v_w := private.qty_fraction_check(p_company_id, v_ol.item_id, v_ol.unit_id, v_qty, v_ol.factor);
          if v_w is not null then
            v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_w);
            continue;
          end if;
          v_base := round(v_qty * v_ol.factor, 6);
          -- what earlier returns of this line took (decision C)
          select coalesce(sum(rl.base_qty), 0) as q
            into v_prior
            from public.purchase_return_lines rl where rl.company_id = p_company_id and rl.original_line_id = v_ol.id;
          if v_prior.q + v_base > v_ol.base_qty then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_invoiced',
                                                       'received', trim_scale(v_ol.qty), 'returned', trim_scale(round(v_prior.q / v_ol.factor, 6)),
                                                       'returnable', trim_scale(greatest(round((v_ol.base_qty - v_prior.q) / v_ol.factor, 6), 0)));
            continue;
          end if;
          -- CHANGED (review I2): the ORIGINAL-price share of these units = the cumulative share after them - the cumulative share before them
          -- (not - what earlier returns took: an earlier return may have taken less, the price credits netted into it, decision D2)
          v_gross := private.round_money(v_ol.gross * (v_prior.q + v_base) / v_ol.base_qty) - private.round_money(v_ol.gross * v_prior.q / v_ol.base_qty);
          v_damt := private.round_money(v_ol.discount_amount * (v_prior.q + v_base) / v_ol.base_qty)
                    - private.round_money(v_ol.discount_amount * v_prior.q / v_ol.base_qty);
          v_net := private.round_money(v_ol.net * (v_prior.q + v_base) / v_ol.base_qty) - private.round_money(v_ol.net * v_prior.q / v_ol.base_qty);
          v_tamt := private.round_money(v_ol.tax_amount * (v_prior.q + v_base) / v_ol.base_qty) - private.round_money(v_ol.tax_amount * v_prior.q / v_ol.base_qty);
          v_rows := v_rows || jsonb_build_object('id', gen_random_uuid(), 'line_no', v_i, 'original_line_id', v_ol.id, 'item_id', v_ol.item_id,
            'unit_id', v_ol.unit_id, 'qty', v_qty, 'factor', v_ol.factor, 'base_qty', v_base, 'unit_cost', v_ol.unit_cost, 'discount', v_ol.discount,
            'tax_id', v_ol.tax_id, 'tax_rate', v_ol.tax_rate, 'tax_inclusive', v_ol.tax_inclusive, 'gross', v_gross, 'discount_amount', v_damt,
            'net', v_net, 'tax_amount', v_tamt, 'batch_id', v_ol.batch_id, 'track', v_ol.track_batches, 'note', v_line ->> 'note');
          v_items := v_items || v_ol.item_id;
        else
          select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
            continue;
          elsif v_item.kind <> 'stock' then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
            continue;
          end if;
          v_unit := coalesce((v_line ->> 'unit_id')::uuid, v_item.base_unit_id);
          select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
            continue;
          end if;
          v_batch := (v_line ->> 'batch_id')::uuid;
          if v_item.track_batches and v_batch is null then
            raise exception using errcode = 'P0001', message = 'BATCH_REQUIRED',
              detail = jsonb_build_object('line', v_i, 'item_id', v_item.id, 'field', 'batch_id')::text;
          elsif not v_item.track_batches and v_batch is not null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
          elsif v_batch is not null and not exists (select 1 from public.batches b where b.company_id = p_company_id and b.item_id = v_item.id and b.id = v_batch) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
          if coalesce(jsonb_typeof(v_line -> 'tax_id'), 'null') <> 'null' then
            select * into v_tax from public.taxes t where t.company_id = p_company_id and t.id = (v_line ->> 'tax_id')::uuid;
            if not found then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_found');
              continue;
            elsif not v_tax.is_active then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'inactive');
              continue;
            end if;
          end if;
          v_w := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
          if v_w is not null then
            v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_w);
            continue;
          end if;
          v_base := round(v_qty * v_factor, 6);
          v_cost := (v_line ->> 'unit_cost')::numeric;
          v_gross := private.round_money(v_qty * v_cost);
          v_damt := 0;
          v_net := v_gross;
          v_tamt := 0;
          if v_tax.id is not null then
            select t.net, t.tax into v_net, v_tamt from private.compute_tax(v_gross, v_tax.rate, v_tax.is_inclusive) t;
          end if;
          v_rows := v_rows || jsonb_build_object('id', gen_random_uuid(), 'line_no', v_i, 'original_line_id', null, 'item_id', v_item.id,
            'unit_id', v_unit, 'qty', v_qty, 'factor', v_factor, 'base_qty', v_base, 'unit_cost', v_cost, 'discount', 0,
            'tax_id', v_tax.id, 'tax_rate', v_tax.rate, 'tax_inclusive', case when v_tax.id is not null then v_tax.is_inclusive end,
            'gross', v_gross, 'discount_amount', v_damt, 'net', v_net, 'tax_amount', v_tamt, 'batch_id', v_batch, 'track', v_item.track_batches,
            'note', v_line ->> 'note');
          v_items := v_items || v_item.id;
        end if;
        v_sub := v_sub + v_gross;
        v_dt := v_dt + v_damt;
        v_tt := v_tt + v_tamt;
        v_total := v_total + v_net + v_tamt;
      end loop;
      -- CHANGED (review I2, decision D2): the price credits of the invoice not yet netted into earlier returns are netted into this one
      if v_has_inv and jsonb_array_length(v_errors) = 0 then
        select coalesce(sum(x.subtotal), 0), coalesce(sum(x.tax_total), 0) into v_cn, v_ct
          from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id and x.kind = 'price_credit';
        if v_cn + v_ct > 0 then
          -- the original-price value of what was returned before (op), the value of the invoice (lv), and what earlier returns took (g)
          select coalesce(sum(private.round_money(l.net * coalesce(q.q, 0) / l.base_qty)), 0) as op_n,
                 coalesce(sum(private.round_money(l.tax_amount * coalesce(q.q, 0) / l.base_qty)), 0) as op_t,
                 coalesce(sum(l.net), 0) as lv_n, coalesce(sum(l.tax_amount), 0) as lv_t,
                 coalesce(sum(q.n), 0) as g_n, coalesce(sum(q.t), 0) as g_t
            into v_pi
            from public.purchase_invoice_lines l
            left join (select rl.original_line_id, sum(rl.base_qty) as q, sum(rl.net) as n, sum(rl.tax_amount) as t
                         from public.purchase_return_lines rl where rl.company_id = p_company_id group by rl.original_line_id) q
              on q.original_line_id = l.id
           where l.company_id = p_company_id and l.invoice_id = v_inv.id;
          -- not yet netted: u = credits - (original value returned before - what those returns took); r = the original value still held
          v_un := v_cn + v_ct - ((v_pi.op_n - v_pi.g_n) + (v_pi.op_t - v_pi.g_t));             -- total
          v_ut := least(greatest(v_ct - (v_pi.op_t - v_pi.g_t), 0), greatest(v_un, 0));          -- of which tax
          v_un := greatest(v_un, 0);
          v_rn := (v_pi.lv_n - v_pi.op_n) + (v_pi.lv_t - v_pi.op_t);                                  -- total held
          v_rt := v_pi.lv_t - v_pi.op_t;                                                            -- tax held
          v_on := v_total;                                                                         -- this return at the original price
          v_ot := v_tt;
          -- pro rata of what this return takes of what is held; the return that empties the invoice takes all that is left
          v_dtot := case when v_on >= v_rn then v_un when v_rn > 0 then private.round_money(v_un * v_on / v_rn) else 0 end;
          v_dtot := least(greatest(v_dtot, 0), v_on);
          v_dtax := case when v_rt <= 0 then 0 when v_ot >= v_rt then v_ut else private.round_money(v_ut * v_ot / v_rt) end;
          v_dtax := least(greatest(v_dtax, greatest(v_dtot - (v_on - v_ot), 0)), v_ot, v_dtot);
          -- over the lines by their net / tax, largest remainder to the cent (the Task 4 rule); gross follows (net, + tax when inclusive)
          v_rows := (select jsonb_agg(z.y || jsonb_build_object('net', (z.y ->> 'net')::numeric - z.dn, 'tax_amount', (z.y ->> 'tax_amount')::numeric - z.dt,
                                                           'gross', greatest((z.y ->> 'gross')::numeric - z.dn
                                                                             - case when coalesce((z.y ->> 'tax_inclusive')::boolean, false) then z.dt else 0 end, 0))
                                      order by z.ln)
                       from (select a.y, a.ln, a.fn + case when a.rn_n <= round((v_dtot - v_dtax - a.sfn) * 100) then 0.01 else 0 end as dn,
                                    a.ft + case when a.rn_t <= round((v_dtax - a.sft) * 100) then 0.01 else 0 end as dt
                               from (select b.*, row_number() over (order by b.en - b.fn desc, b.ln) as rn_n, sum(b.fn) over () as sfn,
                                            row_number() over (order by b.et - b.ft desc, b.ln) as rn_t, sum(b.ft) over () as sft
                                       from (select c.*, floor(c.en * 100) / 100 as fn, floor(c.et * 100) / 100 as ft
                                               from (select e.y, (e.y ->> 'line_no')::int as ln,
                                                            case when v_on - v_ot > 0 then (v_dtot - v_dtax) * (e.y ->> 'net')::numeric / (v_on - v_ot) else 0 end as en,
                                                            case when v_ot > 0 then v_dtax * (e.y ->> 'tax_amount')::numeric / v_ot else 0 end as et
                                                       from jsonb_array_elements(v_rows) e(y)) c) b) a) z);
          select coalesce(sum((y ->> 'gross')::numeric), 0), coalesce(sum((y ->> 'tax_amount')::numeric), 0),
                 coalesce(sum((y ->> 'net')::numeric + (y ->> 'tax_amount')::numeric), 0)
            into v_sub, v_tt, v_total from jsonb_array_elements(v_rows) y;
        end if;
      end if;
      if v_date <= v_today then
        v_errors := v_errors || (select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'return_date')), '[]'::jsonb)
          from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_wh.id, v_date,
                 (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'line_no')::int, 'item_id', x ->> 'item_id') order by (x ->> 'line_no')::int), '[]'::jsonb)
                    from jsonb_array_elements(v_rows) x))) e);
      end if;
    else
      -- -------------------------------------------------------------- the credit note's amount (decision A): the tax rule of its tax
      if coalesce(jsonb_typeof(p_return -> 'tax_id'), 'null') <> 'null' then
        select * into v_tax from public.taxes t where t.company_id = p_company_id and t.id = (p_return ->> 'tax_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        elsif not v_tax.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'inactive');
        end if;
      end if;
      v_net := v_amount;
      v_tamt := 0;
      if v_tax.id is not null and v_tax.is_active then
        select t.net, t.tax into v_net, v_tamt from private.compute_tax(v_amount, v_tax.rate, v_tax.is_inclusive) t;
      end if;
      v_sub := v_net;
      v_tt := v_tamt;
      v_total := v_net + v_tamt;
      if v_has_inv then
        select coalesce(array_agg(distinct l.item_id), '{}') into v_items from public.purchase_invoice_lines l
         where l.company_id = p_company_id and l.invoice_id = v_inv.id;
      end if;
    end if;
    if jsonb_array_length(v_errors) = 0 and v_total <= 0 then
      v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
    end if;
    -- the returns and credit notes of an invoice never exceed it (decision D)
    if v_has_inv and jsonb_array_length(v_errors) = 0 then
      select v_inv.total - coalesce(sum(x.total), 0) into v_left from public.purchase_returns x
       where x.company_id = p_company_id and x.original_invoice_id = v_inv.id;
      if v_total > v_left then
        v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'exceeds_invoice', 'max', greatest(v_left, 0));
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    perform private.lock_items(v_items);
    perform private.assert_period_open(p_company_id, v_date);

    -- -------------------------------------------------------------- the stock (decision E): at the current average, batch rule, O37
    if v_kind = 'goods' then
      v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
      for r in select x from jsonb_array_elements(v_rows) x
                order by (x ->> 'item_id'), (x ->> 'batch_id') nulls first, (x ->> 'line_no')::int loop
        if (r.x ->> 'track')::boolean then
          -- Review Focus 3: never more than the batch holds in this warehouse, whatever allow_negative_stock says
          select sb.qty into v_bal from public.stock_balances sb
           where sb.company_id = p_company_id and sb.warehouse_id = v_wh.id and sb.item_id = (r.x ->> 'item_id')::uuid
             and sb.batch_id = (r.x ->> 'batch_id')::uuid;
          v_bal := coalesce(v_bal, 0);
          if v_bal < (r.x ->> 'base_qty')::numeric then
            raise exception using errcode = 'P0001', message = 'INSUFFICIENT_BATCH_QTY',
              detail = jsonb_build_object('line', (r.x ->> 'line_no')::int, 'item_id', r.x ->> 'item_id', 'batch_id', r.x ->> 'batch_id',
                                          'warehouse_id', v_wh.id, 'available', trim_scale(greatest(v_bal, 0)),
                                          'requested', trim_scale((r.x ->> 'base_qty')::numeric))::text;
          end if;
        end if;
        v_mv := private.apply_stock_move(p_company_id, v_branch, v_wh.id, (r.x ->> 'item_id')::uuid, (r.x ->> 'batch_id')::uuid,
                  - (r.x ->> 'base_qty')::numeric, null, 'purchase_return', 'purchase_return', v_id, (r.x ->> 'id')::uuid, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', (r.x ->> 'line_no')::int, 'detail', v_w -> 'detail');
        end loop;
        v_cost := - (v_mv ->> 'cost_amount')::numeric;
        v_inv_amt := v_inv_amt + v_cost;
        v_rows := (select jsonb_agg(case when y ->> 'id' = r.x ->> 'id'
                                         then y || jsonb_build_object('cost_amount', v_cost,
                                                                      'unit_cost_base', round(v_cost / (r.x ->> 'base_qty')::numeric, 6))
                                         else y end order by (y ->> 'line_no')::int)
                     from jsonb_array_elements(v_rows) y);
      end loop;
    elsif v_has_inv then
      -- -------------------------------------------------------------- the credit note lowers the cost of the goods still held (decision G)
      v_nbase := private.round_money(v_net * v_rate);
      v_alloc := '[]'::jsonb;
      for r in
        with g as (select l.item_id, sum(l.net) as v, sum(l.base_qty) as rq,
                          coalesce((select sum(rl.base_qty) from public.purchase_return_lines rl
                                     join public.purchase_invoice_lines l2 on l2.company_id = rl.company_id and l2.id = rl.original_line_id
                                    where rl.company_id = p_company_id and l2.invoice_id = v_inv.id and l2.item_id = l.item_id), 0) as rt
                     from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_inv.id
                    group by l.item_id having sum(l.net) > 0),
             a as (select g.*, v_nbase * g.v / sum(g.v) over () as ex, floor(v_nbase * g.v / sum(g.v) over () * 100) / 100 as f from g),
             b as (select a.*, row_number() over (order by a.ex - a.f desc, a.item_id) as rn, sum(a.f) over () as sf from a)
        select b.item_id, b.f + case when b.rn <= round((v_nbase - b.sf) * 100) then 0.01 else 0 end as share, b.rq - b.rt as kept
          from b order by b.item_id
      loop
        v_part := 0;
        select coalesce(sum(sb.qty), 0) into v_q from public.stock_balances sb
          join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
         where sb.company_id = p_company_id and sb.item_id = r.item_id and w.kind <> 'transit';
/*T12>*/        v_q := v_q - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = r.item_id);      -- sold and not delivered: no part of the value/*<T12*/
        select * into v_ic from public.item_costs ic where ic.company_id = p_company_id and ic.item_id = r.item_id for update;
        if found and r.kept > 0 and v_q > 0 and v_ic.stock_value_base > 0 and r.share > 0 then
          v_part := least(private.round_money(r.share * least(v_q, r.kept) / r.kept), v_ic.stock_value_base);
          update public.item_costs ic
             set stock_value_base = ic.stock_value_base - v_part,
                 avg_cost_base = greatest(round((ic.stock_value_base - v_part) / v_q, 10), 0),
                 updated_at = now()
           where ic.company_id = p_company_id and ic.item_id = r.item_id;
        end if;
        v_inv_amt := v_inv_amt + v_part;
        v_alloc := v_alloc || jsonb_build_object('item_id', r.item_id, 'share', r.share, 'inventory', v_part, 'cogs', r.share - v_part);
      end loop;
    end if;

    -- -------------------------------------------------------------- the number, then the entry (decision F)
    insert into public.document_sequences (company_id, branch_id, doc_type, prefix)
    values (p_company_id, v_branch, 'purchase_return', 'PRT')
    on conflict (company_id, branch_id, doc_type) do nothing;
    v_number := private.next_number(p_company_id, v_branch, 'purchase_return');
    v_desc := case when v_kind = 'goods' then 'مرتجع مشتريات ' else 'إشعار دائن من مورد ' end || v_number
              || coalesce(' - ' || v_inv.number, '') || coalesce(' - ' || v_ref, '');
    v_fx := case when v_sup.currency = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
    v_jl := v_jl || (jsonb_build_object('account_key', 'ap', 'debit', v_total, 'branch_id', v_branch, 'party_type', 'supplier',
                                        'party_id', v_sup.id, 'memo', v_desc) || v_fx);
    if v_inv_amt > 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'inventory', 'credit', v_inv_amt, 'currency', 'SDG', 'branch_id', v_branch, 'memo', v_desc);
    end if;
    for r in select x.acc, sum(x.amt) as amt
               from (select t.account_in as acc, (y ->> 'tax_amount')::numeric as amt
                       from jsonb_array_elements(v_rows) y left join public.taxes t on t.company_id = p_company_id and t.id = (y ->> 'tax_id')::uuid
                     union all
                     select v_tax.account_in, v_tamt where v_kind = 'price_credit') x
              where x.amt > 0 group by x.acc order by x.acc nulls last loop
      v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_input') else jsonb_build_object('account_id', r.acc) end
                       || jsonb_build_object('credit', r.amt, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
      v_taxb := v_taxb + private.round_money(r.amt * v_rate);
    end loop;
    -- the price difference (and what conversion rounding leaves): cost of sales, 5111
    v_cogs := private.round_money(v_total * v_rate) - v_inv_amt - v_taxb;
    if v_cogs <> 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'cogs', case when v_cogs > 0 then 'credit' else 'debit' end, abs(v_cogs),
                                         'currency', 'SDG', 'branch_id', v_branch, 'memo', v_desc);
    end if;
    v_entry := private.post_journal(p_company_id, v_branch, v_date, 'purchase_return', v_id, v_desc, v_jl);

    -- -------------------------------------------------------------- the rows
    insert into public.purchase_returns (id, company_id, branch_id, warehouse_id, supplier_id, original_invoice_id, kind, number, return_date, currency,
                                         exchange_rate, supplier_ref, tax_id, subtotal, discount_total, tax_total, total, total_base, inventory_amount,
                                         cogs_amount, cost_allocation, notes, request_id, request_hash, journal_entry_id, created_by)
    values (v_id, p_company_id, v_branch, v_wh.id, v_sup.id, v_inv.id, v_kind, v_number, v_date, v_sup.currency,
            v_rate, v_ref, case when v_kind = 'price_credit' then v_tax.id end, v_sub, v_dt, v_tt, v_total, private.round_money(v_total * v_rate),
            v_inv_amt, v_cogs, v_alloc, v_notes, p_request_id, v_hash, v_entry, v_uid)
    returning * into v_ret;
    insert into public.purchase_return_lines (id, company_id, return_id, line_no, original_line_id, item_id, unit_id, qty, factor, base_qty, unit_cost,
                                              discount, tax_id, tax_rate, tax_inclusive, gross, discount_amount, net, tax_amount, line_total, batch_id,
                                              cost_amount, unit_cost_base, note)
    select (x ->> 'id')::uuid, p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'original_line_id')::uuid, (x ->> 'item_id')::uuid,
           (x ->> 'unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_cost')::numeric,
           (x ->> 'discount')::numeric, (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'gross')::numeric,
           (x ->> 'discount_amount')::numeric, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
           (x ->> 'net')::numeric + (x ->> 'tax_amount')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'cost_amount')::numeric,
           (x ->> 'unit_cost_base')::numeric, nullif(btrim(x ->> 'note'), '')
      from jsonb_array_elements(v_rows) x;
    -- the credit row = the suppliers line of the entry
    insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate,
                                          amount_base, created_by)
    values (p_company_id, v_branch, 'purchase_return', v_id, 1, 'credit', null, v_sup.currency, v_total, v_rate,
            private.round_money(v_total * v_rate), v_uid);
    perform private.audit_event(p_company_id, 'purchase_return_post', 'purchase_returns', v_id, v_number,
      jsonb_build_object('kind', v_kind, 'supplier_id', v_sup.id, 'original_invoice_id', v_inv.id, 'total', v_total, 'currency', v_sup.currency,
                         'exchange_rate', v_rate, 'entry_id', v_entry, 'request_id', p_request_id));
  end if;

  -- ---------------------------------------------------------------- the result (also the replay's; decision K)
  return jsonb_build_object('id', v_ret.id, 'number', v_ret.number, 'kind', v_ret.kind, 'status', v_ret.status, 'branch_id', v_ret.branch_id,
    'warehouse_id', v_ret.warehouse_id, 'supplier_id', v_ret.supplier_id, 'original_invoice_id', v_ret.original_invoice_id,
    'return_date', v_ret.return_date, 'currency', v_ret.currency, 'exchange_rate', v_ret.exchange_rate, 'supplier_ref', v_ret.supplier_ref,
    'subtotal', v_ret.subtotal, 'discount_total', v_ret.discount_total, 'tax_total', v_ret.tax_total, 'total', v_ret.total,
    'total_base', v_ret.total_base, 'inventory_amount', v_ret.inventory_amount, 'cogs_amount', v_ret.cogs_amount,
    'entry_id', v_ret.journal_entry_id, 'cost_allocation', v_ret.cost_allocation,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'original_line_id', l.original_line_id,
                       'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'net', l.net,
                       'tax_amount', l.tax_amount, 'line_total', l.line_total, 'batch_id', l.batch_id, 'cost_amount', l.cost_amount,
                       'unit_cost_base', l.unit_cost_base) order by l.line_no), '[]'::jsonb)
                from public.purchase_return_lines l where l.company_id = p_company_id and l.return_id = v_ret.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'currency', x.currency, 'amount', x.amount,
                       'rate', x.rate, 'amount_base', x.amount_base) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'purchase_return' and x.document_id = v_ret.id),
    'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzpr_post$;

-- ================================================================ public.purchase_order_save (latest earlier body: 20270123000016_purchase_item_rules.sql)
create or replace function public.purchase_order_save(p_company_id uuid, p_order jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpo_save$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_has_lines boolean;
  v_lines jsonb;
  v_pre public.purchase_orders%rowtype;
  v_prev public.purchase_orders%rowtype;
  v_doc public.purchase_orders%rowtype;
  v_hash text;
  v_replay boolean := false;
  v_tz text;
  v_status text;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_sup public.suppliers%rowtype;
  v_supf boolean := false;
  v_od date;
  v_ed date;
  v_ed_given boolean;
  v_notes text;
  v_line jsonb;
  v_i int := 0;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_cost numeric;
  v_lnote text;
  v_txt text;
  v_fx jsonb;
  v_rows jsonb := '[]'::jsonb;
/*T13-2>*/  v_docs jsonb;   -- the invoices that name the order's lines/*<T13-2*/
begin
  perform private.authorize(p_company_id, 'purchases.order.create');
  perform private.authorize(p_company_id, 'inventory.cost.view');   -- q8: an order carries expected costs
  if p_order is null or jsonb_typeof(p_order) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'order', 'code', 'invalid')))::text;
  end if;
  v_has_lines := p_order ? 'lines';
  for v_k in select k from jsonb_object_keys(p_order) k loop
    if v_k not in ('id', 'request_id', 'warehouse_id', 'supplier_id', 'order_date', 'expected_date', 'notes', 'status', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif not v_has_lines and v_k not in ('id', 'request_id', 'expected_date', 'notes', 'status') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'needs_lines');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_order -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_order -> 'request_id') = 'string' and (p_order ->> 'request_id') ~* c_uuid then
      v_req := (p_order ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_order -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_order -> 'id') = 'string' and (p_order ->> 'id') ~* c_uuid then
      v_id := (p_order ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  if v_has_lines then
    v_lines := p_order -> 'lines';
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

  -- an existing order: the caller covers its branch (a missing order or one of another company = NOT_FOUND)
  if v_id is not null then
    select * into v_pre from public.purchase_orders o where o.company_id = p_company_id and o.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'purchases.order.create', v_pre.branch_id);
  end if;
  -- request_id replay (a new order only)
  v_hash := md5((p_order - 'request_id' - 'id')::text);
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('purchase_order_save:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.purchase_orders o where o.company_id = p_company_id and o.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'purchases.order.create', v_prev.branch_id);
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
    if v_id is not null and v_pre.status not in ('draft', 'sent') then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;
/*T13-2>*/    -- its lines are written anew below: not while an invoice names one of them, posted (its goods are on the way) or saved. A cancelled one lets go of them
    if v_id is not null and v_has_lines then
      perform 1 from public.purchase_order_lines l where l.company_id = p_company_id and l.order_id = v_id order by l.id for update;
      select jsonb_build_object('numbers', jsonb_agg(d.doc order by d.doc), 'draft', bool_and(d.draft)) into v_docs
        from (select distinct coalesce(i.number, 'DRAFT-' || left(i.id::text, 8)) as doc, i.status = 'draft' as draft
                from public.purchase_order_lines ol
                join public.purchase_invoice_lines l on l.company_id = ol.company_id and l.order_line_id = ol.id
                join public.purchase_invoices i on i.company_id = l.company_id and i.id = l.invoice_id
               where ol.company_id = p_company_id and ol.order_id = v_id and i.status <> 'cancelled') d;
      if v_docs ->> 'draft' is not null then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_invoices') || v_docs))::text;
      end if;
    end if;/*<T13-2*/
    -- status (draft | sent; the others belong to the invoice and to purchase_order_close)
    if coalesce(jsonb_typeof(p_order -> 'status'), 'null') <> 'null' then
      if jsonb_typeof(p_order -> 'status') = 'string' and (p_order ->> 'status') in ('draft', 'sent') then
        v_status := p_order ->> 'status';
      else
        v_errors := v_errors || jsonb_build_object('field', 'status', 'code', 'invalid');
      end if;
    end if;
    -- warehouse (its branch is the order's branch)
    if v_has_lines then
      if coalesce(jsonb_typeof(p_order -> 'warehouse_id'), 'null') <> 'null' then
        if jsonb_typeof(p_order -> 'warehouse_id') <> 'string' or (p_order ->> 'warehouse_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
        else
          select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_order ->> 'warehouse_id')::uuid for key share;
          v_whf := found;
          if not v_whf then
            v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
          end if;
        end if;
      elsif v_id is not null then
        select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_pre.warehouse_id for key share;
        v_whf := found;
      else
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
      end if;
      if v_whf then
        if v_wh.kind <> 'normal' then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
          v_whf := false;
        else
          perform private.authorize(p_company_id, 'purchases.order.create', v_wh.branch_id);
          if not v_wh.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
          end if;
        end if;
      end if;
      -- supplier (active: an inactive supplier takes no new order, Task 3 decision C)
      if coalesce(jsonb_typeof(p_order -> 'supplier_id'), 'null') <> 'null' then
        if jsonb_typeof(p_order -> 'supplier_id') <> 'string' or (p_order ->> 'supplier_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
        else
          select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = (p_order ->> 'supplier_id')::uuid for key share;
          v_supf := found;
          if not v_supf then
            v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'not_found');
          end if;
        end if;
      elsif v_id is not null and not (p_order ? 'supplier_id') then
        select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for key share;
        v_supf := found;
      else
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
      end if;
      if v_supf and not v_sup.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'inactive');
      end if;
      -- order date
      if coalesce(jsonb_typeof(p_order -> 'order_date'), 'null') <> 'null' then
        if jsonb_typeof(p_order -> 'order_date') = 'string' and (p_order ->> 'order_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          begin
            v_od := (p_order ->> 'order_date')::date;
          exception when others then
            v_errors := v_errors || jsonb_build_object('field', 'order_date', 'code', 'invalid');
          end;
        else
          v_errors := v_errors || jsonb_build_object('field', 'order_date', 'code', 'invalid');
        end if;
      end if;
    end if;
    v_ed_given := p_order ? 'expected_date';
    if coalesce(jsonb_typeof(p_order -> 'expected_date'), 'null') <> 'null' then
      if jsonb_typeof(p_order -> 'expected_date') = 'string' and (p_order ->> 'expected_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_ed := (p_order ->> 'expected_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'expected_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'expected_date', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_order -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_order -> 'notes') = 'string' and char_length(btrim(p_order ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_order ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;

/*T9-B>*/    -- an order that is sent as it was saved: its items are judged as they are now
    if not v_has_lines and v_status = 'sent' and v_pre.status = 'draft' then
      v_errors := v_errors || (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'field', 'item_id', 'code', 'not_purchasable') order by l.line_no), '[]'::jsonb)
                                 from public.purchase_order_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
                                where l.company_id = p_company_id and l.order_id = v_id and not i.is_purchasable);
    end if;/*<T9-B*/
    -- the lines (stock items, one of the item's units, R54)
    if v_has_lines then
      for v_line in select e from jsonb_array_elements(v_lines) e loop
        v_i := v_i + 1;
        v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_cost := null; v_lnote := null;
        if jsonb_typeof(v_line) <> 'object' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_line) k loop
          if v_k not in ('item_id', 'unit_id', 'qty', 'unit_cost', 'note') then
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
/*T9-B>*/          elsif not v_item.is_purchasable then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_purchasable');
            v_itemf := false;/*<T9-B*/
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
        if coalesce(jsonb_typeof(v_line -> 'unit_cost'), 'null') <> 'null' then
          v_txt := case when jsonb_typeof(v_line -> 'unit_cost') in ('number', 'string') then v_line ->> 'unit_cost' end;
          if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,4})?$' then
            v_cost := v_txt::numeric;
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_cost', 'code', 'invalid');
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
            v_lnote := nullif(btrim(v_line ->> 'note'), '');
          else
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
          end if;
        end if;
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'unit_id', v_unit, 'qty', v_qty, 'factor', v_factor,
                                               'base_qty', v_base, 'unit_cost', v_cost, 'note', v_lnote);
      end loop;
    end if;
    if jsonb_array_length(v_errors) = 0
       and coalesce(v_ed, case when not v_ed_given then v_pre.expected_date end, '9999-12-31'::date)
           < coalesce(v_od, v_pre.order_date, (now() at time zone v_tz)::date) then
      v_errors := v_errors || jsonb_build_object('field', 'expected_date', 'code', 'before_order_date');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    if v_id is null then
      insert into public.purchase_orders (company_id, branch_id, warehouse_id, number, supplier_id, currency, order_date, expected_date, status,
                                          source, notes, client_request_id, request_hash, created_by, updated_by)
      values (p_company_id, v_wh.branch_id, v_wh.id, private.next_number(p_company_id, v_wh.branch_id, 'po'), v_sup.id, v_sup.currency,
              coalesce(v_od, (now() at time zone v_tz)::date), v_ed, coalesce(v_status, 'draft'), 'manual', v_notes, v_req, v_hash, v_uid, v_uid)
      returning * into v_doc;
    elsif v_has_lines then
      update public.purchase_orders o
         set branch_id = v_wh.branch_id, warehouse_id = v_wh.id, supplier_id = v_sup.id, currency = v_sup.currency,
             order_date = coalesce(v_od, o.order_date), expected_date = case when v_ed_given then v_ed else o.expected_date end,
             status = coalesce(v_status, o.status), notes = case when p_order ? 'notes' then v_notes else o.notes end,
             updated_at = now(), updated_by = v_uid
       where o.company_id = p_company_id and o.id = v_id
       returning * into v_doc;
/*T13-2>*/      update public.purchase_invoice_lines l set order_line_id = null
        from public.purchase_order_lines ol where ol.company_id = p_company_id and ol.order_id = v_id and l.company_id = ol.company_id and l.order_line_id = ol.id;/*<T13-2*/
      delete from public.purchase_order_lines l where l.company_id = p_company_id and l.order_id = v_id;
    else
      update public.purchase_orders o
         set expected_date = case when v_ed_given then v_ed else o.expected_date end, status = coalesce(v_status, o.status),
             notes = case when p_order ? 'notes' then v_notes else o.notes end, updated_at = now(), updated_by = v_uid
       where o.company_id = p_company_id and o.id = v_id
       returning * into v_doc;
    end if;
    if v_has_lines then
      insert into public.purchase_order_lines (company_id, order_id, line_no, item_id, unit_id, qty, factor, base_qty, unit_cost, note)
      select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'qty')::numeric,
             (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_cost')::numeric, x ->> 'note'
        from jsonb_array_elements(v_rows) x;
    end if;
    perform private.audit_event(p_company_id, 'purchase_order_save', 'purchase_orders', v_doc.id, v_doc.number,
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'status', v_doc.status, 'source', v_doc.source, 'created', v_id is null,
                         'lines', (select count(*) from public.purchase_order_lines l where l.company_id = p_company_id and l.order_id = v_doc.id)));
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'source', v_doc.source, 'branch_id', v_doc.branch_id,
    'warehouse_id', v_doc.warehouse_id, 'supplier_id', v_doc.supplier_id, 'currency', v_doc.currency, 'order_date', v_doc.order_date,
    'expected_date', v_doc.expected_date, 'notes', v_doc.notes, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id,
                       'qty', l.qty, 'factor', l.factor, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'received_qty', l.received_qty,
                       'note', l.note) order by l.line_no), '[]'::jsonb)
                from public.purchase_order_lines l where l.company_id = p_company_id and l.order_id = v_doc.id))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzpo_save$;

-- ================================================================ public.purchase_order_from_shortages (latest earlier body: 20270126000005_delivery_reports.sql)
create or replace function public.purchase_order_from_shortages(p_company_id uuid, p_warehouse_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpo_short$
declare
  v_uid uuid := auth.uid();
  v_wh public.warehouses%rowtype;
  v_tz text;
  v_today date;
  v_short jsonb;
/*T9-B>*/  v_np jsonb;   -- the short items that are not bought/*<T9-B*/
  v_s record;
  v_doc public.purchase_orders%rowtype;
  v_orders jsonb := '[]'::jsonb;
  v_n int;
begin
  perform private.authorize(p_company_id, 'purchases.order.create');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_warehouse_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'required')))::text;
  end if;
  select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = p_warehouse_id for key share;
  if not found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'not_found')))::text;
  end if;
  if v_wh.kind <> 'normal' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'transit')))::text;
  end if;
  perform private.authorize(p_company_id, 'purchases.order.create', v_wh.branch_id);
  if not v_wh.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive')))::text;
  end if;
  -- one call at a time per warehouse: a second tap waits, then sees the drafts of the first as `on_order`
  perform pg_advisory_xact_lock(hashtextextended('purchase_order_from_shortages:' || p_company_id::text || ':' || p_warehouse_id::text, 0));
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
  v_today := (now() at time zone v_tz)::date;

  -- the short items: minimum (the warehouse's, else the item's), balance, quantity rounded up by R54, the last supplier, on order
  with mins as (
    select i.id as item_id, i.code, i.base_unit_id, i.is_weighed,/*T9-B>*/ i.is_purchasable, i.purchase_unit_id, i.reorder_qty, i.preferred_supplier_id,/*<T9-B*/
           coalesce(nullif(s.min_stock, 0), nullif(i.min_stock, 0)) as mn
      from public.items i
      left join public.item_warehouse_settings s on s.company_id = i.company_id and s.item_id = i.id and s.warehouse_id = p_warehouse_id
     where i.company_id = p_company_id and i.is_active and i.kind = 'stock'
       and (coalesce(s.min_stock, 0) > 0 or coalesce(i.min_stock, 0) > 0)),
  bal as (
    select m.*, coalesce((select sum(b.qty) from public.stock_balances b
                           /*T12 was "where b.company_id = p_company_id and b.warehouse_id = p_warehouse_id and b.item_id = m.item_id), 0) as q"*/where b.company_id = p_company_id and b.warehouse_id = p_warehouse_id and b.item_id = m.item_id), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = m.item_id and sr.warehouse_id = p_warehouse_id) as q/*<T12*/
      from mins m),
  short as (
    select b.*, /*T9-B was "b.mn * 2 - b.q as raw_qty"*/coalesce(b.reorder_qty, b.mn * 2 - b.q) as raw_qty/*<T9-B*/,
           exists (select 1 from public.purchase_order_lines l
                     join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
                    where l.company_id = p_company_id and l.item_id = b.item_id and o.warehouse_id = p_warehouse_id
                      and o.status in ('draft', 'sent', 'partly_received')
/*T13-2 was "                      and l.received_qty < l.qty) as on_order,"*/                      and l.received_qty < l.qty)
           -- or bought, with or without an order, and not received yet
           or exists (select 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.warehouse_id = p_warehouse_id and x.item_id = b.item_id and x.open_qty > 0) as on_order,/*<T13-2*/                         -- T5-4: a fully received line is no longer on order
           -- T5-4: the last supplier of the item = the latest of its purchase order lines (not cancelled) and its POSTED purchase invoice lines
           (select z.supplier_id from (
              select o.supplier_id, o.order_date as d, o.created_at as t, o.id
                from public.purchase_order_lines l
                join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
               where l.company_id = p_company_id and l.item_id = b.item_id and o.status <> 'cancelled'
              union all
              select pi.supplier_id, pi.invoice_date, pi.posted_at, pi.id
                from public.purchase_invoice_lines l
                join public.purchase_invoices pi on pi.company_id = l.company_id and pi.id = l.invoice_id
               where l.company_id = p_company_id and l.item_id = b.item_id and pi.status = 'posted') z
             order by z.d desc, z.t desc, z.id desc limit 1) as last_supplier
      from bal b
     where b.q < b.mn),
  sized as (
    select sh.*, u.allows_fractions,
           case when sh.is_weighed then ceil(sh.raw_qty * 1000) / 1000
                when coalesce(u.allows_fractions, false) then sh.raw_qty
                else ceil(sh.raw_qty) end as qty,
           sup.is_active as sup_active/*T9-B>*/, pre.is_active as pre_active, pu.factor as pu_factor/*<T9-B*/
      from short sh
      join public.units u on u.company_id = p_company_id and u.id = sh.base_unit_id
      left join public.suppliers sup on sup.company_id = p_company_id and sup.id = sh.last_supplier/*T9-B>*/
      left join public.suppliers pre on pre.company_id = p_company_id and pre.id = sh.preferred_supplier_id
      left join public.item_units pu on pu.company_id = p_company_id and pu.item_id = sh.item_id and pu.unit_id = sh.purchase_unit_id/*<T9-B*/)
  select coalesce(jsonb_agg(jsonb_build_object('item_id', z.item_id, 'code', z.code, /*T9-B was "'unit_id', z.base_unit_id, 'qty', z.qty,"*/'unit_id', coalesce(z.purchase_unit_id, z.base_unit_id), 'np', not z.is_purchasable,
                                               'qty', case when z.purchase_unit_id is null then z.qty else ceil(z.qty / z.pu_factor) end, 'factor', coalesce(z.pu_factor, 1),/*<T9-B*/
                                               'supplier_id', /*T9-B was "case when z.sup_active then z.last_supplier end"*/case when z.pre_active then z.preferred_supplier_id when z.sup_active then z.last_supplier end/*<T9-B*/, 'on_order', z.on_order)
                            order by z.code collate "C", z.item_id), '[]'::jsonb)
    into v_short
    from sized z;
/*T9-B>*/  -- an item that is not bought is never ordered; the answer names it, so its shortage is not lost
  select coalesce(jsonb_agg(x) filter (where not (x ->> 'np')::boolean), '[]'::jsonb), coalesce(jsonb_agg(x -> 'item_id') filter (where (x ->> 'np')::boolean), '[]'::jsonb)
    into v_short, v_np from jsonb_array_elements(v_short) x;/*<T9-B*/

  -- one draft per supplier (200 lines each), suppliers in id order (each row FOR KEY SHARE while its draft is written)
  for v_s in
    select g.supplier_id, g.chunk, jsonb_agg(g.x order by g.x ->> 'code' collate "C", g.x ->> 'item_id') as items
      from (select (x ->> 'supplier_id')::uuid as supplier_id, x,
                   ((row_number() over (partition by x ->> 'supplier_id' order by x ->> 'code' collate "C", x ->> 'item_id') - 1) / 200)::int as chunk
              from jsonb_array_elements(v_short) x
             where not (x ->> 'on_order')::boolean and x ->> 'supplier_id' is not null) g
     group by g.supplier_id, g.chunk
     order by g.supplier_id, g.chunk
  loop
    perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_s.supplier_id for key share;
    insert into public.purchase_orders (company_id, branch_id, warehouse_id, number, supplier_id, currency, order_date, status, source,
                                        created_by, updated_by)
    select p_company_id, v_wh.branch_id, v_wh.id, private.next_number(p_company_id, v_wh.branch_id, 'po'), s.id, s.currency, v_today,
           'draft', 'shortages', v_uid, v_uid
      from public.suppliers s where s.company_id = p_company_id and s.id = v_s.supplier_id
    returning * into v_doc;
    insert into public.purchase_order_lines (company_id, order_id, line_no, item_id, unit_id, qty, factor, base_qty)
    select p_company_id, v_doc.id, e.n::int, (e.x ->> 'item_id')::uuid, (e.x ->> 'unit_id')::uuid, /*T9-B was "(e.x ->> 'qty')::numeric, 1,
           (e.x ->> 'qty')::numeric"*/(e.x ->> 'qty')::numeric, (e.x ->> 'factor')::numeric,
           (e.x ->> 'qty')::numeric * (e.x ->> 'factor')::numeric/*<T9-B*/
      from jsonb_array_elements(v_s.items) with ordinality e(x, n);
    v_n := jsonb_array_length(v_s.items);
    perform private.audit_event(p_company_id, 'purchase_order_save', 'purchase_orders', v_doc.id, v_doc.number,
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'status', v_doc.status, 'source', 'shortages', 'created', true, 'lines', v_n));
    v_orders := v_orders || jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'supplier_id', v_doc.supplier_id, 'lines', v_n);
  end loop;

  perform private.audit_event(p_company_id, 'purchase_order_from_shortages', 'warehouses', v_wh.id, v_wh.code,
    jsonb_build_object('orders', jsonb_array_length(v_orders),
                       'items', (select count(*) from jsonb_array_elements(v_short) x where not (x ->> 'on_order')::boolean),
                       'unassigned', (select count(*) from jsonb_array_elements(v_short) x
                                       where not (x ->> 'on_order')::boolean and x ->> 'supplier_id' is null),
                       'on_order', (select count(*) from jsonb_array_elements(v_short) x where (x ->> 'on_order')::boolean)));
  return jsonb_build_object(
    'orders', v_orders,
    'unassigned', (select coalesce(jsonb_agg(x -> 'item_id' order by x ->> 'code' collate "C", x ->> 'item_id'), '[]'::jsonb)
                     from jsonb_array_elements(v_short) x where not (x ->> 'on_order')::boolean and x ->> 'supplier_id' is null),
    'on_order', (select coalesce(jsonb_agg(x -> 'item_id' order by x ->> 'code' collate "C", x ->> 'item_id'), '[]'::jsonb)
                   from jsonb_array_elements(v_short) x where (x ->> 'on_order')::boolean))/*T9-B>*/ || case when v_np <> '[]'::jsonb then jsonb_build_object('not_purchasable', v_np) else '{}'::jsonb end/*<T9-B*/;
end $mzpo_short$;

-- ================================================================ public.item_upsert (latest earlier body: 20270126000004_delivery_guards.sql)
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_item_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.items%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_category uuid;
  v_kind text;
  v_base uuid;
  v_currency text;
  v_tax uuid;
  v_track boolean;
  v_weighed boolean;
  v_scale text;
  v_alert int;
  v_min numeric;
  v_active boolean;
/*T9-B>*/  v_sale uuid; v_purch uuid;          -- the default sale and purchase units (units.id; null = the base unit)
  v_sellable boolean; v_purchasable boolean;
  v_minp numeric; v_reorder numeric; v_wkg numeric; v_vol numeric;
  v_sup uuid; v_desc text; v_brand text; v_hs text; v_img text; v_thumb text;
  v_k text; v_kept jsonb;/*<T9-B*/
  v_has_units boolean;
  v_has_prices boolean;
  v_units jsonb;
  v_prices jsonb;
  v_pu jsonb := '[]'::jsonb;        -- parsed units: [{unit_id, factor, barcodes | null}]
  v_pp jsonb := '[]'::jsonb;        -- parsed prices: [{price_list_id, unit_id, price}]
  v_unit_ids uuid[] := '{}';
  v_all_barcodes text[] := '{}';
  v_e jsonb;
  v_i int;
  v_b jsonb;
  v_j int;
  v_tmp uuid;
  v_num numeric;
  v_txt text;
  v_moves boolean := false;
  v_prices_change boolean := false;
  v_dup text;
  v_cname text;
  v_pgdetail text;
  v_ref_active boolean;               -- T003 Task 8 (R39 m-2): is the category / unit a NEW reference active
  v_field text;                       -- final fix wave (I-1 / M-1): the stock-identity field that changes
  v_docs jsonb;                       -- final fix wave (I-1): the open documents that hold the item
  v_scale_bad boolean := false;       -- final fix wave (I-4): the scale code itself is wrong (no extra 'required')
  r record;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_item is null or jsonb_typeof(p_item) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'item', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'item_upsert', p_item, case when jsonb_typeof(p_item -> 'prices') = 'array' and p_item -> 'prices' <> '[]'::jsonb/*T9-B>*/ or coalesce(jsonb_typeof(p_item -> 'min_sale_price'), 'null') <> 'null'/*<T9-B*/ then 'inventory.prices.manage' end);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_item := p_item - 'request_id';
/*<rq*/

  -- ---------------------------------------------------------------- identity
  if coalesce(jsonb_typeof(p_item -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_item -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_item ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.items i where i.company_id = p_company_id and i.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;

  -- start from the stored row (update) or the defaults (create); a key present then overrides
  if v_new then
    v_kind := 'stock'; v_currency := 'SDG'; v_track := false; v_weighed := false; v_alert := 30; v_active := true;/*T9-B>*/ v_sellable := true; v_purchasable := true;/*<T9-B*/
  else
    v_code := v_cur.code; v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_category := v_cur.category_id;
    v_kind := v_cur.kind; v_base := v_cur.base_unit_id; v_currency := v_cur.price_currency; v_tax := v_cur.tax_id;
    v_track := v_cur.track_batches; v_weighed := v_cur.is_weighed; v_scale := v_cur.scale_code;
    v_alert := v_cur.expiry_alert_days; v_min := v_cur.min_stock; v_active := v_cur.is_active;
/*T9-B>*/    v_sale := v_cur.sale_unit_id; v_purch := v_cur.purchase_unit_id; v_sellable := v_cur.is_sellable; v_purchasable := v_cur.is_purchasable;
    v_minp := v_cur.min_sale_price; v_reorder := v_cur.reorder_qty; v_wkg := v_cur.weight_kg; v_vol := v_cur.volume_m3;
    v_sup := v_cur.preferred_supplier_id; v_desc := v_cur.description; v_brand := v_cur.brand; v_hs := v_cur.hs_code;
    v_img := v_cur.image_path; v_thumb := v_cur.thumb_path;/*<T9-B*/
  end if;

  -- ---------------------------------------------------------------- scalar fields
  if v_new or p_item ? 'code' then
    v_code := null;
    -- final fix wave (I-4): the invisible characters at the ends go (private.trim_ws, as the import); one left inside => invalid_chars
    if jsonb_typeof(p_item -> 'code') = 'string' then v_code := private.trim_ws(p_item ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid_chars');
    end if;
  end if;
  if v_new or p_item ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_item -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_item ->> 'name_ar'); end if;   -- I-4
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_item -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_item ->> 'name_en'), '');   -- I-4
      if char_length(v_name_en) > 200 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'kind' then
    if jsonb_typeof(p_item -> 'kind') = 'string' and (p_item ->> 'kind') in ('stock', 'service') then
      v_kind := p_item ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'price_currency' then
    if jsonb_typeof(p_item -> 'price_currency') = 'string' and (p_item ->> 'price_currency') in ('SDG', 'USD') then
      v_currency := p_item ->> 'price_currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'price_currency', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'track_batches' then
    if jsonb_typeof(p_item -> 'track_batches') = 'boolean' then
      v_track := (p_item ->> 'track_batches')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_weighed' then
    if jsonb_typeof(p_item -> 'is_weighed') = 'boolean' then
      v_weighed := (p_item ->> 'is_weighed')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_weighed', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_active' then
    if jsonb_typeof(p_item -> 'is_active') = 'boolean' then
      v_active := (p_item ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'scale_code' then
    v_scale := null;
    if jsonb_typeof(p_item -> 'scale_code') = 'string' then
      v_scale := private.trim_ws(p_item ->> 'scale_code');   -- I-4
      if v_scale ~ '[^\u0001-\u007f]' then
        -- I-4: Arabic-Indic / Persian digits or a mark inside: invalid_chars, as the import says
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid_chars');
        v_scale := null; v_scale_bad := true;
      elsif v_scale !~ '^[0-9]{1,12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
        v_scale := null; v_scale_bad := true;
      else
        -- canonical form: '00123' and '123' are the same scale code (the scale's item-code field is compared as a number)
        v_scale := regexp_replace(v_scale, '^0+(?=[0-9])', '');
      end if;
    elsif jsonb_typeof(p_item -> 'scale_code') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
      v_scale_bad := true;
    end if;
  end if;
  if p_item ? 'expiry_alert_days' and jsonb_typeof(p_item -> 'expiry_alert_days') <> 'null' then
    if jsonb_typeof(p_item -> 'expiry_alert_days') = 'number'
       and (p_item ->> 'expiry_alert_days')::numeric = trunc((p_item ->> 'expiry_alert_days')::numeric)
       and (p_item ->> 'expiry_alert_days')::numeric between 0 and 3650 then
      v_alert := (p_item ->> 'expiry_alert_days')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'expiry_alert_days', 'code', 'invalid');
    end if;
  elsif p_item ? 'expiry_alert_days' then
    v_alert := 30;
  end if;
  if p_item ? 'min_stock' then
    v_min := null;
    if jsonb_typeof(p_item -> 'min_stock') = 'number' then
      v_num := (p_item ->> 'min_stock')::numeric;
      if v_num < 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
        v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
      else
        v_min := v_num;
      end if;
    elsif jsonb_typeof(p_item -> 'min_stock') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
    end if;
  end if;

/*T9-B>*/  -- ---------------------------------------------------------------- the optional fields (absent = unchanged, null = cleared)
  foreach v_k in array array['is_sellable', 'is_purchasable'] loop
    continue when not p_item ? v_k;
    if jsonb_typeof(p_item -> v_k) <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif v_k = 'is_sellable' then v_sellable := (p_item ->> v_k)::boolean;
    else v_purchasable := (p_item ->> v_k)::boolean;
    end if;
  end loop;
  -- the numbers: as a price (4 decimals) or as min_stock (6 decimals); 0 = none
  foreach v_k in array array['min_sale_price', 'reorder_qty', 'weight_kg', 'volume_m3'] loop
    continue when not p_item ? v_k;
    v_num := null;
    if jsonb_typeof(p_item -> v_k) = 'number' then
      v_num := (p_item ->> v_k)::numeric;
      if v_num < 0 or v_num >= (case when v_k = 'min_sale_price' then 10000000000000000 else 100000000000000 end)
         or v_num <> round(v_num, case when v_k = 'min_sale_price' then 4 else 6 end) then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      end if;
      v_num := nullif(v_num, 0);
    elsif jsonb_typeof(p_item -> v_k) <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
    case v_k when 'min_sale_price' then v_minp := v_num; when 'reorder_qty' then v_reorder := v_num;
             when 'weight_kg' then v_wkg := v_num; else v_vol := v_num; end case;
  end loop;
  -- the texts: the description keeps its lines; the brand is one line; the HS code is kept as digits (8471.30 = 847130)
  foreach v_k in array array['description', 'brand', 'hs_code'] loop
    continue when not p_item ? v_k;
    v_txt := null;
    if jsonb_typeof(p_item -> v_k) = 'string' then
      v_txt := nullif(private.trim_ws(replace(p_item ->> v_k, E'\r\n', E'\n')), '');
      if v_k = 'hs_code' then
        v_txt := nullif(regexp_replace(translate(v_txt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'), '[ .-]', '', 'g'), '');
      end if;
      if not coalesce(case v_k when 'description' then char_length(v_txt) <= 2000 and v_txt !~ '[\u0001-\u0008\u000b-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'
                               when 'brand' then char_length(v_txt) <= 100 and v_txt !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
                               else v_txt ~ '^[0-9]{6,12}$' end, true) then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> v_k) <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
    case v_k when 'description' then v_desc := v_txt; when 'brand' then v_brand := v_txt; else v_hs := v_txt; end case;
  end loop;
  -- the preferred supplier: one of the company's; a stopped one only stays where it already is
  if p_item ? 'preferred_supplier_id' then
    v_sup := null;
    if jsonb_typeof(p_item -> 'preferred_supplier_id') = 'string'
       and (p_item ->> 'preferred_supplier_id') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_sup := (p_item ->> 'preferred_supplier_id')::uuid;
      v_txt := (select case when s.is_active or s.id = v_cur.preferred_supplier_id then 'ok' else 'inactive' end
                  from public.suppliers s where s.company_id = p_company_id and s.id = v_sup);
      if v_txt is distinct from 'ok' then
        v_errors := v_errors || jsonb_build_object('field', 'preferred_supplier_id', 'code', coalesce(v_txt, 'not_found'));
      end if;
    elsif jsonb_typeof(p_item -> 'preferred_supplier_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'preferred_supplier_id', 'code', 'invalid');
    end if;
  end if;
  -- the image and its thumbnail: two objects of item-images named for THIS item, sent together; both null = no image
  if p_item ? 'image_path' or p_item ? 'thumb_path' then
    v_img := p_item ->> 'image_path'; v_thumb := p_item ->> 'thumb_path';
    v_txt := '^' || p_company_id::text || '/items/' || coalesce(v_id::text, '-') || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(webp|jpg|png)$';
    if (v_img is null) <> (v_thumb is null) or v_img !~ v_txt or v_thumb !~ v_txt or v_img = v_thumb then
      v_errors := v_errors || jsonb_build_object('field', 'image_path', 'code', 'invalid');
    end if;
  end if;/*<T9-B*/
  -- ---------------------------------------------------------------- references: category, base unit, tax
  if p_item ? 'category_id' then
    v_category := null;
    if jsonb_typeof(p_item -> 'category_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'category_id')::uuid;
        if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp) then
          v_category := v_tmp;
          -- T003 Task 8 (R39 m-2): a NEW reference to an inactive category is refused; the row is locked FOR SHARE so that a deactivation
          -- (item_category_upsert takes it FOR UPDATE) waits for this transaction and then finds the item (IN_USE), or has committed and is seen here
          if v_tmp is distinct from v_cur.category_id then
            select c.is_active into v_ref_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'category_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'tax_id' then
    v_tax := null;
    if jsonb_typeof(p_item -> 'tax_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'tax_id')::uuid;
        if exists (select 1 from public.taxes t where t.company_id = p_company_id and t.id = v_tmp) then
          v_tax := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'tax_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_item ? 'base_unit_id' then
    v_base := null;
    if jsonb_typeof(p_item -> 'base_unit_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'base_unit_id')::uuid;
        if exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
          v_base := v_tmp;
          -- T003 Task 8 (R39 m-2), as the category above (unit_upsert locks the row FOR UPDATE). A unit the item ALREADY holds in item_units is
          -- not a new reference (round 2): making it the base unit is allowed even when it has been deactivated since.
          if v_tmp is distinct from v_cur.base_unit_id
             and not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_cur.id and iu.unit_id = v_tmp) then
            select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
    end if;
  end if;

  -- cross-field rules (I-4: a scale code already refused as invalid / invalid_chars adds no 'required')
  if v_scale_bad then
    null;
  elsif v_weighed and v_scale is null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'required');
  elsif not v_weighed and v_scale is not null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'not_allowed');
  end if;
  if v_kind = 'service' and v_track then
    v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'not_allowed');
  end if;

  -- ---------------------------------------------------------------- units
  v_has_units := p_item ? 'units';
  if v_new and not v_has_units then
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  elsif v_has_units then
    v_units := p_item -> 'units';
    if jsonb_typeof(v_units) <> 'array' or jsonb_array_length(v_units) = 0 or jsonb_array_length(v_units) > 20 then
      v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_units) with ordinality e loop
        declare
          v_uid uuid;
          v_factor numeric;
          v_bcs jsonb := null;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          -- unit
          v_uid := null;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              if not exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'not_found');
              elsif v_tmp = any (v_unit_ids) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'duplicate');
              else
                v_uid := v_tmp;
                v_unit_ids := v_unit_ids || v_tmp;
                -- T003 Task 8 (R39 m-2): a unit the item does not have yet must be active (locked FOR SHARE, as above)
                if not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                  select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
                  if not v_ref_active then
                    v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'inactive');
                  end if;
                end if;
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- factor: > 0, numeric(20,6)
          if jsonb_typeof(v_e -> 'factor') = 'number' then
            v_num := (v_e ->> 'factor')::numeric;
            if v_num <= 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
            else
              v_factor := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
          end if;
          -- the base unit: factor exactly 1
          if v_uid is not null and v_uid is not distinct from v_base then
            if v_factor is not null and v_factor <> 1 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'base_factor');
            end if;
          -- T003 9c (R52): a factor that is not a whole number makes part of a base unit, so the base unit must take fractions (else a count in
          -- the base unit could not record the balance); the answer is to make the smallest unit the base. This also refuses moving the item to
          -- a whole-only base while it keeps such a factor (the payload's factors are relative to the new base). The base unit row is taken FOR
          -- SHARE, so unit_upsert (FOR UPDATE, then it looks for such factors) and this save never pass each other.
          elsif v_factor is not null and v_factor <> trunc(v_factor) and v_base is not null
                and not coalesce((select u.allows_fractions from public.units u where u.company_id = p_company_id and u.id = v_base for share), false) then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'fraction_base');
          end if;
          -- barcodes: this unit's complete set (key present), each unique in the payload
          if v_e ? 'barcodes' then
            if jsonb_typeof(v_e -> 'barcodes') <> 'array' or jsonb_array_length(v_e -> 'barcodes') > 20 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes', v_i), 'code', 'invalid');
            else
              v_bcs := '[]'::jsonb;
              for v_b, v_j in select b.value, (b.ordinality - 1)::int from jsonb_array_elements(v_e -> 'barcodes') with ordinality b loop
                v_txt := null;
                -- final fix wave (I-4): explicit code points, not the collation: a blank or a control inside (or a length outside 1..64) is
                -- invalid; any other character outside printable ASCII (Arabic-Indic digits, marks) is invalid_chars, as the import says
                if jsonb_typeof(v_b) = 'string' then v_txt := private.trim_ws(v_b #>> '{}'); end if;
                if v_txt is null or v_txt = '' or char_length(v_txt) > 64 or v_txt ~ '[\u0001-\u0020\u007f]' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid');
                elsif v_txt !~ '^[\u0021-\u007e]+$' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid_chars');
                elsif v_txt = any (v_all_barcodes) then
                  -- the same barcode twice in one payload (two units or two items' worth of data)
                  raise exception using errcode = 'P0001', message = 'DUPLICATE',
                    detail = jsonb_build_object('field', 'barcode', 'barcode', v_txt)::text;
                else
                  v_all_barcodes := v_all_barcodes || v_txt;
                  v_bcs := v_bcs || to_jsonb(v_txt);
                end if;
              end loop;
            end if;
          end if;
          if v_uid is not null and v_factor is not null then
            v_pu := v_pu || jsonb_build_object('unit_id', v_uid, 'factor', v_factor, 'barcodes', v_bcs);
          end if;
        end;
      end loop;
      -- the unit list must carry the base unit (with factor 1)
      if v_base is not null and not (v_base = any (v_unit_ids)) then
        v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'base_unit_required');
      end if;
    end if;
  elsif p_item ? 'base_unit_id' and v_base is distinct from v_cur.base_unit_id then
    -- a new base unit needs the unit list that carries its factor 1
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  end if;

/*T9-B>*/  -- ---------------------------------------------------------------- the default units: units of this item. The base unit is kept as null (no
  -- default = the base unit), and a default whose unit leaves the item falls back to it.
  foreach v_k in array array['sale_unit_id', 'purchase_unit_id'] loop
    v_tmp := case v_k when 'sale_unit_id' then v_sale else v_purch end;
    if p_item ? v_k then
      v_tmp := null;
      if jsonb_typeof(p_item -> v_k) = 'string'
         and (p_item ->> v_k) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
        v_tmp := (p_item ->> v_k)::uuid;
        if not (case when v_has_units then v_tmp = any (v_unit_ids)
                     else exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) end) then
          v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_in_item');
        end if;
      elsif jsonb_typeof(p_item -> v_k) <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      end if;
    elsif v_has_units and not (v_tmp = any (v_unit_ids)) then
      v_tmp := null;
    end if;
    v_tmp := nullif(v_tmp, v_base);
    if v_k = 'sale_unit_id' then v_sale := v_tmp; else v_purch := v_tmp; end if;
  end loop;/*<T9-B*/
  -- ---------------------------------------------------------------- prices
  v_has_prices := p_item ? 'prices';
  if v_has_prices then
    v_prices := p_item -> 'prices';
    if jsonb_typeof(v_prices) <> 'array' or jsonb_array_length(v_prices) > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'prices', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_prices) with ordinality e loop
        declare
          v_pl uuid;
          v_unit_ref uuid;
          v_price numeric;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          if jsonb_typeof(v_e -> 'price_list_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'price_list_id')::uuid;
              if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_tmp) then
                v_pl := v_tmp;
              else
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'not_found');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
          end if;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              -- the price is of one of the item's units: the payload's unit list, else the stored one
              if v_has_units then
                if v_tmp = any (v_unit_ids) then v_unit_ref := v_tmp; end if;
              elsif not v_new and exists (select 1 from public.item_units iu
                                           where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                v_unit_ref := v_tmp;
              end if;
              if v_unit_ref is null then
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'not_in_item');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- numeric(20,4), not negative
          if jsonb_typeof(v_e -> 'price') = 'number' then
            v_num := (v_e ->> 'price')::numeric;
            if v_num < 0 or v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
            else
              v_price := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
          end if;
          if v_pl is not null and v_unit_ref is not null and v_price is not null then
            if exists (select 1 from jsonb_array_elements(v_pp) x
                        where (x ->> 'price_list_id')::uuid = v_pl and (x ->> 'unit_id')::uuid = v_unit_ref) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'duplicate');
            else
              v_pp := v_pp || jsonb_build_object('price_list_id', v_pl, 'unit_id', v_unit_ref, 'price', v_price);
            end if;
          end if;
        end;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- uniqueness with a clear message
  if exists (select 1 from public.items i where i.company_id = p_company_id and lower(i.code) = lower(v_code)
                and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;
  if v_scale is not null and exists (select 1 from public.items i where i.company_id = p_company_id
                                       and i.scale_code = v_scale and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'scale_code')::text;
  end if;
  if cardinality(v_all_barcodes) > 0 then
    select b.barcode into v_dup
      from public.item_barcodes b
     where b.company_id = p_company_id and b.barcode = any (v_all_barcodes) and b.item_id is distinct from v_id
     limit 1;
    if v_dup is not null then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'barcode', 'barcode', v_dup)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- prices through item_upsert need inventory.prices.manage
  if v_has_prices then
    if v_new then
      v_prices_change := jsonb_array_length(v_pp) > 0;
    else
      v_prices_change :=
        exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                 where not exists (select 1 from public.item_prices ip
                                     join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                                    where ip.company_id = p_company_id and ip.item_id = v_id
                                      and ip.price_list_id = x.price_list_id and iu.unit_id = x.unit_id and ip.price = x.price))
        or exists (select 1 from public.item_prices ip
                    join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                   where ip.company_id = p_company_id and ip.item_id = v_id
                     and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                                      where x.price_list_id = ip.price_list_id and x.unit_id = iu.unit_id));
    end if;
    if v_prices_change then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
    end if;
  end if;

/*T9-B>*/  -- the lowest sale price is a price: who may set prices sets it
  if v_minp is distinct from v_cur.min_sale_price then
    perform private.authorize(p_company_id, 'inventory.prices.manage');
  end if;/*<T9-B*/
  -- ---------------------------------------------------------------- dropping a unit that has prices needs inventory.prices.manage
  if not v_new and v_has_units then
    if exists (select 1 from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                  and (exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_unit_id = iu.id)
                       or exists (select 1 from public.branch_item_prices b where b.company_id = p_company_id and b.item_unit_id = iu.id))) then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      -- branch prices of the dropped units: every branch they sit in must be in the caller's scope (BRANCH_OUT_OF_SCOPE)
      for r in select distinct b.branch_id
                 from public.branch_item_prices b
                 join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by b.branch_id loop
        perform private.authorize(p_company_id, 'inventory.prices.manage', r.branch_id);
      end loop;
    end if;
  end if;

  -- ---------------------------------------------------------------- a currency change must not reinterpret stored prices
/*T9-B>*/  if not v_new and v_currency is distinct from v_cur.price_currency and v_cur.min_sale_price is not null and v_minp is not distinct from v_cur.min_sale_price then
    raise exception using errcode = 'P0001', message = 'IN_USE',
      detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_min_price')::text;
  end if;/*<T9-B*/
  if not v_new and v_currency is distinct from v_cur.price_currency then
    if exists (select 1 from public.branch_item_prices b join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_branch_prices')::text;
    end if;
    if exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_id = v_id) then
      -- the stored prices are in the old currency: only a holder of prices.manage may replace them, and every one must change
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      if not v_has_prices then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_prices')::text;
      end if;
      if exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                  join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                  join public.item_prices ip on ip.company_id = p_company_id and ip.item_unit_id = iu.id
                                            and ip.price_list_id = x.price_list_id
                 where ip.price = x.price and ip.price <> 0) then   -- 0 means the same in both currencies
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'prices_unchanged')::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- items with stock moves keep their stock identity
  if not v_new then
    -- quantities are stored in base units, so the factor of a non-base unit may change; track_batches and the base unit may not
    -- (T003 Task 3 review I3: the kind may not leave 'stock' either, it would strand the item's stock and its ledger value)
    -- final fix wave (M-1): nor may is_weighed be cleared: a weighed item on a whole-only base legitimately holds up to 3 decimals
    if v_track is distinct from v_cur.track_batches or v_base is distinct from v_cur.base_unit_id
       or (v_cur.kind = 'stock' and v_kind <> 'stock') or (v_cur.is_weighed and not v_weighed) then
      v_field := case when v_track is distinct from v_cur.track_batches then 'track_batches'
                      when v_base is distinct from v_cur.base_unit_id then 'base_unit_id'
                      when v_cur.is_weighed and not v_weighed then 'is_weighed' else 'kind' end;
      -- public.stock_moves comes with Task 3; until then no item has moves
      if to_regclass('public.stock_moves') is not null then
        execute 'select exists (select 1 from public.stock_moves m where m.company_id = $1 and m.item_id = $2)'
          into v_moves using p_company_id, v_id;
      end if;
/*T12>*/      v_moves := coalesce(v_moves, false) or exists (select 1 from public.stock_reservation_moves m where m.company_id = p_company_id and m.item_id = v_id);/*<T12*/
      if v_moves then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'has_moves')::text;
      end if;
      -- final fix wave (I-1): an OPEN document holds quantities of the item in its current base unit (a transfer draft or a sent transfer, a
      -- write-off draft, a count in progress or submitted, which holds its items in stock_count_open_items), so it holds the stock identity
      -- like a move: a new base would re-scale them, and the other three would change how they post. The item row is locked FOR UPDATE above
      -- (the item first, as everywhere); every document writer takes the item row FOR KEY SHARE when it reads the item (and the line insert
      -- references it), so a save either committed before this check (and is seen here) or waits for this answer and reads the new row.
      select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
        from (select distinct x.doc from (
                select t.number as doc
                  from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
                 where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.item_id = v_id
                union all
                select a.number
                  from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
                 where a.company_id = p_company_id and a.status = 'draft' and l.item_id = v_id
                union all
                select v.number                                                                                      -- SV-a
                  from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
                 where v.company_id = p_company_id and v.status = 'draft' and l.item_id = v_id
                union all
                select coalesce(si.number, 'DRAFT-' || left(si.id::text, 8))                                         -- T004: a draft sales invoice
                  from public.sales_invoices si join public.sales_invoice_lines l on l.company_id = si.company_id and l.invoice_id = si.id
                 where si.company_id = p_company_id and si.status = 'draft' and l.item_id = v_id
                union all
                select coalesce(pi.number, 'DRAFT-' || left(pi.id::text, 8))                                         -- T5-4: a draft purchase invoice
                  from public.purchase_invoices pi join public.purchase_invoice_lines l on l.company_id = pi.company_id and l.invoice_id = pi.id
                 where pi.company_id = p_company_id and pi.status = 'draft' and l.item_id = v_id
                union all
                select po.number                                                                                      -- T5-4: an open purchase order
                  from public.purchase_orders po join public.purchase_order_lines l on l.company_id = po.company_id and l.order_id = po.id
                 where po.company_id = p_company_id and po.status in ('draft', 'sent', 'partly_received') and l.item_id = v_id
                union all
                select k.number
                  from public.stock_count_open_items o join public.stock_counts k on k.company_id = o.company_id and k.id = o.count_id
                 where o.company_id = p_company_id and o.item_id = v_id) x
              order by x.doc limit 20) d;
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'documents', v_docs)::text;
      end if;
/*T13-2>*/      -- nor while some of it is bought and not received: what is awaited is in base units, and its batches are written when it comes
      v_docs := (select coalesce(jsonb_agg(d.number order by d.number), '[]'::jsonb) from (
        select distinct i.number from public.purchase_line_receipts x join public.purchase_invoices i on i.company_id = x.company_id and i.id = x.invoice_id
         where x.company_id = p_company_id and x.open_qty > 0 and x.item_id = v_id order by i.number limit 20) d);
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'kind', 'purchase_open', 'documents', v_docs)::text;
      end if;/*<T13-2*/
    end if;
  end if;

/*T9-B>*/  -- the lowest price, the reorder quantity, the weight and the volume are for ONE BASE UNIT: another base unit asks for each again, or null
  if not v_new and v_base is distinct from v_cur.base_unit_id then
    v_kept := (select coalesce(jsonb_agg(x.f order by x.n), '[]'::jsonb)
                 from (values (1, 'min_sale_price', v_cur.min_sale_price, v_minp), (2, 'reorder_qty', v_cur.reorder_qty, v_reorder),
                              (3, 'weight_kg', v_cur.weight_kg, v_wkg), (4, 'volume_m3', v_cur.volume_m3, v_vol)) x(n, f, was, now)
                where x.was is not null and x.now is not distinct from x.was);
    if v_kept <> '[]'::jsonb then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'base_unit_id', 'reason', 'has_unit_amounts', 'fields', v_kept)::text;
    end if;
  end if;/*<T9-B*/
  -- ---------------------------------------------------------------- write
  begin
    if v_new then
      insert into public.items (company_id, code, name_ar, name_en, category_id, kind, base_unit_id, price_currency, tax_id,
                                track_batches, is_weighed, scale_code, expiry_alert_days, min_stock, is_active/*T9-B>*/, sale_unit_id, purchase_unit_id, is_sellable, is_purchasable,
                                min_sale_price, reorder_qty, preferred_supplier_id, description, brand, hs_code, weight_kg, volume_m3/*<T9-B*/,
                                created_by, updated_by)
      values (p_company_id, v_code, v_name_ar, v_name_en, v_category, v_kind, v_base, v_currency, v_tax,
              v_track, v_weighed, v_scale, v_alert, v_min, v_active/*T9-B>*/, v_sale, v_purch, v_sellable, v_purchasable,
              v_minp, v_reorder, v_sup, v_desc, v_brand, v_hs, v_wkg, v_vol/*<T9-B*/, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.items i
         set code = v_code, name_ar = v_name_ar, name_en = v_name_en, category_id = v_category, kind = v_kind,
             base_unit_id = v_base, price_currency = v_currency, tax_id = v_tax, track_batches = v_track,
             is_weighed = v_weighed, scale_code = v_scale, expiry_alert_days = v_alert, min_stock = v_min/*T9-B>*/,
             sale_unit_id = v_sale, purchase_unit_id = v_purch, is_sellable = v_sellable, is_purchasable = v_purchasable, min_sale_price = v_minp,
             reorder_qty = v_reorder, preferred_supplier_id = v_sup, description = v_desc, brand = v_brand, hs_code = v_hs, weight_kg = v_wkg,
             volume_m3 = v_vol, image_path = v_img, thumb_path = v_thumb/*<T9-B*/,
             is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where i.company_id = p_company_id and i.id = v_id;
      if v_currency is distinct from v_cur.price_currency then
        perform private.audit_event(p_company_id, 'price_currency_change', 'items', v_id, v_code,
          jsonb_build_object('from', v_cur.price_currency, 'to', v_currency));
      end if;
    end if;

    if v_has_units then
      -- units that are no longer listed go, with their barcodes and prices; a unit a document still uses => IN_USE
      for r in select iu.id from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by iu.id loop
        begin
          delete from public.item_barcodes where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.branch_item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_units where company_id = p_company_id and id = r.id;
        exception when foreign_key_violation then
          raise exception using errcode = 'P0001', message = 'IN_USE',
            detail = jsonb_build_object('field', 'units', 'reason', 'referenced')::text;
        end;
      end loop;

      insert into public.item_units (company_id, item_id, unit_id, factor, created_by, updated_by)
      select p_company_id, v_id, x.unit_id, x.factor, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric)
      on conflict (company_id, item_id, unit_id) do update
        set factor = excluded.factor, updated_at = now(), updated_by = auth.uid()
        where public.item_units.factor is distinct from excluded.factor;

      -- barcodes of the units that carry the key: drop what is no longer listed, add what is new
      delete from public.item_barcodes b
       using jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb),
             public.item_units iu
       where x.barcodes is not null and jsonb_typeof(x.barcodes) = 'array'
         and iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
         and b.company_id = p_company_id and b.item_unit_id = iu.id
         and not (b.barcode in (select jsonb_array_elements_text(x.barcodes)));
      insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
      select p_company_id, v_id, iu.id, bc.barcode, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
        cross join lateral jsonb_array_elements_text(case when jsonb_typeof(x.barcodes) = 'array' then x.barcodes else '[]'::jsonb end) as bc(barcode)
       where not exists (select 1 from public.item_barcodes b
                          where b.company_id = p_company_id and b.item_unit_id = iu.id and b.barcode = bc.barcode);
    end if;

    if v_has_prices then
      delete from public.item_prices ip
       where ip.company_id = p_company_id and ip.item_id = v_id
         and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                           join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                          where x.price_list_id = ip.price_list_id and iu.id = ip.item_unit_id);
      insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price, created_by, updated_by)
      select p_company_id, x.price_list_id, v_id, iu.id, x.price, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
      on conflict (company_id, price_list_id, item_unit_id) do update
        set price = excluded.price, updated_at = now(), updated_by = auth.uid()
        where public.item_prices.price is distinct from excluded.price;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name, v_pgdetail = pg_exception_detail;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = (jsonb_build_object('field', case v_cname
                                              when 'items_company_code_uq' then 'code'
                                              when 'items_company_scale_code_uq' then 'scale_code'
                                              when 'item_barcodes_company_id_barcode_key' then 'barcode'
                                              else 'item' end)
                || case when v_cname = 'item_barcodes_company_id_barcode_key'
                        then jsonb_build_object('barcode', substring(v_pgdetail from '^Key \(company_id, barcode\)=\([^,]+, (.*)\) already exists\.$'))
                        else '{}'::jsonb end)::text;
  end;

  select jsonb_build_object(
           'id', v_id, 'code', v_code, 'created', v_new,
           'units', coalesce((select jsonb_agg(jsonb_build_object(
                        'item_unit_id', iu.id, 'unit_id', iu.unit_id, 'factor', iu.factor,
                        'barcodes', coalesce((select jsonb_agg(b.barcode order by b.barcode) from public.item_barcodes b
                                               where b.company_id = p_company_id and b.item_unit_id = iu.id), '[]'::jsonb))
                        order by iu.factor, iu.id)
                       from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id), '[]'::jsonb),
           'warnings', '[]'::jsonb)
    into v_result;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/v_result/*rq>*/, array['id', 'code', 'created'])/*<rq*/;
end $mz12_item_upsert$;

-- ================================================================ public.unit_upsert (latest earlier body: 20270126000004_delivery_guards.sql)
create or replace function public.unit_upsert(p_company_id uuid, p_unit jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mz12_unit_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.units%rowtype;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
  v_frac boolean;                                   -- T003 9c (O22)
  v_docs jsonb;                                     -- T003 9c (O22)
  v_bal int;                                        -- T003 9c (O22)
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_unit is null or jsonb_typeof(p_unit) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'unit', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'unit_upsert', p_unit);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_unit := p_unit - 'request_id';
/*<rq*/

  if coalesce(jsonb_typeof(p_unit -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_unit -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_unit ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- the row lock: an item_upsert that adds the unit waits for this answer
    select * into v_cur from public.units u where u.company_id = p_company_id and u.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;
  if v_new then
    v_active := true;
    v_frac := false;                                -- T003 9c (O22)
  else
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := v_cur.is_active;
    v_frac := v_cur.allows_fractions;               -- T003 9c (O22)
  end if;

  if v_new or p_unit ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_unit -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_unit ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_unit -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_unit ->> 'name_en'), '');
      if char_length(v_name_en) > 60 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_unit -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'is_active' then
    if jsonb_typeof(p_unit -> 'is_active') = 'boolean' then
      v_active := (p_unit ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- T003 9c (O22)
  if p_unit ? 'allows_fractions' then
    if jsonb_typeof(p_unit -> 'allows_fractions') = 'boolean' then
      v_frac := (p_unit ->> 'allows_fractions')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'allows_fractions', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.units u where u.company_id = p_company_id and lower(private.trim_ws(u.name_ar)) = lower(v_name_ar) and u.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id
                where iu.company_id = p_company_id and iu.unit_id = v_id and i.is_active)
       or exists (select 1 from public.items i where i.company_id = p_company_id and i.base_unit_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
  end if;
  -- T003 9c (O22): turning fractions off is refused while a fractional quantity of the unit is open: a line of an open document (transfer draft or
  -- sent, write-off draft, count in progress or submitted; a count is in the item's base unit) or a balance of an item whose base unit it is.
  -- The unit row is locked above (for update) and every quantity path reads the flags through private.qty_fraction_check, which takes the row
  -- for share before it accepts a fraction, so a save that is adding a fraction either committed before this check (and is seen) or waits
  -- and then sees the flag off. The O22/R54 rule is written four times: private.qty_fraction_check, BACKFILL T003-12, GUARD T003-12 and here (the
  -- set-based ones cannot call the helper per row cheaply): a change to the rule is made in all four.
  if not v_new and v_cur.allows_fractions and not v_frac then
    with q as (
      select t.number as doc, l.item_id, l.unit_id, l.qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.unit_id = v_id

      union all
      select a.number, l.item_id, l.unit_id, l.qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
       where a.company_id = p_company_id and a.status = 'draft' and l.unit_id = v_id
      union all
      select v.number, l.item_id, l.unit_id, l.qty                                                                   -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
       where v.company_id = p_company_id and v.status = 'draft' and l.unit_id = v_id
      -- R54: the BASE quantity of open lines of items based on this unit, whatever unit the line was entered in
      union all
      select t.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select a.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where a.company_id = p_company_id and a.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select v.number, l.item_id, i.base_unit_id, l.base_qty                                                         -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where v.company_id = p_company_id and v.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select k.number, l.item_id, i.base_unit_id, l.counted_qty
        from public.stock_counts k join public.stock_count_lines l on l.company_id = k.company_id and l.count_id = k.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and i.base_unit_id = v_id and l.counted_qty is not null
      union all
      select null, sb.item_id, i.base_unit_id, sb.qty
        from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
/*T12 was "       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0),"*/       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0
      union all
      select null, r.item_id, i.base_unit_id, r.reserved_qty
        from public.sales_line_reservations r join public.items i on i.company_id = r.company_id and i.id = r.item_id
       where r.company_id = p_company_id and i.base_unit_id = v_id and r.reserved_qty > 0),/*<T12*/
    f as (
      select q.* from q join public.items i on i.company_id = p_company_id and i.id = q.item_id
       where q.qty <> trunc(q.qty) and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
    select (select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) from (select distinct f.doc from f where f.doc is not null order by f.doc limit 20) d),
           (select count(distinct f.item_id)::int from f where f.doc is null)
      into v_docs, v_bal;
    if jsonb_array_length(v_docs) > 0 or v_bal > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'documents', v_docs, 'balances', v_bal)::text;
    end if;
/*T13-2>*/    -- nor while goods counted in it are bought and not received: a part of them may still come
    v_docs := (select coalesce(jsonb_agg(d.number order by d.number), '[]'::jsonb) from (
        select distinct i.number from public.purchase_line_receipts x join public.purchase_invoices i on i.company_id = x.company_id and i.id = x.invoice_id
         where x.company_id = p_company_id and x.open_qty > 0 and (exists (select 1 from public.purchase_invoice_lines l where l.company_id = x.company_id and l.id = x.line_id and l.unit_id = v_id)
              or exists (select 1 from public.items it where it.company_id = x.company_id and it.id = x.item_id and it.base_unit_id = v_id)) order by i.number limit 20) d);
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'kind', 'purchase_open', 'documents', v_docs, 'balances', 0)::text;
    end if;/*<T13-2*/
    -- T003 9c (R52): nor while the unit is the base of an item with a non-integer factor (that item's balance in the unit may be fractional);
    -- item_upsert takes this row FOR SHARE before it accepts such a factor, so the two never pass each other
    select coalesce(jsonb_agg(x.code order by x.code), '[]'::jsonb) into v_docs
      from (select distinct i.code from public.items i
              join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
             where i.company_id = p_company_id and i.base_unit_id = v_id and iu.factor <> trunc(iu.factor)
             order by i.code limit 20) x;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractional_factors', 'items', v_docs)::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.units (company_id, name_ar, name_en, is_active, allows_fractions, created_by, updated_by)   -- T003 9c (O22): allows_fractions
      values (p_company_id, v_name_ar, v_name_en, v_active, v_frac, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.units u
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, allows_fractions = v_frac,   -- T003 9c (O22)
             updated_at = now(), updated_by = auth.uid()
       where u.company_id = p_company_id and u.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active, 'allows_fractions', v_frac,   -- T003 9c (O22)
                            'created', v_new)/*rq>*/)/*<rq*/;
end $mz12_unit_upsert$;

-- ================================================================ public.warehouse_upsert (latest earlier body: 20270130000002_purchase_line_warehouse.sql)
create or replace function public.warehouse_upsert(p_company_id uuid, p_warehouse jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_cur public.warehouses%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
/*T9-A>*/  v_address text;/*<T9-A*/
  v_default boolean;
  v_active boolean;
  v_stopping boolean;
  v_docs jsonb;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_warehouse is null or jsonb_typeof(p_warehouse) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'warehouse', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'warehouse_upsert', p_warehouse, 'settings.manage', p_warehouse -> 'branch_id');
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_warehouse := p_warehouse - 'request_id';
/*<rq*/

  if p_warehouse ? 'id' then
    begin
      if jsonb_typeof(p_warehouse -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_warehouse ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if p_warehouse ? 'branch_id' or v_id is null then
    begin
      if jsonb_typeof(p_warehouse -> 'branch_id') <> 'string' then raise exception 'x'; end if;
      v_branch := (p_warehouse ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  end if;

  if p_warehouse ? 'code' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'code') = 'string'
       and (p_warehouse ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_warehouse ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_warehouse ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_en' then
    if jsonb_typeof(p_warehouse -> 'name_en') = 'string' and char_length(p_warehouse ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_warehouse ->> 'name_en'), '');
    elsif jsonb_typeof(p_warehouse -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
/*T9-A>*/  if p_warehouse ? 'address' then
    v_address := case when jsonb_typeof(p_warehouse -> 'address') = 'string' then nullif(private.trim_ws(p_warehouse ->> 'address'), '') end;
    if jsonb_typeof(p_warehouse -> 'address') not in ('string', 'null') or char_length(v_address) > 300 or v_address ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;/*<T9-A*/
  if p_warehouse ? 'is_default_sales' then
    if jsonb_typeof(p_warehouse -> 'is_default_sales') = 'boolean' then
      v_default := (p_warehouse ->> 'is_default_sales')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default_sales', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_active' then
    if jsonb_typeof(p_warehouse -> 'is_active') = 'boolean' then
      v_active := (p_warehouse ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_cur from public.warehouses w where w.id = v_id and w.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.kind <> 'normal' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'kind', 'code', 'transit')))::text;
    end if;
    if v_branch is null and not (p_warehouse ? 'branch_id') then
      v_branch := v_cur.branch_id;
    end if;
    if v_branch is distinct from v_cur.branch_id then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'branch_id', 'code', 'immutable')))::text;
    end if;
  end if;

  -- branch scope (BRANCH_OUT_OF_SCOPE also covers a branch of another company)
  perform private.authorize(p_company_id, 'settings.manage', v_branch);

  if v_code is not null
     and exists (select 1 from public.warehouses w
                  where w.company_id = p_company_id and w.code = v_code and w.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if coalesce(v_active, case when v_id is null then true else v_cur.is_active end) is false
     and coalesce(v_default, case when v_id is null then false else v_cur.is_default_sales end) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'inactive')))::text;
  end if;

  -- O30 (owner decision 2026-12-04): a branch never ends up without a default sales warehouse. One call edits one warehouse, so the default
  -- moves only by ticking another active warehouse of the branch (the block below clears the old one); un-ticking the current default is refused.
  if v_id is not null and v_cur.is_default_sales and v_default is false then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'required')))::text;
  end if;

  -- O29 (owner decision 2026-12-04; controller ruling S12 for the documents): a warehouse that still holds stock, or that an open stock document
  -- references, cannot be stopped. The row is locked FOR UPDATE above; a posting that wrote a move before that lock is seen by the checks below
  -- (the checks are separate statements, their snapshots are taken after the lock was granted), and a posting that comes after waits for this
  -- transaction on the move's foreign key to the warehouse and then meets private.apply_stock_move, which locks the row FOR KEY SHARE and refuses
  -- an inbound move into an inactive warehouse (so a stopped warehouse never receives stock).
  v_stopping := v_id is not null and v_cur.is_active and v_active is false;
  if v_stopping then
    if exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_id and sb.qty <> 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'has_stock')::text;
    end if;
/*T12>*/    if exists (select 1 from public.stock_reserved sr where sr.warehouse_id = v_id and sr.company_id = p_company_id and sr.qty > 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'has_undelivered')::text;
    end if;/*<T12*/
    select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
      from (select distinct x.doc from (
              select t.number as doc from public.stock_transfers t
               where t.company_id = p_company_id and t.status in ('draft', 'sent') and (t.source_warehouse_id = v_id or t.dest_warehouse_id = v_id)
              union all
              select a.number from public.stock_adjustments a
               where a.company_id = p_company_id and a.status = 'draft' and a.warehouse_id = v_id
              union all
              select k.number from public.stock_counts k
               where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and k.warehouse_id = v_id
              union all
              select sv.number from public.stock_vouchers sv
               where sv.company_id = p_company_id and sv.status = 'draft' and sv.warehouse_id = v_id
              union all
              select coalesce(si.number, 'DRAFT-' || left(si.id::text, 8)) from public.sales_invoices si        -- T004: a draft sales invoice
/*T12 was "               where si.company_id = p_company_id and si.status = 'draft' and si.warehouse_id = v_id) x"*/               where si.company_id = p_company_id and si.status = 'draft'
                 and (si.warehouse_id = v_id or exists (select 1 from public.sales_invoice_lines sl where sl.company_id = si.company_id and sl.invoice_id = si.id and sl.warehouse_id = v_id))) x/*<T12*/
            order by x.doc limit 20) d;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', v_docs)::text;
    end if;
/*T13-1>*/    -- a saved purchase that goes into it, whole or by a line
    select coalesce(jsonb_agg(d.doc), '[]'::jsonb) into v_docs
      from (select 'DRAFT-' || left(i.id::text, 8) as doc from public.purchase_invoices i
             where i.company_id = p_company_id and i.status = 'draft'
               and (i.warehouse_id = v_id or exists (select 1 from public.purchase_invoice_lines l where l.company_id = i.company_id and l.invoice_id = i.id and l.warehouse_id = v_id))
             order by 1 limit 20) d;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'purchase_draft', 'documents', v_docs)::text;
    end if;/*<T13-1*/
/*T13-2>*/    -- a posted purchase whose goods are still to come into it
    v_docs := (select coalesce(jsonb_agg(d.number order by d.number), '[]'::jsonb) from (
        select distinct i.number from public.purchase_line_receipts x join public.purchase_invoices i on i.company_id = x.company_id and i.id = x.invoice_id
         where x.company_id = p_company_id and x.open_qty > 0 and x.warehouse_id = v_id order by i.number limit 20) d);
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'purchase_open', 'documents', v_docs)::text;
    end if;/*<T13-2*/
  end if;

  if v_default is true then
    update public.warehouses w
       set is_default_sales = false, updated_at = now(), updated_by = auth.uid()
     where w.company_id = p_company_id and w.branch_id = v_branch and w.is_default_sales
       and w.id is distinct from v_id;
  end if;

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.warehouses (id, company_id, branch_id, code, name_ar, name_en, kind,
                                   is_default_sales, is_active/*T9-A>*/, address/*<T9-A*/, created_by)
    values (v_id, p_company_id, v_branch, v_code, v_name_ar, v_name_en, 'normal',
            coalesce(v_default, false), coalesce(v_active, true)/*T9-A>*/, v_address/*<T9-A*/, auth.uid());
  else
    update public.warehouses w
       set code = coalesce(v_code, w.code),
           name_ar = coalesce(v_name_ar, w.name_ar),
           name_en = case when p_warehouse ? 'name_en' then v_name_en else w.name_en end,
/*T9-A>*/           address = case when p_warehouse ? 'address' then v_address else w.address end,/*<T9-A*/
           is_default_sales = coalesce(v_default, w.is_default_sales),
           is_active = coalesce(v_active, w.is_active),
           updated_at = now(), updated_by = auth.uid()
     where w.id = v_id and w.company_id = p_company_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.branch_upsert (latest earlier body: 20270123000005_branch_warehouse_place.sql)
create or replace function public.branch_upsert(p_company_id uuid, p_branch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.branches%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_address text;
/*T9-A>*/  v_city text;/*<T9-A*/
  v_phone text;
  v_active boolean;
  v_max int;
  v_disc numeric;              -- N5: settings.max_discount_pct
/*T13-2>*/  v_docs jsonb;                -- the purchases whose goods are still to come/*<T13-2*/
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_branch is null or jsonb_typeof(p_branch) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'branch_upsert', p_branch);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_branch := p_branch - 'request_id';
/*<rq*/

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
/*T9-A>*/  if p_branch ? 'city' then
    v_city := case when jsonb_typeof(p_branch -> 'city') = 'string' then nullif(private.trim_ws(p_branch ->> 'city'), '') end;
    if jsonb_typeof(p_branch -> 'city') not in ('string', 'null') or char_length(v_city) > 100 or v_city ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
      v_errors := v_errors || jsonb_build_object('field', 'city', 'code', 'invalid');
    end if;
  end if;/*<T9-A*/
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
  -- N5: the branch discount limit (percent, 0..100, at most 2 decimals; json null removes it = 0, every discount needs approval)
  if p_branch ? 'max_discount_pct' and jsonb_typeof(p_branch -> 'max_discount_pct') <> 'null' then
    if jsonb_typeof(p_branch -> 'max_discount_pct') = 'number'
       and (p_branch ->> 'max_discount_pct')::numeric between 0 and 100
       and (p_branch ->> 'max_discount_pct')::numeric = round((p_branch ->> 'max_discount_pct')::numeric, 2) then
      v_disc := trim_scale((p_branch ->> 'max_discount_pct')::numeric);   -- review m-3: 5.0000000 is stored as 5 (the readers' pattern)
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_discount_pct', 'code', 'invalid');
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
    insert into public.branches (id, company_id, code, name_ar, name_en, address/*T9-A>*/, city/*<T9-A*/, phone, is_active, settings, created_by)
    values (v_id, p_company_id, v_code, v_name_ar, v_name_en, v_address/*T9-A>*/, v_city/*<T9-A*/, v_phone, coalesce(v_active, true),
            case when v_disc is not null then jsonb_build_object('max_discount_pct', v_disc) else '{}'::jsonb end, auth.uid());   -- N5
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
/*T13-2>*/    -- goods on their way to it could never be received: nothing is posted in a stopped branch
    if v_active is false and v_cur.is_active then
      v_docs := (select coalesce(jsonb_agg(d.number order by d.number), '[]'::jsonb) from (
        select distinct i.number from public.purchase_line_receipts x join public.purchase_invoices i on i.company_id = x.company_id and i.id = x.invoice_id
         where x.company_id = p_company_id and x.open_qty > 0 and x.branch_id = v_id order by i.number limit 20) d);
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'purchase_open', 'documents', v_docs)::text;
      end if;
    end if;/*<T13-2*/
    update public.branches b
       set code = coalesce(v_code, b.code),
           name_ar = coalesce(v_name_ar, b.name_ar),
           name_en = case when p_branch ? 'name_en' then v_name_en else b.name_en end,
           address = case when p_branch ? 'address' then v_address else b.address end,
/*T9-A>*/           city = case when p_branch ? 'city' then v_city else b.city end,/*<T9-A*/
           phone = case when p_branch ? 'phone' then v_phone else b.phone end,
           is_active = coalesce(v_active, b.is_active),
           -- N5: only the key named; every other branch setting is kept
           settings = case when not (p_branch ? 'max_discount_pct') then b.settings
                           when v_disc is null then b.settings - 'max_discount_pct'
                           else b.settings || jsonb_build_object('max_discount_pct', v_disc) end,
           updated_at = now(), updated_by = auth.uid()
     where b.id = v_id and b.company_id = p_company_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;
