-- M2 (missing fields plan): the due date of a purchase invoice (تاريخ استحقاق فاتورة المشتريات).
-- Before: purchase_invoices had no due date; the AP aging (private.supplier_open_items, 20270120000006) computed it on every read as
-- invoice_date + the supplier's CURRENT payment_terms_days, so changing a supplier's terms silently moved the due date of every old invoice of his,
-- and one invoice could not have a term of its own. Sales invoices already store theirs (sales_invoices.due_date, 20270112000002): the same here.
-- New column: purchase_invoices.due_date date null, check purchase_invoices_due_date_check (due_date is null or due_date >= invoice_date).
-- Redefined (same signatures, volatility, security definer, search_path and grants; every change marked "M2" in the bodies):
--   public.purchase_invoice_save_draft(uuid, jsonb)          latest earlier body: 20270120000004_pur_invoices.sql
--   public.purchase_invoice_post(uuid, uuid, uuid)            latest earlier body: 20270120000004_pur_invoices.sql
--   private.supplier_open_items(uuid, uuid, uuid[])           latest earlier body: 20270120000006_pur_payments_reports.sql
-- No new RPC, permission, policy, grant or error code; scripts/rpc-signatures.json unchanged. Who reads the column: the invoice's own rule
-- (purchase_invoices_select: the branch scope AND inventory.cost.view AND a purchases right); nobody writes the table directly.
-- Decisions:
--  A. The column. On a DRAFT, null means "automatic": the invoice date (the day of the post when the draft has none) + the supplier's payment
--     terms, resolved by the post; a value is a date the person chose. This is the sales rule (sales_invoice_save_draft stores only what is
--     sent, sales_invoice_post resolves coalesce(due_date, date + terms) and leaves it null when the customer has no terms), and it is what keeps
--     an automatic date consistent when the draft's date or supplier changes: nothing is stored that could go stale. On a POSTED invoice it is
--     the date the invoice is due, set by the post, with ONE exception, exactly as on the sales side: an automatic due date of a supplier
--     WITHOUT payment terms (payment_terms_days null) stays null, since date + null terms is null (a chosen date is always stored). Such an
--     invoice is what it was before M2: the aging counts it due on its date (report_ap_aging: "an invoice without one is due on its date"),
--     and the oldest-debt-first order (due nulls last, date, id) keeps it among the supplier's credit lines without a due date, by date, as
--     today. Storing its date instead (terms null = 0) would put his invoices BEFORE his older credit lines (an opening, a refund received,
--     a manual entry) and move where a payment on account, an automatic payment and the opening undo apply (review finding 1, pgTAP pdue_09).
--  B. purchase_invoice_save_draft(p_company_id, p_invoice): p_invoice takes due_date. A 'YYYY-MM-DD' string = an explicit date; null =
--     automatic again; ABSENT = a new draft is automatic, an existing draft keeps what it stored (the "not sent stays unchanged" rule of the
--     *_upsert RPCs; the other keys of this RPC keep their whole-document rule). Refusals (VALIDATION_FAILED, field due_date): invalid (not a
--     date string), before_invoice_date {invoice_date} (before the invoice date, or before today for a draft without a date: it would be posted
--     today), too_far {max: 3650} (more than 3,650 days after it: the longest supplier terms, suppliers_payment_terms_days_check). A kept date is
--     judged too (a new invoice date may pass it). An invoice date that is not a date gets only its own error. The request hash covers due_date
--     (the whole payload, as before). Result: + due_date (stored; null = automatic) and effective_due_date (the day it falls due as the aging
--     will count it: the stored one, else the invoice date or today + the supplier's terms, else - no terms - that date itself: the post stores
--     none for it (A) and the aging counts such an invoice due on its date). Audit purchase_invoice_save_draft: + due_date.
--  C. purchase_invoice_post: an explicit due date before the posted date is VALIDATION_FAILED {field:'due_date', code:'before_invoice_date',
--     invoice_date} with the other refusals (a draft without a date, saved on an earlier day, is posted today); otherwise due_date =
--     coalesce(the draft's, the posted date + the supplier's terms of the day of the post) - null for a supplier without terms (A), as
--     sales_invoice_post. Result (also the replay's): + due_date. Audit purchase_invoice_post: + due_date. After the post it never changes:
--     save_draft refuses a posted or cancelled invoice (DOCUMENT_NOT_DRAFT, as for every other posted field), the cancel leaves it as it is, and
--     no member has a write grant on the table; a change of the supplier's terms no longer moves an invoice that has a stored date.
--  D. private.supplier_open_items: an invoice item is due on coalesce(i.due_date, i.invoice_date + the supplier's current terms) - the sales
--     mirror (private.customer_open_items: coalesce(i.due_date, i.invoice_date + c.payment_terms_days)). An invoice with a stored date is due on
--     it, whatever the supplier's terms become. An invoice without one gets exactly the value it had before M2, so every existing case reads the
--     same: (1) an invoice of a supplier WITHOUT terms posted with an automatic date (A, C) or before M2 (E) - null, as before: the aging counts
--     it due on its date, its order among the supplier's items stays (due nulls last, date, id); if that supplier is given terms later, it is
--     due on its date + those terms, again as before M2 and as on the sales side; (2) none other: every other posted invoice has a date (C, E).
--     Its callers (report_ap_aging and through it report_owner_dashboard's payables_due_7d and the aging CSV, supplier_payment_post's
--     oldest-first plan, supplier_opening_undo, the payment screens) read it through the function and are not redefined. A supplier CREDIT line
--     (an opening line, a refund received, a manual entry) is not an invoice and keeps its rule (an opening line's own due date, else its date +
--     the supplier's terms; null terms = never overdue). Nothing else reads a purchase invoice's due date: the supplier statement, the purchases
--     summary and the shared documents show none (searched: migrations and src).
--  E. The backfill (BACKFILL M2-DUE, one UPDATE between markers; its pgTAP copy is tests.pdue_run_backfill, kept identical by
--     scripts/__tests__/pur-due-date-backfill-drift.test.mjs): every invoice that was POSTED (number set: posted, or cancelled after its post),
--     has no due date and whose supplier HAS payment terms gets invoice_date + those terms as they are now, the only terms the database still
--     knows, which is what the aging showed until today. A supplier without terms: his invoices keep null, the value they had (A, D). A draft
--     keeps null (automatic, decision A), a cancelled draft too. Idempotent: run again it updates no row (what it fills is no longer null, what
--     it leaves has no terms). Like the cost-flag backfill (20261218000005) the audit trigger is off around the one statement: a one-off fill of
--     a new column, not a user's edit (no audit row without a user per invoice); updated_at is left as it was. Production had no purchase
--     invoice when this was written.
set local lock_timeout = '5s';

-- ================================================================ the column, the backfill, the check (A, E)
alter table public.purchase_invoices add column due_date date;
comment on column public.purchase_invoices.due_date is
  'M2: the date the invoice is due. Draft: null = automatic. Posted: the chosen date, else the posted date + the supplier''s terms; '
  'null only for a supplier without terms (due on its date, as before M2 and on sales invoices).';

alter table public.purchase_invoices disable trigger audit_purchase_invoices;
-- ==== BEGIN BACKFILL M2-DUE ====
update public.purchase_invoices i
   set due_date = i.invoice_date + s.payment_terms_days
  from public.suppliers s
 where s.company_id = i.company_id and s.id = i.supplier_id
   and i.number is not null and i.due_date is null and s.payment_terms_days is not null;
-- ==== END BACKFILL M2-DUE ====
alter table public.purchase_invoices enable trigger audit_purchase_invoices;

alter table public.purchase_invoices add constraint purchase_invoices_due_date_check check (due_date is null or due_date >= invoice_date);

-- ================================================================ purchase_invoice_save_draft (B; latest earlier body: 20270120000004)
create or replace function public.purchase_invoice_save_draft(p_company_id uuid, p_invoice jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpi_save$
declare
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
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id,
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
revoke execute on function public.purchase_invoice_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.purchase_invoice_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ purchase_invoice_post (C; latest earlier body: 20270120000004)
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
    select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_doc.supplier_id for no key update;
    if not v_sup.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'inactive');
    end if;
    if v_sup.currency <> v_doc.currency then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
    end if;
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id for key share;
    if v_wh.kind = 'transit' or not v_wh.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end,
                                                 'warehouse_id', v_wh.id);
    end if;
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
      v_errors := v_errors || (select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'invoice_date')), '[]'::jsonb)
        from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
               (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                  from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id))) e);
    end if;

    -- M2: an explicit due date is judged again against the posted date (a draft without a date is posted with today's)
    if v_doc.due_date is not null and v_doc.due_date < v_date then
      v_errors := v_errors || jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', v_date);
    end if;

    -- ---------------------------------------------------------------- the lines as they are now
    if not exists (select 1 from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id) then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
    end if;
    for r in select l.*, i.is_active as item_active, i.track_batches, t.is_active as tax_active,
                    ol.id as ol_id, o.supplier_id as ol_supplier, o.status as ol_status
               from public.purchase_invoice_lines l
               join public.items i on i.company_id = l.company_id and i.id = l.item_id
               left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
               left join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
               left join public.purchase_orders o on o.company_id = ol.company_id and o.id = ol.order_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
      -- a batch-tracked item names its batch and its expiry date (PRD 05 §8)
      if r.track_batches and (r.batch_no is null or r.expiry_date is null) then
        raise exception using errcode = 'P0001', message = 'BATCH_REQUIRED',
          detail = jsonb_build_object('line', r.line_no, 'item_id', r.item_id, 'field', case when r.batch_no is null then 'batch_no' else 'expiry_date' end)::text;
      end if;
      if not r.track_batches and r.batch_no is not null then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'batch_no', 'code', 'not_tracked');
      end if;
      if not r.item_active then
        v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
      end if;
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

    -- ---------------------------------------------------------------- the moves ('purchase_receipt'; the engine returns the amounts the entry posts)
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
    for r in select l.* from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id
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
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, v_bid, r.base_qty, r.unit_cost_base,
                'purchase_receipt', 'purchase_invoice', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_inv := v_inv + (v_mv ->> 'cost_amount')::numeric;
    end loop;

    -- ---------------------------------------------------------------- the orders (decision H): received_qty and status; a quantity above the order warns
    for r in select l.line_no, l.base_qty, ol.id as ol_id, ol.qty as ol_qty, ol.factor as ol_factor, ol.received_qty
               from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
              where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
      update public.purchase_order_lines ol set received_qty = ol.received_qty + round(r.base_qty / r.ol_factor, 6)
       where ol.company_id = p_company_id and ol.id = r.ol_id
       returning ol.received_qty into v_ucb;
      if v_ucb > r.ol_qty then
        v_warn := v_warn || jsonb_build_object('code', 'ORDER_QTY_EXCEEDED', 'line', r.line_no,
                    'detail', jsonb_build_object('order_line_id', r.ol_id, 'ordered', r.ol_qty, 'received', v_ucb));
      end if;
    end loop;
    update public.purchase_orders o
       set status = case when not exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                      and ol.received_qty < ol.qty)
                         then 'received' else 'partly_received' end,
           updated_at = now(), updated_by = v_uid
     where o.company_id = p_company_id and o.status in ('draft', 'sent', 'partly_received', 'received')
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id);

    -- ---------------------------------------------------------------- the number, then the entry (decision G)
    v_number := private.next_number(p_company_id, v_doc.branch_id, 'purchase_invoice');
    v_desc := 'فاتورة مشتريات ' || v_number || coalesce(' - ' || v_doc.supplier_invoice_no, '');
    v_fx := case when v_doc.currency = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
    v_sup_extra_cur := case when v_doc.currency = 'USD' then private.round_money(v_sup_extra / v_rate) else v_sup_extra end;
    v_ap := v_doc.total - v_doc.paid_amount + v_sup_extra_cur;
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
    v_due := coalesce(v_doc.due_date, v_date + v_sup.payment_terms_days);
    update public.purchase_invoices i
       set status = 'posted', number = v_number, invoice_date = v_date, due_date = v_due, exchange_rate = v_rate,
           total_base = private.round_money(i.total * v_rate), supplier_extra_amount = v_sup_extra_cur, balance_due = v_ap, draft_payments = null,
           journal_entry_id = v_entry, post_request_id = p_request_id, posted_at = v_at, posted_by = v_uid, updated_at = now(), updated_by = v_uid
     where i.company_id = p_company_id and i.id = v_doc.id and i.status = 'draft'
     returning * into v_doc;
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
    end if;
    perform private.audit_event(p_company_id, 'purchase_invoice_post', 'purchase_invoices', v_doc.id, v_doc.number,
      jsonb_build_object('supplier_id', v_doc.supplier_id, 'supplier_invoice_no', v_doc.supplier_invoice_no, 'due_date', v_due, 'total', v_doc.total,
                         'currency', v_doc.currency, 'exchange_rate', v_rate, 'rate_overridden', v_rate is distinct from coalesce(v_def, 1),
                         'extra_costs_total', v_doc.extra_costs_total, 'balance_due', v_doc.balance_due, 'entry_id', v_entry,
                         'request_id', p_request_id));
  end if;

  -- ---------------------------------------------------------------- the result (also the replay's): the invoice, its lines and the price suggestions (I)
  select x.rate into v_usd from public.exchange_rates x where x.company_id = p_company_id and x.currency = 'USD' and x.effective_at <= now()
   order by x.effective_at desc, x.created_at desc, x.id desc limit 1;
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id,
    'warehouse_id', v_doc.warehouse_id, 'supplier_id', v_doc.supplier_id, 'supplier_invoice_no', v_doc.supplier_invoice_no,
    'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'currency', v_doc.currency, 'exchange_rate', v_doc.exchange_rate,
    'order_id', v_doc.order_id, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', v_doc.total_base, 'extra_costs_total', v_doc.extra_costs_total, 'supplier_extra_amount', v_doc.supplier_extra_amount,
    'paid_amount', v_doc.paid_amount, 'balance_due', v_doc.balance_due, 'entry_id', v_doc.journal_entry_id,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id,
                       'qty', l.qty, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'discount', l.discount, 'net', l.net, 'tax_amount', l.tax_amount,
                       'line_total', l.line_total, 'batch_id', l.batch_id, 'batch_no', l.batch_no, 'expiry_date', l.expiry_date,
                       'order_line_id', l.order_line_id, 'allocated_extra_cost_base', l.allocated_extra_cost_base, 'unit_cost_base', l.unit_cost_base)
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
               where v_doc.status <> 'draft') s
       where s.old_cost is distinct from s.new_cost),
    'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzpi_post$;
