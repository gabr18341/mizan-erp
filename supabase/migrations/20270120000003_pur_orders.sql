-- T005 Task 3b: purchase orders (أوامر الشراء), shortages to purchase orders, and the purchase order share link (plan-T005 task-3b brief; owner
-- decision q8: purchase amounts are cost, so writing and reading purchase documents also needs inventory.cost.view; no approval amount limit
-- for purchases at launch).
-- New tables: purchase_orders, purchase_order_lines.
-- New RPCs (added to scripts/rpc-signatures.json): purchase_order_save, purchase_order_close, purchase_order_from_shortages.
-- Changed constraint: private.share_links.share_links_document_type_check (latest: 20270113000021) - adds 'purchase_order'.
-- Redefined (same signatures, volatility, security definer, search_path and grants; changes marked "PO" in the bodies):
--   private.share_check_args(text, uuid)          latest earlier body: 20270113000021 - accepts 'purchase_order' (without it no PO could be shared:
--                                                 share_link_create / share_link_revoke call it before share_doc_visible);
--   private.share_doc_visible(uuid, text, uuid)   latest earlier body: 20270113000021;
--   public.public_document_view(text)             latest earlier body: 20270113000021.
-- NOT redefined: private.register_share_token (latest 20270113000021). Its type CASE already ends in `else false` (decision D of 000021),
--   so a purchase order is refused (NOT_FOUND) exactly as the POS needs: a till never makes a purchase order. Pinned by po_06.
-- No new private helper, no new permission, no new error code.
-- Decisions:
--  A. purchase_orders: branch documents (branch_id = the branch of the receiving warehouse), company_id, composite keys, RLS enabled and
--     forced, the audit trigger, a select-only grant, no write grant. Status: draft | sent | partly_received | received | closed | cancelled.
--     draft and sent are set by purchase_order_save; partly_received / received are set by the purchase invoice (T005 Task 4) from
--     purchase_order_lines.received_qty; closed / cancelled by purchase_order_close. A PO never moves stock and never writes an entry
--     (PRD 05 §3 «لا يحرّك شيئاً»). Numbered PO-<branch code>-<n> at creation (private.next_number with the doc type 'po':
--     its `else upper(p_doc_type)` branch gives the prefix 'PO', no redefinition), so a draft is shareable like a sales quote.
--     currency = the supplier's currency (copied at every save with lines). source = 'manual' | 'shortages'.
--  B. purchase_order_lines: item (stock items only), unit (one of the item's units, default its base unit; FK to item_units so item_upsert
--     answers IN_USE {field:'units', reason:'referenced'} for a unit an order still names), qty and base_qty (factor frozen at save),
--     unit_cost (optional, in the order's currency, per line unit: the expected price; the supplier sets the real one on his invoice),
--     received_qty (in the line's unit, written by T005 Task 4; may exceed qty: ORDER_QTY_EXCEEDED is a warning there). R54 / O22 on every
--     line (private.qty_fraction_check, {line, field:'qty', code:'fraction_not_allowed' | 'fraction_base_qty', ...}).
--  C. Who reads (RLS): the branch scope AND inventory.cost.view (q8) AND one of purchases.order.create, purchases.invoice.post (the invoice of
--     Task 4 links its lines to an order). A cashier or storekeeper reads nothing; a branch manager whose cost view was withdrawn reads nothing.
--     Lines are read with their order.
--  D. purchase_order_save(p_company_id, p_order) - purchases.order.create at the order's branch AND inventory.cost.view (checked in that order:
--     INSUFFICIENT_PERMISSION {permission}). Payload {id?, request_id?, warehouse_id (required on create), supplier_id (required with lines),
--     order_date?, expected_date?, notes?, status? ('draft' | 'sent'), lines:[{item_id, unit_id?, qty, unit_cost?, note?}] (1..200)}.
--     `lines` may be absent on an update that sends only {id, status?, expected_date?, notes?} (other keys: needs_lines). Create: order_date
--     defaults to today in the company zone. Lines and header change while draft or sent (else DOCUMENT_NOT_DRAFT {status}). The supplier is
--     active (supplier_id/inactive, the Task 3 rule for new debt: owner decision of Task 3 C), the warehouse normal and active
--     (warehouse_id/not_found | inactive | transit); moving an existing order to another warehouse changes its branch, so both branches are
--     authorized. expected_date >= order_date (expected_date/before_order_date). request_id (the house rule): same user + same payload =
--     the stored order with replayed:true and no write; another user = DUPLICATE {field:'request_id'}; another payload = request_id/conflict.
--     Locks: the order row FOR UPDATE -> the supplier FOR KEY SHARE -> the items FOR KEY SHARE (line order) -> the sequence row (create).
--     Audit purchase_order_save {supplier_id, status, lines, created}. Result {id, number, status, source, branch_id, warehouse_id,
--     supplier_id, currency, order_date, expected_date, notes, created, lines:[{line_id, line_no, item_id, unit_id, qty, factor, base_qty,
--     unit_cost, received_qty, note}]} (+ replayed:true).
--  E. purchase_order_close(p_company_id, p_order_id, p_reason) - the same two rights at the order's branch. A draft is CANCELLED (reason
--     optional); a sent or partly received order is CLOSED: what remains is no longer expected (reason required, 1..400:
--     reason/required | too_long). received, closed or cancelled = DOCUMENT_NOT_DRAFT {status}. Lock: the order row FOR UPDATE. Audit
--     purchase_order_close {from, to, reason}. Result {id, number, status, closed_at, close_reason}. A live share link stays: the page then
--     shows the status (the supplier learns the order is cancelled / closed).
--  F. purchase_order_from_shortages(p_company_id, p_warehouse_id) - the same two rights at the warehouse's branch. For the warehouse
--     (normal, active), the active stock items whose balance there (stock_balances, all batches) is STRICTLY below the minimum - the item's
--     minimum for that warehouse (item_warehouse_settings.min_stock when > 0) else the item's company minimum (items.min_stock > 0; today no
--     RPC writes the warehouse setting, so the item minimum is what exists in practice, TRD 03 report_low_stock) - get
--       qty = min_stock x 2 - balance (base unit), rounded UP by the fraction invariant (R54): a weighed item to 3 decimals, a base unit that
--       does not allow fractions to a whole number, else as is (6 decimals, the column scale);
--     the supplier = the item's LAST supplier: the supplier of the latest line of the item on a purchase order of the company that is not
--     cancelled (any warehouse; order_date, then created_at, then id, all descending). T005 Task 4 adds posted purchase invoices to this rule
--     when it exists (until then orders are the only purchase record). An item with no such supplier, or whose last supplier is now inactive,
--     is UNASSIGNED. One draft order per supplier (source 'shortages', today in the company zone, lines in item code order collate "C", base
--     unit, no unit_cost: the supplier prices it), at most 200 lines per order (more = another order for the same supplier).
--     Double tap on a weak connection (Review Focus 2; the signature has no request_id): an item already on an OPEN order (draft, sent,
--     partly_received) for this warehouse is not ordered again and is listed in `on_order`; the call is serialized per (company, warehouse)
--     by an advisory lock, so a second call returns {orders:[], on_order:[...]} and writes nothing. Audit: purchase_order_save per order
--     {source:'shortages'} and one purchase_order_from_shortages {orders, items, unassigned, on_order}.
--     Result {orders:[{id, number, supplier_id, lines}], unassigned:[item_id...], on_order:[item_id...]} (item code order).
--  G. Sharing (PRD 05 §3, P25): share_link_create / share_link_revoke / public_document_view accept 'purchase_order'. Who may share = who may
--     WRITE the order: the branch scope AND purchases.order.create AND inventory.cost.view (sending the order to the supplier is the ordering
--     act; a member with purchases.invoice.post only reads it). Any status is shareable (numbered at creation, as a quote). The public answer:
--     {type:'purchase_order', company:{name}, branch:{name_ar, name_en, address, phone}, supplier:{name}, document:{number, date (order_date),
--     expected_date, status, notes}, lines:[{line_no, item_name_ar, item_name_en, unit_name_ar, unit_name_en, qty}]} - no cost of any kind
--     (unit_cost is never read: the supplier sets the price), no received_qty, no id, no member, no customer key.
set local lock_timeout = '5s';

