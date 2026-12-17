-- T005 Task 5: purchase returns (مرتجع المشتريات) and supplier credit notes (إشعار المورد الدائن), the DATABASE half (plan-T005 task-5 brief; PRD 05
-- §3 and §8; owner decisions of 2026-12-11: q8 = writing and reading purchase documents also needs inventory.cost.view; a USD supplier document is
-- booked at the rate of the invoice it returns (else of its date) and its exchange difference is realised at settlement (Task 6); O37 = negative
-- stock is refused by default; owner 2 Dec: a cost difference goes to 5111 (`cogs`)). The UI is T005 Task 11.
-- New tables: purchase_returns, purchase_return_lines (credit row: the existing document_payments, document_type 'purchase_return').
-- New RPC (added to scripts/rpc-signatures.json): purchase_return_post(p_company_id uuid, p_return jsonb, p_request_id uuid) returns jsonb.
-- No registry row (review I1): a purchase return is NOT in private.settlement_sources yet. Today voucher_save_draft / private.allocate_settlement
--   take any registered supplier document on a PAYMENT voucher without a direction check, so registering a credit here would let a payment
--   "settle" it with the wrong sign. T005 Task 6 registers 'purchase_return' together with the direction rule (a credit is consumed by the
--   automatic plan or a supplier receipt, never by a payment naming it); until then an allocation naming it is unknown_document_type.
-- Redefined: nothing. purchase_invoice_cancel (20270120000004) already refuses an invoice named by purchase_returns.original_invoice_id
--   (IN_USE {reason:'has_returns'}); this migration creates that column with exactly that name, so the cancel is not redefined.
--   private.apply_stock_move (latest body 20270120000004) is NOT changed: a purchase return document passes no cost amount (see decision E).
-- No new permission (purchases.return.post exists: owner, branch_manager, accountant, external_accountant), no new private helper, no new
-- top-level error code (INSUFFICIENT_BATCH_QTY, INSUFFICIENT_STOCK, BATCH_REQUIRED, DUPLICATE, IN_USE are in ERROR_CODES).
-- Decisions:
--  A. One call creates AND posts the document (no draft, the sales_return_post pattern): purchase_return_post(p_company_id, p_return,
--     p_request_id). Rights: purchases.return.post AND inventory.cost.view (q8, in that order: a manager whose cost view was withdrawn gets
--     INSUFFICIENT_PERMISSION {permission:'inventory.cost.view'}), at the document's branch (pre-read, then judged again on the locked invoice).
--     Payload {kind 'goods' (default) | 'price_credit', invoice_id?, supplier_id?, warehouse_id?, branch_id?, return_date?, supplier_ref?, notes?,
--     lines? (goods), amount? and tax_id? (price_credit)}; an unknown key = {field:<key>, code:'unknown'}; a key of the other kind = not_allowed.
--       goods with an invoice:    lines [{original_line_id, qty (in that line's unit), batch_id?, note?}] (1..200; one line per original line:
--                                 original_line_id/duplicate). Item, unit, unit cost, discount and frozen tax are the original line's; the batch is
--                                 the batch the line received (a named other batch = batch_id/not_original). warehouse_id defaults to the invoice's
--                                 (another one must be a normal warehouse of the same branch: warehouse_id/branch_mismatch).
--       goods without an invoice: supplier_id and warehouse_id required; lines [{item_id, unit_id? (default the base unit), qty, unit_cost (>= 0,
--                                 4 decimals, the document currency per line unit), tax_id?, batch_id?, note?}]. A batch-tracked item names its
--                                 batch: BATCH_REQUIRED {line, item_id, field:'batch_id'} (PRD 05 §3: from the named batch).
--       price_credit:             amount (> 0, 2 decimals, the document currency; with tax_id the tax rule of that tax: an inclusive tax is inside
--                                 the amount), invoice_id? (else supplier_id and branch_id required). No lines, no warehouse.
--     The supplier is the invoice's (a different supplier_id = supplier_id/mismatch); an inactive supplier stays returnable (20270120000002 C).
--     The invoice must be posted (invoice_id/not_posted {status}). currency = the supplier's (= the invoice's).
--  B. Idempotency (Review Focus 2, the house pattern): p_request_id is required (request_id/required); request_hash = md5(p_return). An advisory
--     lock per (company, request id) is taken before any row lock; the same request by the same user with the same payload = the stored result
--     with replayed:true and nothing written; another user = DUPLICATE {field:'request_id'}; another payload = request_id/conflict. The unique
--     index (company_id, request_id) is the database guarantee.
--  C. Quantity (goods with an invoice): per original line, returned base quantity <= received - returned before (all returns of that line),
--     judged under the invoice row lock (FOR UPDATE, the first lock: two returns of one line queue). Refusal VALIDATION_FAILED {line,
--     field:'qty', code:'exceeds_invoiced', received, returned, returnable} (in the line's unit). R54 (private.qty_fraction_check) on every line.
--  D. Money. A line with an invoice takes its ORIGINAL-price amounts CUMULATIVELY from the original line: O = round(original X x (returned before
--     + this) / received, 2) - round(original X x returned before / received, 2), for gross, discount_amount, net and tax_amount, so without credit
--     notes the returns of a line add up to the line to the cent (a full return = the line); D2 then nets the credit notes in. A line without an invoice: gross = round(qty x unit_cost, 2), net / tax by
--     private.compute_tax (the invoice rule). total = sum(net + tax) > 0 (total/not_positive). With an invoice the returns AND credit notes of the
--     invoice together never exceed its total: {field:'total', code:'exceeds_invoice', max} (max = what is left). The rate: the invoice's
--     exchange_rate when there is one (no difference appears against the invoice), else the rate of the return date (private.current_rate at
--     private.sales_rate_at(return_date)); none = exchange_rate/missing. total_base = round(total x rate, 2).
--  D2. (review I2) Price credit notes of the invoice are netted into its later goods returns, so that the returns and credit notes of an
--     invoice reach EXACTLY its total and a full return after a credit is accepted (invoice 10 x 100, credit 100, return all 10 => 900).
--     Under the invoice lock: C = the credit notes' total (tax part Ct); what earlier returns already netted A = (their original-price value
--     - what they took), per net and tax; U = C - A (not yet netted, tax part Ut); R = the original-price value still held (the invoice's lines -
--     the original value of all earlier returns; tax part Rt); O = this return at the original price (tax part Ot). This return nets
--     Dt = round(U x O / R, 2) (all of U when O = R: the return that empties the invoice), within [0, O]; of which tax round(Ut x Ot / Rt, 2) kept
--     within [Dt - (O - Ot), min(Ot, Dt)] (a credit with another tax than the invoice's moves the split, never the total). The net part and the
--     tax part are spread over this return's lines by their net / tax, largest remainder to the cent (the Task 4 rule); a line's gross follows
--     (less its net part, and its tax part too when its tax is inclusive). A credit note after the returns is still capped by what is left (D).
--     The goods still leave stock at the current average (E, unchanged): only the supplier credit (and so the cogs difference of F) changes.
--     A return of goods the credits already brought to zero has total 0 and is refused total/not_positive (nothing is owed back).
--  E. Stock (goods, PRD 05 §3, Review Focus 3). Each line issues a 'purchase_return' move, source 'purchase_return' (this document), at the CURRENT
--     AVERAGE COST (the engine's rule for an issue; no p_cost_amount: the exact path of 20270120000004 stays reserved to the cancel of an invoice,
--     the undo of its own receipt, whose caller owns the amount). So the stock value always follows the engine (inventory = stock value) and the
--     difference between what the supplier credits and what the stock gives up is a PRICE difference posted to `cogs` (5111), decision F.
--     Before each move of a batch-tracked item the balance of that batch in the warehouse (after the earlier lines of the same return) must cover
--     the quantity, WHATEVER allow_negative_stock says: else INSUFFICIENT_BATCH_QTY {line, item_id, batch_id, warehouse_id, available, requested}
--     (quantities only). An untracked item follows O37: allow_negative_stock = false => the engine's INSUFFICIENT_STOCK {item_id, warehouse_id,
--     available, requested}; true => it posts below zero with the engine's NEGATIVE_STOCK warning (the result's warnings, with the line). The
--     goods leave the named warehouse (a transit warehouse = warehouse_id/transit). Moves of a past date are stamped at the end of that day.
--     The line records the engine's cost: cost_amount (SDG, positive = what left) and unit_cost_base = round(cost_amount / base_qty, 6).
--     Note (review): a line that carried landed costs (Task 4 extra costs) came in above its supplier price; returning it releases the item's
--     (higher) average while the supplier credits only its price, so cogs (5111) is DEBITED by the difference (F: the landed cost is not refunded).
--  F. The entry (source_type 'purchase_return', ONE per document, the entry date = the return date):
--       Dr ap, party = the supplier, in its currency at the rate of D, for total        (what the supplier owes back / no longer receives)
--       Cr inventory = the stock's amount (goods: the engine's amounts; price_credit: decision G) (SDG)
--       Cr the tax's account_in (else the tax_input key) for the tax                     (the document currency at the rate)
--       Cr (or Dr) cogs = total_base - inventory - the tax in SDG                         (the price difference, 5111; omitted when 0)
--     The engine's own entries (stock_rounding for the last units out) stay its own. One document_payments row 'credit' = total (the AP line).
--     A return never changes the original invoice (paid_amount and balance_due stay frozen). After it, when the invoice was paid, the supplier's
--     ledger balance turns to a DEBIT (he owes us): T005 Task 6 allocates it automatically, or a 'receipt' voucher with party 'supplier' takes
--     the money back (allowed since 20270120000002). The document is NOT yet an allocatable source (review I1): T005 Task 6 registers it in
--     private.settlement_sources ('purchase_return', party 'supplier') together with the direction rule, because private.allocate_settlement
--     today settles DEBITS with a supplier PAYMENT voucher and has no direction check; a purchase_return is a credit and must be consumed by the
--     automatic plan (against open invoices) or by a supplier RECEIPT, never by a payment voucher naming it.
--  G. price_credit (a supplier credit note without goods, amount only). Its net in SDG N = round(net x rate, 2) lowers the COST of the goods it is
--     about, and what has already left goes to cost of sales: with an invoice N is spread over the invoice's items by line value (largest remainder
--     to the cent, the Task 4 rule); for each item, the part the stock still holds = round(share x least(Q, kept) / kept, 2), capped at the item's
--     stock value (kept = received by the invoice - returned since; Q = the company quantity in normal warehouses; nothing when kept, Q or the
--     value is not positive). Note (review): the held share is APPROXIMATE: Q is the company quantity, which includes stock of the same item
--     received by other invoices, so least(Q, kept) / kept assumes the invoice's units are the last to go; acceptable under average cost (all units
--     of an item carry one average, so which units remain is not tracked). That part is taken off item_costs.stock_value_base and the average is recomputed (value / Q, 10 decimals) under
--     the item lock (private.lock_items, then the cost row FOR UPDATE); the rest of N goes to cogs (5111). Without an invoice everything goes to
--     cogs. The split is recorded on the document (cost_allocation [{item_id, share, inventory, cogs}], inventory_amount, cogs_amount). No stock
--     move is written (no quantity changes); last_cost_base is unchanged. Entry as F.
--  H. Dates: return_date defaults to today (company zone); not in the future (return_date/future); with an invoice not before its date
--     (return_date/before_invoice {invoice_date}); goods follow the O33 guard (private.stock_doc_date_errors, field return_date); a closed period
--     = PERIOD_CLOSED.
--  I. Lock order: the invoice row (FOR UPDATE) -> the supplier (FOR KEY SHARE) -> the warehouse (FOR KEY SHARE) -> private.lock_items (ascending)
--     -> the period -> the engine / the cost rows -> the sequence row -> the journal. Number PRT-<branch>-<n> (the sequence row is created with
--     the prefix PRT before private.next_number, which is not redefined).
--  J. Tables: branch documents (branch_id = the warehouse's, or the invoice's / the payload's for a credit note), company_id, composite keys, RLS
--     enabled and forced, the audit trigger, a select-only grant, no write grant; rows never change (private.document_payments_guard). Who reads:
--     the branch scope AND inventory.cost.view (q8) AND one of purchases.return.post, purchases.invoice.post, purchases.order.create; lines with
--     their document. Audit purchase_return_post.
--  K. Result {id, number, kind, status, branch_id, warehouse_id, supplier_id, original_invoice_id, return_date, currency, exchange_rate,
--     supplier_ref, subtotal, discount_total, tax_total, total, total_base, inventory_amount, cogs_amount, entry_id, cost_allocation, lines:[{line_id,
--     line_no, original_line_id, item_id, unit_id, qty, base_qty, unit_cost, net, tax_amount, line_total, batch_id, cost_amount, unit_cost_base}],
--     payments, warnings} (+ replayed:true). Every figure is cost and the caller holds inventory.cost.view (A).
set local lock_timeout = '5s';

-- ================================================================ tables (decision J)
create table public.purchase_returns (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete restrict,
  branch_id           uuid not null,
  warehouse_id        uuid,                                                   -- goods only: the warehouse the goods left
  supplier_id         uuid not null,
  original_invoice_id uuid,                                                   -- null = without an invoice (purchase_invoice_cancel reads this column)
  kind                text not null check (kind in ('goods', 'price_credit')),
  number              text not null,
  return_date         date not null,
  currency            text not null check (currency in ('SDG', 'USD')),
  exchange_rate       numeric(20, 8) not null check (exchange_rate > 0),
  supplier_ref        text check (supplier_ref is null or (btrim(supplier_ref) <> '' and char_length(supplier_ref) <= 60)),
  tax_id              uuid,                                                   -- price_credit only
  subtotal            numeric(20, 2) not null check (subtotal >= 0),
  discount_total      numeric(20, 2) not null default 0 check (discount_total >= 0),
  tax_total           numeric(20, 2) not null default 0 check (tax_total >= 0),
  total               numeric(20, 2) not null check (total > 0),
  total_base          numeric(20, 2) not null check (total_base > 0),
  inventory_amount    numeric(20, 2) not null default 0 check (inventory_amount >= 0),   -- SDG: what the stock gave up
  cogs_amount         numeric(20, 2) not null default 0,                                  -- SDG: + credited to cogs, - debited
  cost_allocation     jsonb,                                                  -- price_credit: [{item_id, share, inventory, cogs}]
  status              text not null default 'posted' check (status = 'posted'),
  notes               text check (notes is null or char_length(notes) <= 400),
  request_id          uuid not null,
  request_hash        text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  journal_entry_id    uuid not null,
  created_at          timestamptz not null default now(),
  created_by          uuid,
  unique (company_id, id),
  unique (company_id, number),
  check ((kind = 'goods') = (warehouse_id is not null)),
  check (kind = 'price_credit' or tax_id is null),
  check (currency <> 'SDG' or exchange_rate = 1),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, supplier_id) references public.suppliers (company_id, id) on delete restrict,
  foreign key (company_id, original_invoice_id) references public.purchase_invoices (company_id, id) on delete restrict,
  foreign key (company_id, tax_id) references public.taxes (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index purchase_returns_request_uq on public.purchase_returns (company_id, request_id);
create index purchase_returns_branch_idx on public.purchase_returns (company_id, branch_id, return_date desc);
create index purchase_returns_warehouse_idx on public.purchase_returns (company_id, warehouse_id);
create index purchase_returns_supplier_idx on public.purchase_returns (company_id, supplier_id);
create index purchase_returns_invoice_idx on public.purchase_returns (company_id, original_invoice_id);
create index purchase_returns_tax_idx on public.purchase_returns (company_id, tax_id);
create index purchase_returns_entry_idx on public.purchase_returns (company_id, journal_entry_id);

create table public.purchase_return_lines (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid not null references public.companies (id) on delete restrict,
  return_id        uuid not null,
  line_no          int not null check (line_no between 1 and 200),
  original_line_id uuid,                                                      -- null = without an invoice
  item_id          uuid not null,
  unit_id          uuid not null,
  qty              numeric(20, 6) not null check (qty > 0),
  factor           numeric(20, 6) not null check (factor > 0),
  base_qty         numeric(20, 6) not null check (base_qty > 0),
  unit_cost        numeric(20, 4) not null check (unit_cost >= 0),            -- document currency, per line unit
  discount         numeric(9, 6) not null default 0 check (discount >= 0 and discount < 1),
  tax_id           uuid,
  tax_rate         numeric(7, 4),
  tax_inclusive    boolean,
  gross            numeric(20, 2) not null check (gross >= 0),
  discount_amount  numeric(20, 2) not null default 0 check (discount_amount >= 0),
  net              numeric(20, 2) not null check (net >= 0),
  tax_amount       numeric(20, 2) not null default 0 check (tax_amount >= 0),
  line_total       numeric(20, 2) not null check (line_total >= 0),
  batch_id         uuid,
  cost_amount      numeric(20, 2) not null,                                   -- SDG, the engine's amount (positive = what left)
  unit_cost_base   numeric(26, 6) not null,                                   -- SDG per base unit = cost_amount / base_qty
  note             text check (note is null or char_length(note) <= 400),
  unique (company_id, id),
  unique (company_id, return_id, line_no),
  check (line_total = net + tax_amount),
  check ((tax_id is null) = (tax_rate is null) and (tax_id is null) = (tax_inclusive is null)),
  foreign key (company_id, return_id) references public.purchase_returns (company_id, id) on delete restrict,
  foreign key (company_id, original_line_id) references public.purchase_invoice_lines (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, unit_id) references public.item_units (company_id, item_id, unit_id) on delete restrict,
  foreign key (company_id, tax_id) references public.taxes (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict
);
create index purchase_return_lines_original_idx on public.purchase_return_lines (company_id, original_line_id);
create index purchase_return_lines_item_idx on public.purchase_return_lines (company_id, item_id);
create index purchase_return_lines_unit_idx on public.purchase_return_lines (company_id, item_id, unit_id);
create index purchase_return_lines_tax_idx on public.purchase_return_lines (company_id, tax_id);
create index purchase_return_lines_batch_idx on public.purchase_return_lines (company_id, item_id, batch_id);

alter table public.purchase_returns enable row level security;
alter table public.purchase_returns force row level security;
alter table public.purchase_return_lines enable row level security;
alter table public.purchase_return_lines force row level security;
revoke all on public.purchase_returns, public.purchase_return_lines from public, anon, authenticated;
grant select on public.purchase_returns, public.purchase_return_lines to authenticated;
create policy purchase_returns_select on public.purchase_returns for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and (select private.has_permission(company_id, 'inventory.cost.view'))   -- q8: a purchase document is cost
         and ((select private.has_permission(company_id, 'purchases.return.post'))
              or (select private.has_permission(company_id, 'purchases.invoice.post'))
              or (select private.has_permission(company_id, 'purchases.order.create'))));
create policy purchase_return_lines_select on public.purchase_return_lines for select to authenticated
  using (exists (select 1 from public.purchase_returns r where r.company_id = purchase_return_lines.company_id and r.id = purchase_return_lines.return_id));
create trigger audit_purchase_returns after insert or update or delete on public.purchase_returns
  for each row execute function private.audit_trigger();
create trigger audit_purchase_return_lines after insert or update or delete on public.purchase_return_lines
  for each row execute function private.audit_trigger();
-- rows never change (the guard names the table it guards)
create trigger purchase_returns_guard before update or delete on public.purchase_returns
  for each row execute function private.document_payments_guard();
create trigger purchase_return_lines_guard before update or delete on public.purchase_return_lines
  for each row execute function private.document_payments_guard();

-- ================================================================ purchase_return_post (decisions A-K)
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
      v_wh_id := coalesce((p_return ->> 'warehouse_id')::uuid, v_inv.warehouse_id);
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_wh_id for key share;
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
revoke execute on function public.purchase_return_post(uuid, jsonb, uuid) from public, anon;
grant execute on function public.purchase_return_post(uuid, jsonb, uuid) to authenticated;