revoke execute on function public.purchase_invoice_post(uuid, uuid, uuid) from public, anon;
grant execute on function public.purchase_invoice_post(uuid, uuid, uuid) to authenticated;

-- ================================================================ private.supplier_open_items (D; latest earlier body: 20270120000006)
create or replace function private.supplier_open_items(p_company uuid, p_supplier uuid default null, p_branches uuid[] default null)
returns table (supplier_id uuid, kind text, doc_id uuid, doc_date date, due_date date, branch_id uuid, amount numeric, owed numeric)
language plpgsql stable security definer set search_path = ''
as $fn$
declare
  v_nl text;
  v_one text := case when p_supplier is null then '' else ' and %s = $2' end;
begin
  -- Executed dynamically on purpose (the customer side's S6 lesson): planned with the ACTUAL arguments, a call for one supplier is driven by
  -- that supplier's rows (purchase_invoices_supplier_idx, journal_lines_party_idx); the company pass is planned without nested loops.
  if p_supplier is null then
    v_nl := current_setting('enable_nestloop');
    perform set_config('enable_nestloop', 'off', true);
  end if;
  return query execute $q$
  with sup as not materialized (
    select s.id, s.currency, s.payment_terms_days
      from public.suppliers s
     where s.company_id = $1 $q$ || format(v_one, 's.id') || $q$),
  -- the payment allocations of the open invoices in scope, joined to the invoices on their key
  al as not materialized (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
      join public.purchase_invoices i on i.company_id = a.company_id and i.id = a.document_id
     where a.company_id = $1 and a.document_type = 'purchase_invoice' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and i.status = 'posted' and i.balance_due > 0 and ($3 is null or i.branch_id = any ($3)) $q$ || format(v_one, 'i.supplier_id') || $q$
     group by a.document_id),
  inv as (
    -- M2: the stored due date, else what it was before M2 (invoice_date + the supplier's terms; null without terms): the sales mirror (D)
    select i.supplier_id as sid, i.id, i.branch_id, i.invoice_date, coalesce(i.due_date, i.invoice_date + s.payment_terms_days) as due,
           greatest(i.balance_due - coalesce(al.amt, 0), 0) as open_amt, coalesce(al.amt, 0) as alloc
      from public.purchase_invoices i
      join sup s on s.id = i.supplier_id
      left join al on al.document_id = i.id
     where i.company_id = $1 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3)) $q$ || format(v_one, 'i.supplier_id') || $q$),
  -- the payments naming a credit line (document_type 'supplier_credit', document_id = the line), posted vouchers in scope
  aln as not materialized (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
      join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
     where a.company_id = $1 and a.document_type = 'supplier_credit' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and l.party_type = 'supplier' and l.credit > 0 $q$ || format(v_one, 'l.party_id') || $q$
     group by a.document_id),
  -- what each posted supplier RECEIPT allocated to purchase returns, keyed by the receipt's journal entry
  alr as not materialized (
    select v.journal_entry_id as entry_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
     where a.company_id = $1 and a.document_type = 'purchase_return' and v.status = 'posted' and v.type = 'receipt'
       and ($3 is null or v.branch_id = any ($3)) $q$ || format(v_one, 'v.party_id') || $q$
     group by v.journal_entry_id),
  led as (
    select x.id, x.sid, x.entry_date, x.branch_id, x.dr, x.cr, x.op, x.op_due, x.terms,
           case when x.cr > 0 then x.named + x.paired else 0 end as taken
      from (
        select l.id, l.party_id as sid, l.entry_date, l.branch_id, s.payment_terms_days as terms,
               case when s.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
               case when s.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr,
               e.source_type = 'supplier_opening' as op,
               ol.due_date as op_due,
               coalesce(an.amt, 0) as named,
               coalesce(ar.amt, 0) as paired
          from public.journal_lines l
          join sup s on s.id = l.party_id
          join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
          left join public.supplier_opening_lines ol on e.source_type = 'supplier_opening' and ol.company_id = l.company_id
                                                     and ol.opening_id = e.source_id and ol.line_no = l.line_no
          left join aln an on an.document_id = l.id
          left join alr ar on ar.entry_id = l.entry_id
         where l.company_id = $1 and l.party_type = 'supplier' $q$ || format(v_one, 'l.party_id') || $q$
           and e.status = 'posted' and e.source_type not in ('reversal', 'purchase_invoice')
           and ($3 is null or l.branch_id = any ($3))) x),
  -- every row that bears on a supplier: items with base (what debits on account may still take) and du (the row's share of U)
  src as not materialized (
    select x.sid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id, x.open_amt as amt, x.open_amt as base, -x.alloc as du
      from inv x
    union all
    select y.sid, 'credit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end, y.entry_date + y.terms),
           y.branch_id, y.cr, greatest(y.cr - y.taken, 0), y.dr - y.taken
      from led y),
  w as (
    select s.sid, s.kind, s.id, s.dt, s.due, s.branch_id, s.amt, s.base,
           greatest(sum(s.du) over (partition by s.sid), 0) as u,
           coalesce(sum(s.base) over (partition by s.sid order by s.due nulls last, s.dt, s.id
                                     rows between unbounded preceding and 1 preceding), 0) as before
      from src s),
  ow as not materialized (
    select t.sid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt, t.base, greatest(t.base - greatest(t.u - t.before, 0), 0) as owed
      from w t
     where t.base > 0),
  cr as not materialized (
    select t.sid, max(t.u) as u,
           coalesce(sum(t.base - greatest(t.base - greatest(t.u - t.before, 0), 0)) filter (where t.base > 0), 0) as absorbed
      from w t
     group by t.sid)
  select z.sid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.sid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed from ow o
          union all
          select r.sid, 'advance'::text, null::uuid, null::date, null::date, null::uuid, r.u, r.u - r.absorbed
            from cr r
           where r.u - r.absorbed > 0) z
   order by z.sid, (z.kind = 'advance'), z.due nulls last, z.dt, z.id
  $q$ using p_company, p_supplier, p_branches;
  if p_supplier is null then
    perform set_config('enable_nestloop', v_nl, true);
  end if;
end
$fn$;
revoke execute on function private.supplier_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;