-- ================================================================ purchase_orders, purchase_order_lines (decisions A-C)
create table public.purchase_orders (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  warehouse_id      uuid not null,
  number            text not null,
  supplier_id       uuid not null,
  currency          text not null check (currency in ('SDG', 'USD')),
  order_date        date not null,
  expected_date     date,
  status            text not null default 'draft'
                    check (status in ('draft', 'sent', 'partly_received', 'received', 'closed', 'cancelled')),
  source            text not null default 'manual' check (source in ('manual', 'shortages')),
  notes             text check (notes is null or char_length(notes) <= 400),
  closed_at         timestamptz,
  closed_by         uuid,
  close_reason      text check (close_reason is null or char_length(close_reason) <= 400),
  client_request_id uuid,
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  unique (company_id, id),
  unique (company_id, number),
  check (expected_date is null or expected_date >= order_date),
  check ((status in ('closed', 'cancelled')) = (closed_at is not null)),
  check (status in ('closed', 'cancelled') or (closed_by is null and close_reason is null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, supplier_id) references public.suppliers (company_id, id) on delete restrict
);
create index purchase_orders_branch_idx on public.purchase_orders (company_id, branch_id, order_date desc);
create index purchase_orders_warehouse_idx on public.purchase_orders (company_id, warehouse_id, status);
create index purchase_orders_supplier_idx on public.purchase_orders (company_id, supplier_id);
create unique index purchase_orders_request_uq on public.purchase_orders (company_id, client_request_id) where client_request_id is not null;

create table public.purchase_order_lines (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  order_id     uuid not null,
  line_no      int not null check (line_no between 1 and 200),
  item_id      uuid not null,
  unit_id      uuid not null,
  qty          numeric(20, 6) not null check (qty > 0),
  factor       numeric(20, 6) not null check (factor > 0),
  base_qty     numeric(20, 6) not null check (base_qty > 0),
  unit_cost    numeric(20, 4) check (unit_cost >= 0),                     -- expected price per line unit, order currency; null = not priced
  received_qty numeric(20, 6) not null default 0 check (received_qty >= 0), -- line unit; written by the purchase invoice (T005 Task 4)
  note         text check (note is null or char_length(note) <= 400),
  unique (company_id, id),
  unique (company_id, order_id, line_no),
  foreign key (company_id, order_id) references public.purchase_orders (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, unit_id) references public.item_units (company_id, item_id, unit_id) on delete restrict
);
create index purchase_order_lines_item_idx on public.purchase_order_lines (company_id, item_id);
create index purchase_order_lines_unit_idx on public.purchase_order_lines (company_id, item_id, unit_id);

alter table public.purchase_orders enable row level security;
alter table public.purchase_orders force row level security;
alter table public.purchase_order_lines enable row level security;
alter table public.purchase_order_lines force row level security;
revoke all on public.purchase_orders, public.purchase_order_lines from public, anon, authenticated;
grant select on public.purchase_orders, public.purchase_order_lines to authenticated;
create policy purchase_orders_select on public.purchase_orders for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and (select private.has_permission(company_id, 'inventory.cost.view'))   -- q8: purchase documents are cost
         and ((select private.has_permission(company_id, 'purchases.order.create'))
              or (select private.has_permission(company_id, 'purchases.invoice.post'))));
-- a line is read with its order (the subquery runs under the policy above)
create policy purchase_order_lines_select on public.purchase_order_lines for select to authenticated
  using (exists (select 1 from public.purchase_orders o where o.company_id = purchase_order_lines.company_id and o.id = purchase_order_lines.order_id));
create trigger audit_purchase_orders after insert or update or delete on public.purchase_orders
  for each row execute function private.audit_trigger();
create trigger audit_purchase_order_lines after insert or update or delete on public.purchase_order_lines
  for each row execute function private.audit_trigger();

-- ================================================================ purchase_order_save (decision D)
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
revoke execute on function public.purchase_order_save(uuid, jsonb) from public, anon;
grant execute on function public.purchase_order_save(uuid, jsonb) to authenticated;

-- ================================================================ purchase_order_close (decision E)
create or replace function public.purchase_order_close(p_company_id uuid, p_order_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpo_close$
declare
  v_uid uuid := auth.uid();
  v_doc public.purchase_orders%rowtype;
  v_reason text := nullif(btrim(p_reason), '');
  v_to text;
begin
  perform private.authorize(p_company_id, 'purchases.order.create');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_order_id is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select * into v_doc from public.purchase_orders o where o.company_id = p_company_id and o.id = p_order_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.order.create', v_doc.branch_id);
  if v_doc.status not in ('draft', 'sent', 'partly_received') then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_to := case when v_doc.status = 'draft' then 'cancelled' else 'closed' end;
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'too_long', 'max', 400)))::text;
  end if;
  if v_to = 'closed' and v_reason is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
  end if;
  update public.purchase_orders o
     set status = v_to, closed_at = now(), closed_by = v_uid, close_reason = v_reason, updated_at = now(), updated_by = v_uid
   where o.company_id = p_company_id and o.id = p_order_id
   returning * into v_doc;
  perform private.audit_event(p_company_id, 'purchase_order_close', 'purchase_orders', v_doc.id, v_doc.number,
    jsonb_build_object('to', v_to, 'reason', v_reason));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'closed_at', v_doc.closed_at,
                            'close_reason', v_doc.close_reason);
end $mzpo_close$;
revoke execute on function public.purchase_order_close(uuid, uuid, text) from public, anon;
grant execute on function public.purchase_order_close(uuid, uuid, text) to authenticated;

-- ================================================================ purchase_order_from_shortages (decision F)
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
    select i.id as item_id, i.code, i.base_unit_id, i.is_weighed,
           coalesce(nullif(s.min_stock, 0), nullif(i.min_stock, 0)) as mn
      from public.items i
      left join public.item_warehouse_settings s on s.company_id = i.company_id and s.item_id = i.id and s.warehouse_id = p_warehouse_id
     where i.company_id = p_company_id and i.is_active and i.kind = 'stock'
       and (coalesce(s.min_stock, 0) > 0 or coalesce(i.min_stock, 0) > 0)),
  bal as (
    select m.*, coalesce((select sum(b.qty) from public.stock_balances b
                           where b.company_id = p_company_id and b.warehouse_id = p_warehouse_id and b.item_id = m.item_id), 0) as q
      from mins m),
  short as (
    select b.*, b.mn * 2 - b.q as raw_qty,
           exists (select 1 from public.purchase_order_lines l
                     join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
                    where l.company_id = p_company_id and l.item_id = b.item_id and o.warehouse_id = p_warehouse_id
                      and o.status in ('draft', 'sent', 'partly_received')) as on_order,
           (select o.supplier_id from public.purchase_order_lines l
              join public.purchase_orders o on o.company_id = l.company_id and o.id = l.order_id
             where l.company_id = p_company_id and l.item_id = b.item_id and o.status <> 'cancelled'
             order by o.order_date desc, o.created_at desc, o.id desc limit 1) as last_supplier
      from bal b
     where b.q < b.mn),
  sized as (
    select sh.*, u.allows_fractions,
           case when sh.is_weighed then ceil(sh.raw_qty * 1000) / 1000
                when coalesce(u.allows_fractions, false) then sh.raw_qty
                else ceil(sh.raw_qty) end as qty,
           sup.is_active as sup_active
      from short sh
      join public.units u on u.company_id = p_company_id and u.id = sh.base_unit_id
      left join public.suppliers sup on sup.company_id = p_company_id and sup.id = sh.last_supplier)
  select coalesce(jsonb_agg(jsonb_build_object('item_id', z.item_id, 'code', z.code, 'unit_id', z.base_unit_id, 'qty', z.qty,
                                               'supplier_id', case when z.sup_active then z.last_supplier end, 'on_order', z.on_order)
                            order by z.code collate "C", z.item_id), '[]'::jsonb)
    into v_short
    from sized z;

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
    select p_company_id, v_doc.id, e.n::int, (e.x ->> 'item_id')::uuid, (e.x ->> 'unit_id')::uuid, (e.x ->> 'qty')::numeric, 1,
           (e.x ->> 'qty')::numeric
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
                   from jsonb_array_elements(v_short) x where (x ->> 'on_order')::boolean));
end $mzpo_short$;
revoke execute on function public.purchase_order_from_shortages(uuid, uuid) from public, anon;
grant execute on function public.purchase_order_from_shortages(uuid, uuid) to authenticated;

-- ================================================================ sharing (decision G)
-- the type check (latest: 20270113000021)
alter table private.share_links drop constraint share_links_document_type_check,
  add constraint share_links_document_type_check
  check (document_type in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote', 'purchase_order'));

-- ================================================================ private.share_check_args (latest earlier body: 20270113000021)
create or replace function private.share_check_args(p_type text, p_id uuid)
returns void
language plpgsql immutable set search_path = ''
as $$
declare v_errors jsonb := '[]'::jsonb;
begin
  if p_type is null or p_type not in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote', 'purchase_order') then   -- PO: purchase_order
    v_errors := v_errors || jsonb_build_object('field', 'doc_type', 'code', 'invalid');
  end if;
  if p_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'doc_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
end $$;

-- ================================================================ private.share_doc_visible (latest earlier body: 20270113000021)
create or replace function private.share_doc_visible(p_company uuid, p_type text, p_id uuid)
returns text
language plpgsql stable security definer set search_path = ''
as $$
declare v_branch uuid; v_status text; v_ok boolean;
begin
  if p_type = 'sales_invoice' then
    select i.branch_id, i.status into v_branch, v_status from public.sales_invoices i where i.company_id = p_company and i.id = p_id;
    v_ok := private.has_permission(p_company, 'sales.invoice.create') or private.has_permission(p_company, 'sales.invoice.post')
            or private.has_permission(p_company, 'sales.invoice.cancel') or private.has_permission(p_company, 'sales.receipt.post')
            or private.has_permission(p_company, 'pos.use') or private.has_permission(p_company, 'reports.profit.view');
  elsif p_type = 'sales_return' then
    select r.branch_id, r.status into v_branch, v_status from public.sales_returns r where r.company_id = p_company and r.id = p_id;
    v_ok := private.has_permission(p_company, 'sales.return.post') or private.has_permission(p_company, 'sales.invoice.create')
            or private.has_permission(p_company, 'sales.invoice.post') or private.has_permission(p_company, 'sales.invoice.cancel')
            or private.has_permission(p_company, 'sales.receipt.post') or private.has_permission(p_company, 'pos.use')
            or private.has_permission(p_company, 'reports.profit.view');
  elsif p_type = 'customer_receipt' then
    select v.branch_id, v.status into v_branch, v_status from public.vouchers v
     where v.company_id = p_company and v.id = p_id and v.type = 'receipt' and v.party_type = 'customer';
    v_ok := private.has_permission(p_company, 'cash.vouchers.post') or private.has_permission(p_company, 'cash.expense.post')
            or private.has_permission(p_company, 'reports.profit.view') or private.has_permission(p_company, 'sales.receipt.post');
  elsif p_type = 'sales_quote' then   -- Q: the select policy of sales_quotes (sales_quotes_select); a quote of any status is shareable
    select q.branch_id, 'posted' into v_branch, v_status from public.sales_quotes q where q.company_id = p_company and q.id = p_id;
    v_ok := private.has_permission(p_company, 'sales.invoice.create') or private.has_permission(p_company, 'sales.invoice.post')
            or private.has_permission(p_company, 'pos.use') or private.has_permission(p_company, 'reports.profit.view');
  elsif p_type = 'purchase_order' then   -- PO (decision G): who may WRITE the order (branch scope below); any status is shareable
    select o.branch_id, 'posted' into v_branch, v_status from public.purchase_orders o where o.company_id = p_company and o.id = p_id;
    v_ok := private.has_permission(p_company, 'purchases.order.create') and private.has_permission(p_company, 'inventory.cost.view');
  else
    return null;
  end if;
  if v_branch is null or not v_ok or not private.can_access_branch(p_company, v_branch) then
    return null;
  end if;
  return case when v_status = 'draft' then 'draft' else 'posted' end;
end $$;

-- ================================================================ public.public_document_view (latest earlier body: 20270113000021)
create or replace function public.public_document_view(p_token text)
returns jsonb
language plpgsql volatile security definer set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_link  record;
  v_rule  record;
  v_doc   jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_more  jsonb;
  v_more_key text;
  v_branch uuid;
  v_customer uuid;
  v_company text;
  v_extra jsonb := '{}'::jsonb;   -- N6: the receipt's named non-invoice settlements and its on-account part
  v_supplier uuid;                 -- PO: the supplier of a purchase order
  v_out jsonb;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select r.max_hits, r.window_seconds into v_rule from private.rate_limit_rules r where r.scope = 'rpc:public_document_view';
  if found then
    perform private.hit('tok:' || md5(p_token), v_rule.max_hits, v_rule.window_seconds);
  end if;

  select s.company_id, s.document_type, s.document_id into v_link
    from private.share_links s
   where s.token = p_token and s.revoked_at is null and (s.expires_at is null or s.expires_at > now());
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_link.document_type = 'sales_invoice' then
    select i.branch_id, i.customer_id,
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)
      into v_branch, v_customer, v_doc
      from public.sales_invoices i
     where i.company_id = v_link.company_id and i.id = v_link.document_id and i.status <> 'draft';
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_invoice_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.invoice_id = v_link.document_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = v_link.company_id and p.document_type = 'sales_invoice' and p.document_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'sales_return' then
    select r.branch_id, r.customer_id,
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_doc
      from public.sales_returns r
      left join public.sales_invoices oi on oi.company_id = r.company_id and oi.id = r.original_invoice_id
     where r.company_id = v_link.company_id and r.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_return_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.return_id = v_link.document_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = v_link.company_id and p.document_type = 'sales_return' and p.document_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'sales_quote' then   -- Q: a quote of any status; no cost, no id, no member
    select q.branch_id, q.customer_id,
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_doc
      from public.sales_quotes q
      join public.companies co on co.id = q.company_id
     where q.company_id = v_link.company_id and q.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_quote_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.quote_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'purchase_order' then   -- PO (decision G): item, unit and quantity only - never a cost, never received_qty
    select o.branch_id, o.supplier_id,
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_doc
      from public.purchase_orders o
     where o.company_id = v_link.company_id and o.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.purchase_order_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.units u on u.company_id = l.company_id and u.id = l.unit_id
       where l.company_id = v_link.company_id and l.order_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id,
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_doc
      from public.vouchers v
      join public.cash_accounts ca on ca.company_id = v.company_id and ca.id = v.cash_account_id
     where v.company_id = v_link.company_id and v.id = v_link.document_id and v.type = 'receipt' and v.party_type = 'customer' and v.status <> 'draft';
    if found then
      v_more_key := 'allocations';
      select coalesce(jsonb_agg(jsonb_build_object('number', i.number, 'currency', a.currency, 'amount', a.amount)
                                order by i.due_date nulls last, i.invoice_date, i.posted_at, i.number collate "C"), '[]'::jsonb)
        into v_more
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
       where a.company_id = v_link.company_id and a.voucher_id = v_link.document_id and a.document_type = 'sales_invoice';
      -- N6: the earlier debts it settled by name (no id: what they are, their date, the customer's own reference of an opening line, the amount),
      -- and the part left on the customer's account (the receipt currency), so the page never calls a named settlement a credit
      v_extra := jsonb_build_object(
        'debit_allocations', (
          select coalesce(jsonb_agg(jsonb_build_object('kind', case when e.source_type = 'customer_opening' then 'opening_balance' else 'earlier_debt' end,
                                                       'date', l.entry_date, 'reference', ol.reference, 'currency', a.currency, 'amount', a.amount)
                                    order by l.entry_date, l.line_no, l.id), '[]'::jsonb)
            from public.voucher_allocations a
            join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
            join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
            left join public.customer_opening_lines ol on e.source_type = 'customer_opening' and ol.company_id = e.company_id
                                                      and ol.opening_id = e.source_id and ol.line_no = l.line_no
           where a.company_id = v_link.company_id and a.voucher_id = v_link.document_id and a.document_type = 'customer_debit'),
        'on_account', (private.customer_receipt_result(v_link.company_id, v_link.document_id) -> 'unallocated'));
    end if;
  end if;

  if v_doc is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select c.name into v_company from public.companies c where c.id = v_link.company_id;
  v_out := jsonb_build_object(
    'type', v_link.document_type,
    'company', jsonb_build_object('name', v_company),
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = v_link.company_id and b.id = v_branch),
    'customer', (select jsonb_build_object('name', cu.name) from public.customers cu where cu.company_id = v_link.company_id and cu.id = v_customer),
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  if v_link.document_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             || jsonb_build_object('supplier', (select jsonb_build_object('name', s.name) from public.suppliers s
                                                 where s.company_id = v_link.company_id and s.id = v_supplier));
  end if;
  return v_out;
end $$;

revoke all on function private.share_doc_visible(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.share_check_args(text, uuid) from public, anon, authenticated;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;
