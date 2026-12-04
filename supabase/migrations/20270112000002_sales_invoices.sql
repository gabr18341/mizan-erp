-- T004 Task 2: sales invoices, quotes and payments, the DATABASE half (PRD 04 §3-4, TRD 02 §3, TRD 03 §6 / §11).
-- New: tables sales_quotes, sales_quote_lines, sales_invoices, sales_invoice_lines, sales_invoice_line_batches, document_payments; the settlement view
-- private.settlement_sales_invoices (registered as document type 'sales_invoice'); RPCs sales_invoice_save_draft, sales_invoice_post,
-- sales_invoice_cancel, sales_quote_save, sales_quote_to_invoice; the private helpers private.sales_doc_lines (the line / tax / discount / list-price
-- arithmetic shared by invoices and quotes) and private.sales_rate_at (the instant whose USD rate applies to a document date). Redefined (same
-- signatures, grants kept): private.check_credit (overdue follows the invoices' due dates; reversed postings are ignored),
-- item_upsert and warehouse_upsert (a draft sales invoice is an OPEN DOCUMENT: it holds its items and its warehouse). No permission is added:
-- sales.invoice.create (prepare, quotes too), sales.invoice.post, sales.invoice.cancel, sales.credit.override and sales.discount.approve exist.
-- Decisions:
--  A. Lifecycle: draft -> posted -> cancelled, or draft -> cancelled. Every transition is a status-conditional UPDATE under the document's row lock;
--     zero rows => DOCUMENT_NOT_DRAFT {status} (a second post of one draft moves the stock once). The number INV-<branch>-<n> is taken at POST
--     (gapless: a draft or a failed post consumes none); a draft shows no number. A posted invoice is immutable (guard trigger); cancelling reverses it.
--  B. Payload of sales_invoice_save_draft {id?, request_id?, branch_id?, warehouse_id?, customer_id?, invoice_date?, due_date?, price_list_id?, currency?,
--     discount?, notes?, lines:[{item_id, item_unit_id?, qty, unit_price, discount?, tax_id?, batch_id?, weight_from_barcode?}],
--     payments:[{method, amount, currency, cash_account_id?, reference?, attachment_path?}]}. The branch is the warehouse's branch (branch_id alone
--     = that branch's default sales warehouse); customer absent = the company's cash customer; currency = the customer's (a different value is
--     currency/mismatch). The payments of a draft are kept as JSON (draft_payments) and judged at post, like the allocations of a voucher draft.
--  C. Arithmetic (private.sales_doc_lines): gross = round_money(qty x unit_price); the line discount is an amount <= gross; the invoice discount is an
--     amount spread over the lines by the largest-remainder method on (gross - line discount) in cents; the taxable amount (gross - discounts) goes to
--     private.compute_tax with the line's tax (the item's tax, ruling S22; a different tax_id is refused): exclusive tax is added, inclusive tax is
--     inside. total = sum(line_total); subtotal = sum(gross); discount_total = line discounts + invoice discount. Revenue is credited gross (net of tax) and the
--     explicit discounts are debited to sales_discount (decision O34, see sales_invoice_post). USD documents use the same 2-decimal arithmetic in dollars.
--  D. Currency: the invoice currency is the customer's. A USD invoice takes the USD rate in force on the invoice date (the latest rate on or before the
--     end of that day; the post instant for a document of today or of a day before the first rate) (exchange_rate), total_base =
--     round_money(total x rate); an SDG invoice has rate 1. Its journal lines are USD lines at that explicit rate (the engine adds the rounding line).
--  E. Payments (decision of the brief, exact): method cash | bank | credit | cash_usd. cash / bank: payment currency = invoice currency = the box currency;
--     credit: the receivable (customer, not the cash customer), one row; cash_usd: SDG invoices only, the box is a USD cash box, `amount` is the
--     dollars handed over: T = round_money(USD x rate) covers what the other payments leave (R = total - the others); change = round_to_step(T - R,
--     companies.settings.price_rounding_step) (no step => round_money) is paid out of the branch's SDG cash box; the difference d = T - change - R
--     goes to `rounding` (Cr when the shop gains, Dr when it gives). The payments must cover the total exactly (payments/sum_mismatch {total, paid}).
--     Change is paid out of CASH tendered only: never beside a credit portion (payments/change_with_credit), never when the dollars are not needed or
--     when the change reaches the whole dollar tender (payments/overtender {line}); the non-dollar methods never exceed the total. The dollars enter the
--     dollar box and the change leaves the branch's SDG cash box.
--     paid_amount = total - credit, balance_due = credit; the receivable line carries party_type 'customer' + party_id.
--  F. Two entries: the revenue / receivable / payment entry (source_type 'sales_invoice') and the COST entry (source_type 'sales_invoice_cogs': Dr cogs
--     / Cr inventory by exactly the engine's cost amounts). The cost entry sits on cost-sensitive accounts, so it is hidden from members without
--     inventory.cost.view (R20); no cost figure is returned to them. Cancel reverses both (reverse_journal) and returns the stock with 'sale_return'
--     moves at the exact original cost amounts.
--  G. Approvals (approval_request_v2, context {type:'sales_invoice', id, reason}). The discount of a line is its EFFECTIVE percentage against the list
--     price frozen at save (L): 1 - line net / net of (list_price x qty), both NET OF TAX (S22), line and invoice discount together (a price
--     above the list is never a discount; no list price = measured against the line's own gross). Above branches.settings.max_discount_pct (absent,
--     malformed or above 100 = 0: any discount needs approval, provisional ruling S19) it needs sales.discount.approve: the caller's own (O35: a holder - owner, branch_manager as seeded - posts his own invoice with any discount, approved_by = himself, audit self_approved_discount / self_approved_credit, true when the caller approved himself), or a token
--     of that permission (APPROVAL_REQUIRED {reason:'discount', max_discount_pct, effective_pct, context} otherwise); a credit portion that the credit
--     check refuses needs sales.credit.override: the caller's own, or a token (CREDIT_LIMIT_EXCEEDED {limit, balance, new_amount, overdue, context}).
--     A token is bound to the FIGURES and the draft's version: the context's reason is 'discount:<max effective pct, 4 decimals>:<total>:<version>' or
--     'credit:<credit amount>:<total>:<version>' (version = the draft's updated_at in microseconds, set by every save); the refusal returns the exact
--     context to request the token with. A draft changed after the request no longer matches: INVALID_APPROVER. p_approval {token} serves the single
--     unmet need; with both unmet {discount_token, credit_token}. approved_by = the member who approved (the credit approver when both).
--  L. List price (ruling S18; S21: the customer's default list, another list needs pos.price.override): resolved at SAVE per line (branch price, else the list's price, same source as item_lookup; USD item on an SDG invoice
--     = round_to_step(price x rate, step)) and stored in list_price; a unit_price different from it (or any price when there is none) needs
--     pos.price.override (unit_price/not_list_price {list_price}). Post does NOT re-resolve it: the saved price is the price the sale was approved on
--     (PRICE_RATE_CHANGED {saved_rate, current_rate} warns when a converted price was resolved at another rate than the one in force at post).
--  H. Customer: active and open to the invoice's branch (customer_id/inactive | branch_not_allowed); when the invoice has a credit portion the row
--     is locked FOR NO KEY UPDATE before private.check_credit (two credit sales of one customer queue; cash sales never wait on it).
--  I. Stock: only stock items move (a service item does not); a stopped warehouse is refused (warehouse_id/inactive); R54 per line; allow_negative_stock
--     = false => INSUFFICIENT_STOCK and nothing is written, else the NEGATIVE_STOCK warning. A back-dated invoice (invoice_date before today in the
--     company's zone) is refused per line on or before the day of a posted count of the item in the warehouse, and before its opening stock
--     (private.stock_doc_date_errors, field renamed invoice_date), its moves are stamped at the end of that day minus a microsecond and its
--     entries carry the invoice date; cost and balance are the current ones. A date after today is refused (invoice_date/future); the period must
--     be open (PERIOD_CLOSED).
--  J. Lock order: the document row -> the customer (credit) -> private.lock_items (ascending) -> the period -> the engine -> the sequence rows ->
--     the journal. A draft save reads the warehouse, customer and items FOR KEY SHARE.
--  K. Quotes: draft | sent | accepted | rejected | converted; no stock, no entry; numbered QUOTE-<branch>-<n> at creation; editable while draft or sent;
--     sales_quote_to_invoice makes a draft invoice (the branch's default sales warehouse) and marks the quote converted (once).
set local lock_timeout = '5s';

-- ================================================================ tables
create table public.sales_quotes (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  number            text not null,
  customer_id       uuid not null,
  quote_date        date not null,
  valid_until       date,
  currency          text not null check (currency in ('SDG', 'USD')),
  price_list_id     uuid,
  price_rate        numeric(20, 8) check (price_rate > 0),                  -- the USD rate the converted list prices were resolved at (null = no price needed a rate); frozen at save
  status            text not null default 'draft' check (status in ('draft', 'sent', 'accepted', 'rejected', 'converted')),
  invoice_discount  numeric(20, 2) not null default 0 check (invoice_discount >= 0),
  subtotal          numeric(20, 2) not null check (subtotal >= 0),
  discount_total    numeric(20, 2) not null check (discount_total >= 0),
  tax_total         numeric(20, 2) not null check (tax_total >= 0),
  total             numeric(20, 2) not null check (total >= 0),
  notes             text check (notes is null or char_length(notes) <= 400),
  client_request_id uuid,
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  unique (company_id, id),
  unique (company_id, number),
  check (valid_until is null or valid_until >= quote_date),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, customer_id) references public.customers (company_id, id) on delete restrict,
  foreign key (company_id, price_list_id) references public.price_lists (company_id, id) on delete restrict
);
create index sales_quotes_branch_idx on public.sales_quotes (company_id, branch_id, quote_date desc);
create index sales_quotes_customer_idx on public.sales_quotes (company_id, customer_id);
create index sales_quotes_price_list_idx on public.sales_quotes (company_id, price_list_id);
create unique index sales_quotes_request_uq on public.sales_quotes (company_id, client_request_id) where client_request_id is not null;

create table public.sales_quote_lines (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  quote_id       uuid not null,
  line_no        int not null check (line_no >= 1),
  item_id        uuid not null,
  item_unit_id   uuid not null,
  qty            numeric(20, 6) not null check (qty > 0),
  factor         numeric(20, 6) not null check (factor > 0),
  base_qty       numeric(20, 6) not null check (base_qty > 0),
  unit_price     numeric(20, 4) not null check (unit_price >= 0),
  list_price     numeric(20, 4) check (list_price >= 0),                 -- the list price resolved at SAVE (null = the item has no list price); frozen, post does not re-resolve it
  gross          numeric(20, 2) not null check (gross >= 0),
  discount       numeric(20, 2) not null default 0 check (discount >= 0),
  header_discount numeric(20, 2) not null default 0 check (header_discount >= 0),
  tax_id         uuid,
  tax_rate       numeric(7, 4),
  tax_inclusive  boolean,
  net            numeric(20, 2) not null check (net >= 0),
  tax_amount     numeric(20, 2) not null check (tax_amount >= 0),
  line_total     numeric(20, 2) not null check (line_total >= 0),
  unique (company_id, id),
  unique (company_id, quote_id, line_no),
  foreign key (company_id, quote_id) references public.sales_quotes (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, item_unit_id) references public.item_units (company_id, item_id, id) on delete restrict,
  foreign key (company_id, tax_id) references public.taxes (company_id, id) on delete restrict
);
create index sales_quote_lines_item_idx on public.sales_quote_lines (company_id, item_id);
create index sales_quote_lines_unit_idx on public.sales_quote_lines (company_id, item_id, item_unit_id);
create index sales_quote_lines_tax_idx on public.sales_quote_lines (company_id, tax_id);

create table public.sales_invoices (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  warehouse_id      uuid not null,
  number            text,
  invoice_date      date,
  due_date          date,
  customer_id       uuid not null,
  price_list_id     uuid,
  currency          text not null check (currency in ('SDG', 'USD')),
  price_rate        numeric(20, 8) check (price_rate > 0),                  -- the USD rate the converted list prices were resolved at (null = no price needed a rate); frozen at save
  exchange_rate     numeric(20, 8) check (exchange_rate > 0),
  invoice_discount  numeric(20, 2) not null default 0 check (invoice_discount >= 0),
  subtotal          numeric(20, 2) not null default 0 check (subtotal >= 0),
  discount_total    numeric(20, 2) not null default 0 check (discount_total >= 0),
  tax_total         numeric(20, 2) not null default 0 check (tax_total >= 0),
  total             numeric(20, 2) not null default 0 check (total >= 0),
  total_base        numeric(20, 2) check (total_base >= 0),
  paid_amount       numeric(20, 2) not null default 0 check (paid_amount >= 0),
  balance_due       numeric(20, 2) not null default 0 check (balance_due >= 0),
  change_amount     numeric(20, 2) not null default 0 check (change_amount >= 0),     -- SDG handed back against a dollar payment
  status            text not null default 'draft' check (status in ('draft', 'posted', 'cancelled')),
  origin            text not null default 'backoffice' check (origin in ('backoffice', 'pos')),
  quote_id          uuid,
  draft_payments    jsonb,
  notes             text check (notes is null or char_length(notes) <= 400),
  client_request_id uuid,
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  approved_by       uuid,                                                           -- the member who approved a discount / credit exception
  journal_entry_id  uuid,
  cogs_entry_id     uuid,
  posted_at         timestamptz,
  posted_by         uuid,
  cancelled_at      timestamptz,
  cancelled_by      uuid,
  cancel_reason     text check (cancel_reason is null or char_length(cancel_reason) <= 400),
  reversal_entry_id uuid,
  cogs_reversal_entry_id uuid,
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  unique (company_id, id),
  check (status in ('draft', 'cancelled') or (number is not null and invoice_date is not null and exchange_rate is not null and total_base is not null
                              and journal_entry_id is not null and posted_at is not null)),
  check (status = 'draft' or draft_payments is null),
  check (status <> 'posted' or paid_amount + balance_due = total),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, customer_id) references public.customers (company_id, id) on delete restrict,
  foreign key (company_id, price_list_id) references public.price_lists (company_id, id) on delete restrict,
  foreign key (company_id, quote_id) references public.sales_quotes (company_id, id) on delete restrict,
  foreign key (company_id, approved_by) references public.company_members (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, cogs_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, cogs_reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index sales_invoices_number_uq on public.sales_invoices (company_id, number) where number is not null;
create unique index sales_invoices_request_uq on public.sales_invoices (company_id, client_request_id) where client_request_id is not null;
create unique index sales_invoices_quote_uq on public.sales_invoices (company_id, quote_id);   -- null quote_id = no quote (nulls are distinct)
create index sales_invoices_branch_idx on public.sales_invoices (company_id, branch_id, invoice_date desc);
create index sales_invoices_warehouse_idx on public.sales_invoices (company_id, warehouse_id);
create index sales_invoices_customer_idx on public.sales_invoices (company_id, customer_id, status);
create index sales_invoices_price_list_idx on public.sales_invoices (company_id, price_list_id);
create index sales_invoices_approved_idx on public.sales_invoices (company_id, approved_by);
create index sales_invoices_open_idx on public.sales_invoices (company_id, customer_id) where status = 'posted' and balance_due > 0;   -- check_credit: the unsettled candidates
create index sales_invoices_entry_idx on public.sales_invoices (company_id, journal_entry_id);
create index sales_invoices_cogs_entry_idx on public.sales_invoices (company_id, cogs_entry_id);
create index sales_invoices_reversal_idx on public.sales_invoices (company_id, reversal_entry_id);
create index sales_invoices_cogs_reversal_idx on public.sales_invoices (company_id, cogs_reversal_entry_id);

create table public.sales_invoice_lines (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  invoice_id     uuid not null,
  line_no        int not null check (line_no >= 1),
  item_id        uuid not null,
  item_unit_id   uuid not null,
  qty            numeric(20, 6) not null check (qty > 0),
  factor         numeric(20, 6) not null check (factor > 0),
  base_qty       numeric(20, 6) not null check (base_qty > 0),
  unit_price     numeric(20, 4) not null check (unit_price >= 0),
  list_price     numeric(20, 4) check (list_price >= 0),                 -- the list price resolved at SAVE (null = the item has no list price); frozen, post does not re-resolve it
  gross          numeric(20, 2) not null check (gross >= 0),
  discount       numeric(20, 2) not null default 0 check (discount >= 0),
  header_discount numeric(20, 2) not null default 0 check (header_discount >= 0),
  tax_id         uuid,
  tax_rate       numeric(7, 4),
  tax_inclusive  boolean,
  net            numeric(20, 2) not null check (net >= 0),
  tax_amount     numeric(20, 2) not null check (tax_amount >= 0),
  line_total     numeric(20, 2) not null check (line_total >= 0),
  batch_id       uuid,                                    -- the batch the user named (null = FEFO at post, or an untracked item)
  weight_from_barcode boolean not null default false,
  unique (company_id, id),
  unique (company_id, invoice_id, line_no),
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, item_unit_id) references public.item_units (company_id, item_id, id) on delete restrict,
  foreign key (company_id, tax_id) references public.taxes (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict
);
create index sales_invoice_lines_item_idx on public.sales_invoice_lines (company_id, item_id);
create index sales_invoice_lines_unit_idx on public.sales_invoice_lines (company_id, item_id, item_unit_id);
create index sales_invoice_lines_tax_idx on public.sales_invoice_lines (company_id, tax_id);
create index sales_invoice_lines_batch_idx on public.sales_invoice_lines (company_id, item_id, batch_id);

create table public.sales_invoice_line_batches (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  invoice_id uuid not null,
  line_id    uuid not null,
  item_id    uuid not null,
  batch_id   uuid not null,
  base_qty   numeric(20, 6) not null check (base_qty > 0),
  unique (company_id, line_id, batch_id),
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.sales_invoice_lines (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict
);
create index sales_invoice_line_batches_invoice_idx on public.sales_invoice_line_batches (company_id, invoice_id);
create index sales_invoice_line_batches_batch_idx on public.sales_invoice_line_batches (company_id, item_id, batch_id);

-- the payments of a document (the table serves the other sales / purchase documents of later tasks through document_type); rows are written by the
-- posting RPC only and never change
create table public.document_payments (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  branch_id       uuid not null,
  document_type   text not null check (document_type in ('sales_invoice', 'sales_return', 'purchase_invoice', 'purchase_return')),
  document_id     uuid not null,
  line_no         int not null check (line_no >= 1),
  method          text not null check (method in ('cash', 'bank', 'credit', 'cash_usd')),
  cash_account_id uuid,
  currency        text not null check (currency in ('SDG', 'USD')),
  amount          numeric(20, 2) not null check (amount > 0),                 -- in `currency`
  rate            numeric(20, 8) not null check (rate > 0),
  amount_base     numeric(20, 2) not null check (amount_base > 0),
  change_amount   numeric(20, 2) not null default 0 check (change_amount >= 0),   -- SDG handed back (cash_usd)
  reference       text check (reference is null or char_length(reference) <= 120),
  attachment_path text check (attachment_path is null or char_length(attachment_path) <= 500),
  created_at      timestamptz not null default now(),
  created_by      uuid,
  unique (company_id, document_type, document_id, line_no),
  check ((method = 'credit') = (cash_account_id is null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, cash_account_id) references public.cash_accounts (company_id, id) on delete restrict
);
create index document_payments_branch_idx on public.document_payments (company_id, branch_id);
create index document_payments_cash_idx on public.document_payments (company_id, cash_account_id);

-- ================================================================ RLS, grants, audit
do $mzsi_rls$
declare t text;
begin
  foreach t in array array['sales_quotes', 'sales_quote_lines', 'sales_invoices', 'sales_invoice_lines', 'sales_invoice_line_batches', 'document_payments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()', 'audit_' || t, t);
  end loop;
end $mzsi_rls$;

-- who reads sales documents: the branch scope AND a permission that works with them (the cashier of the POS included; cost is not in these tables)
create policy sales_quotes_select on public.sales_quotes for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'sales.invoice.create')) or (select private.has_permission(company_id, 'sales.invoice.post'))
              or (select private.has_permission(company_id, 'pos.use')) or (select private.has_permission(company_id, 'reports.profit.view'))));
create policy sales_invoices_select on public.sales_invoices for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'sales.invoice.create')) or (select private.has_permission(company_id, 'sales.invoice.post'))
              or (select private.has_permission(company_id, 'sales.invoice.cancel')) or (select private.has_permission(company_id, 'sales.receipt.post'))
              or (select private.has_permission(company_id, 'pos.use')) or (select private.has_permission(company_id, 'reports.profit.view'))));
create policy sales_quote_lines_select on public.sales_quote_lines for select to authenticated
  using (exists (select 1 from public.sales_quotes q where q.company_id = sales_quote_lines.company_id and q.id = sales_quote_lines.quote_id));
create policy sales_invoice_lines_select on public.sales_invoice_lines for select to authenticated
  using (exists (select 1 from public.sales_invoices i where i.company_id = sales_invoice_lines.company_id and i.id = sales_invoice_lines.invoice_id));
create policy sales_invoice_line_batches_select on public.sales_invoice_line_batches for select to authenticated
  using (exists (select 1 from public.sales_invoices i where i.company_id = sales_invoice_line_batches.company_id and i.id = sales_invoice_line_batches.invoice_id));
create policy document_payments_select on public.document_payments for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'sales.invoice.create')) or (select private.has_permission(company_id, 'sales.invoice.post'))
              or (select private.has_permission(company_id, 'sales.invoice.cancel')) or (select private.has_permission(company_id, 'sales.receipt.post'))
              or (select private.has_permission(company_id, 'pos.use')) or (select private.has_permission(company_id, 'reports.profit.view'))));

-- ================================================================ guards: a posted document never changes
-- sales_invoices: a draft changes and is deleted freely; a posted one may only become 'cancelled' (the cancel columns and the update stamp change);
-- a cancelled one is final. Lines, line batches: change only while the invoice is a draft. Payments: never change. Quotes: a converted quote is final;
-- quote lines change only while the quote is a draft or sent.
create or replace function private.sales_doc_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  v_status text;
begin
  if tg_table_name = 'sales_invoices' then
    if old.status = 'draft' then
      return case when tg_op = 'DELETE' then old else new end;
    end if;
    if tg_op = 'UPDATE' and old.status = 'posted' and new.status = 'cancelled'
       and (to_jsonb(new) - array['status', 'cancel_reason', 'cancelled_at', 'cancelled_by', 'reversal_entry_id', 'cogs_reversal_entry_id', 'updated_at', 'updated_by'])
           = (to_jsonb(old) - array['status', 'cancel_reason', 'cancelled_at', 'cancelled_by', 'reversal_entry_id', 'cogs_reversal_entry_id', 'updated_at', 'updated_by']) then
      return new;
    end if;
  elsif tg_table_name in ('sales_invoice_lines', 'sales_invoice_line_batches') then
    select i.status into v_status from public.sales_invoices i where i.company_id = old.company_id and i.id = old.invoice_id;
    if v_status = 'draft' or v_status is null then
      return case when tg_op = 'DELETE' then old else new end;
    end if;
  elsif tg_table_name = 'sales_quotes' then
    if old.status <> 'converted' then
      return case when tg_op = 'DELETE' then old else new end;
    end if;
  elsif tg_table_name = 'sales_quote_lines' then
    select q.status into v_status from public.sales_quotes q where q.company_id = old.company_id and q.id = old.quote_id;
    if v_status in ('draft', 'sent') or v_status is null then
      return case when tg_op = 'DELETE' then old else new end;
    end if;
  end if;
  raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
    detail = jsonb_build_object('table', tg_table_name, 'reason', 'posted_is_immutable')::text;
end $$;
revoke execute on function private.sales_doc_guard() from public, anon, authenticated;
create trigger sales_invoices_guard before update or delete on public.sales_invoices for each row execute function private.sales_doc_guard();
create trigger sales_invoice_lines_guard before update or delete on public.sales_invoice_lines for each row execute function private.sales_doc_guard();
create trigger sales_invoice_line_batches_guard before update or delete on public.sales_invoice_line_batches for each row execute function private.sales_doc_guard();
create trigger sales_quotes_guard before update or delete on public.sales_quotes for each row execute function private.sales_doc_guard();
create trigger sales_quote_lines_guard before update or delete on public.sales_quote_lines for each row execute function private.sales_doc_guard();
create or replace function private.document_payments_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('table', 'document_payments', 'reason', 'posted_is_immutable')::text;
end $$;
revoke execute on function private.document_payments_guard() from public, anon, authenticated;
create trigger document_payments_guard before update or delete on public.document_payments for each row execute function private.document_payments_guard();

-- ================================================================ settlement registry
-- Receipts (voucher_post) settle a posted sales invoice: the credit portion (balance_due) is what may be allocated; the view meets the contract of
-- private.settlement_sources (id, company_id, party_id, currency, exchange_rate, total, is_open).
create view private.settlement_sales_invoices with (security_invoker = true) as
  select i.id, i.company_id, i.customer_id as party_id, i.currency, i.exchange_rate, i.balance_due as total, (i.status = 'posted') as is_open
    from public.sales_invoices i;
revoke all on private.settlement_sales_invoices from public, anon, authenticated;
insert into private.settlement_sources (document_type, relation, party_type)
values ('sales_invoice', 'private.settlement_sales_invoices'::regclass, 'customer')
on conflict (document_type) do update set relation = excluded.relation, party_type = excluded.party_type;

-- ================================================================ private.sales_rate_at
-- The instant whose USD rate applies to a sales document of date p_date (null = today): now for a document of today, else the END of that day in the
-- company zone when the company had a rate by then (the latest rate on or before the date), else now (a day before the first rate). The caller reads
-- private.current_rate / rate_age_minutes at this instant. One helper because the save, the quote and the post must agree on it. Not security
-- definer, no grants (only the definer RPCs below call it).
create or replace function private.sales_rate_at(p_company uuid, p_date date)
returns timestamptz
language plpgsql set search_path = ''   -- VOLATILE: reads clock_timestamp()
as $mzsra$
declare
  v_tz text;
  v_end timestamptz;
begin
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company;
  if p_date is null or p_date >= (now() at time zone v_tz)::date then
    return clock_timestamp();
  end if;
  v_end := ((p_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond';
  if exists (select 1 from public.exchange_rates x where x.company_id = p_company and x.currency = 'USD' and x.effective_at <= v_end) then
    return v_end;
  end if;
  return clock_timestamp();
end $mzsra$;
revoke all on function private.sales_rate_at(uuid, date) from public, anon, authenticated;

-- ================================================================ private.check_credit (latest earlier body: 20270112000001)
-- Same signature and result {ok, limit, balance, overdue}. THE OPEN-AMOUNT RULE (one source, documented for Task 4 receipts): a posted invoice's paid_amount and
-- balance_due are FROZEN at post (the guard forbids any later change; balance_due = the credit portion, paid_amount = the rest). What is still owed on invoice i
-- is  open(i) = balance_due(i) - private.document_allocated(i)  (the posted vouchers' explicit allocations); a receipt therefore only writes
-- voucher_allocations and NEVER touches paid_amount / balance_due.
-- THE OVERDUE RULE (round 3): the customer's open DEBITS of every kind form ONE list - the posted invoices (amount open(i), due date = the invoice's own, else
-- invoice date + payment_terms_days) and the non-invoice ledger debits (opening balances, manual entries, refunds / payment vouchers to the customer: each debit
-- line, due date = entry date + payment_terms_days, the Task 1 rule; null terms = never overdue) - ordered by due date, date, id. The CREDITS ON ACCOUNT U are
-- every credit line of the customer's ledger (customer currency) of a posted entry that is not an invoice entry and not a reversal (receipt vouchers, manual
-- credits, later returns), MINUS the explicit allocations already applied to invoices (they reduced their own invoice first); U is applied down that single
-- list oldest first. The customer is overdue when some item keeps an amount > 0 with its due date before today in the company zone. (Entries reversed by a
-- cancel are status 'reversed' and their reversal is a 'reversal' entry: both out, so a cancelled voucher or invoice neither counts nor hides a debt.) The
-- invoice part reads the partial index sales_invoices_open_idx (posted, balance_due > 0); there is no per-invoice function call.
create or replace function private.check_credit(p_company uuid, p_customer uuid, p_new_amount numeric)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_c public.customers%rowtype;
  v_bal numeric;
  v_today date;
  v_over boolean := false;
begin
  if p_new_amount is null or p_new_amount < 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'amount', 'code', 'invalid')))::text;
  end if;
  select * into v_c from public.customers c where c.company_id = p_company and c.id = p_customer;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_bal := private.customer_balance(p_company, p_customer);
  if v_c.is_cash_customer then
    return jsonb_build_object('ok', true, 'limit', null, 'balance', v_bal, 'overdue', false);
  end if;
  if v_bal > 0 then
    select (now() at time zone co.timezone)::date into v_today from public.companies co where co.id = p_company;
    -- ONE oldest-first pass over ALL the customer's open debits (invoices and non-invoice ledger debits together). Each invoice is first reduced by its own
    -- explicit allocations; the credits on account that remain (U, see the header) are then applied down the single list ordered by due date, date, id.
    with inv as (
      select i.id, i.balance_due, i.invoice_date, coalesce(i.due_date, i.invoice_date + v_c.payment_terms_days) as due
        from public.sales_invoices i
       where i.company_id = p_company and i.customer_id = p_customer and i.status = 'posted' and i.balance_due > 0),
    al as (
      select a.document_id, sum(a.amount) as amt
        from public.voucher_allocations a
        join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
       where a.company_id = p_company and a.document_type = 'sales_invoice' and v.status = 'posted'
         and a.document_id in (select id from inv)
       group by a.document_id),
    led as (
      select l.id, l.entry_date,
             case when v_c.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as d,
             case when v_c.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as c
        from public.journal_lines l
        join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
       where l.company_id = p_company and l.party_type = 'customer' and l.party_id = p_customer
         and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')),
    itm as (
      select greatest(inv.balance_due - coalesce(al.amt, 0), 0) as amt, inv.due, inv.invoice_date as dt, inv.id
        from inv left join al on al.document_id = inv.id
      union all
      select led.d, led.entry_date + v_c.payment_terms_days, led.entry_date, led.id from led where led.d > 0),
    cr as (
      select greatest((select coalesce(sum(led.c), 0) from led) - (select coalesce(sum(al.amt), 0) from al), 0) as u),
    ow as (
      select itm.due, greatest(itm.amt - greatest((select u from cr) - coalesce(sum(itm.amt) over (order by itm.due nulls last, itm.dt, itm.id
                                                                                                  rows between unbounded preceding and 1 preceding), 0), 0), 0) as owed
        from itm where itm.amt > 0)
    select coalesce(bool_or(owed > 0 and due < v_today), false) into v_over from ow;
  end if;
  return jsonb_build_object(
    'ok', not v_over and (v_c.credit_limit is null or v_bal + p_new_amount <= v_c.credit_limit),
    'limit', v_c.credit_limit, 'balance', v_bal, 'overdue', v_over);
end $$;

-- ================================================================ private.sales_doc_lines
-- The line arithmetic of an invoice or a quote (decision C). p_lines: the payload lines; p_discount: the invoice discount amount (>= 0, 2 decimals, parsed
-- by the caller); p_invoice: true for an invoice (a line may name a batch). The LIST PRICE of every line is resolved here (ruling S18): the branch price
-- (p_branch) else the price of the list (p_price_list, else the company's default list), the same source as item_lookup; an item priced in the document's
-- currency keeps its price (SDG: round_money), a USD item on an SDG document becomes round_to_step(price x p_rate, settings.price_rounding_step), an SDG item on
-- a USD document round(price / p_rate, 2); no price, or no rate when one is needed, = null. A unit_price that differs from the list price (or any price when
-- there is none) is refused 'not_list_price' unless p_override (the caller holds pos.price.override). The line's tax is the ITEM's tax (ruling S22): a tax_id
-- that differs from it is refused 'not_item_tax' {tax_id: the item's} for everyone; absent = the item's. Items are read FOR KEY SHARE (an item_upsert that changes the item's stock
-- identity waits for the save, and the save then sees it). Returns {errors:[{line?, field, code}], rate_used (a price was converted with p_rate), rows:[...], subtotal, discount_total, tax_total, total,
-- net_total}; rows carry everything the line tables and the posting need (kind and track_batches included). Not security definer (only the definer RPCs
-- below call it); no cost figure is read or returned.
create or replace function private.sales_doc_lines(p_company uuid, p_lines jsonb, p_discount numeric, p_invoice boolean,
                                                   p_branch uuid, p_price_list uuid, p_currency text, p_rate numeric, p_override boolean)
returns jsonb
language plpgsql set search_path = ''
as $mzsdl$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_rows jsonb := '[]'::jsonb;
  v_out jsonb := '[]'::jsonb;
  v_line jsonb;
  v_row jsonb;
  v_i int := 0;
  v_k text;
  v_n0 int;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_iu public.item_units%rowtype;
  v_iuf boolean;
  v_txt text;
  v_qty numeric;
  v_base numeric;
  v_price numeric;
  v_listp numeric;
  v_native numeric;
  v_list uuid := p_price_list;
  v_step numeric;
  v_disc numeric;
  v_gross numeric;
  v_fx jsonb;
  v_tax public.taxes%rowtype;
  v_taxf boolean;
  v_taxid uuid;
  v_sent uuid;
  v_taxbad boolean;
  v_rused boolean := false;
  v_batch uuid;
  v_wfb boolean;
  v_h numeric := coalesce(p_discount, 0);
  v_bcents numeric;
  v_shares numeric[];
  v_after numeric;
  v_net numeric;
  v_tx numeric;
  v_sub numeric := 0;
  v_dt numeric := 0;
  v_tt numeric := 0;
  v_tot numeric := 0;
  v_nt numeric := 0;
begin
  if v_list is null then
    select l.id into v_list from public.price_lists l where l.company_id = p_company and l.is_default;
  end if;
  select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number' then (c.settings ->> 'price_rounding_step')::numeric end   -- only a JSON number counts (as item_lookup)
    into v_step from public.companies c where c.id = p_company;
  for v_line in select e from jsonb_array_elements(p_lines) e loop
    v_i := v_i + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_listp := null; v_native := null;
    v_item := null; v_itemf := false; v_iu := null; v_iuf := false; v_qty := null; v_base := null; v_price := null; v_disc := 0; v_gross := null;
    v_tax := null; v_taxf := false; v_taxid := null; v_batch := null; v_wfb := false;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_line) k loop
      if v_k not in ('item_id', 'item_unit_id', 'qty', 'unit_price', 'discount', 'tax_id', 'batch_id', 'weight_from_barcode') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    -- item
    if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
    elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
    else
      select * into v_item from public.items i where i.company_id = p_company and i.id = (v_line ->> 'item_id')::uuid for key share;
      v_itemf := found;
      if not v_itemf then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
      elsif not v_item.is_active then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
        v_itemf := false;
      end if;
    end if;
    -- unit
    if v_itemf then
      if coalesce(jsonb_typeof(v_line -> 'item_unit_id'), 'null') = 'null' then
        select * into v_iu from public.item_units u where u.company_id = p_company and u.item_id = v_item.id and u.unit_id = v_item.base_unit_id;
        v_iuf := found;
      elsif jsonb_typeof(v_line -> 'item_unit_id') <> 'string' or (v_line ->> 'item_unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_unit_id', 'code', 'invalid');
      else
        select * into v_iu from public.item_units u where u.company_id = p_company and u.item_id = v_item.id and u.id = (v_line ->> 'item_unit_id')::uuid;
        v_iuf := found;
        if not v_iuf then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_unit_id', 'code', 'not_found');
        end if;
      end if;
    end if;
    -- quantity
    v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
    if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
      v_qty := v_txt::numeric;
      if v_iuf then
        v_base := v_qty * v_iu.factor;
        if v_base <> round(v_base, 6) or v_base >= 100000000000000 or v_base <= 0 then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
          v_base := null;
        end if;
      end if;
    else
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
    end if;
    if v_itemf and v_iuf and v_qty is not null then
      v_fx := private.qty_fraction_check(p_company, v_item.id, v_iu.unit_id, v_qty, v_iu.factor);
      if v_fx is not null then
        v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
      end if;
    end if;
    -- price, discount
    v_txt := case when jsonb_typeof(v_line -> 'unit_price') in ('number', 'string') then v_line ->> 'unit_price' end;
    if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,4})?$' then
      v_price := v_txt::numeric;
    else
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_price', 'code', case when v_txt is null then 'required' else 'invalid' end);
    end if;
    -- the list price (frozen on the line), and the override rule
    if v_itemf and v_iuf then
      select coalesce(bp.price, lp.price) into v_native
        from (select 1) one
        left join public.branch_item_prices bp on bp.company_id = p_company and bp.branch_id = p_branch and bp.price_list_id = v_list and bp.item_unit_id = v_iu.id
        left join public.item_prices lp on lp.company_id = p_company and lp.price_list_id = v_list and lp.item_unit_id = v_iu.id;
      if v_native is not null then
        if v_item.price_currency = p_currency then
          v_listp := case when p_currency = 'SDG' then private.round_money(v_native) else v_native end;
        elsif p_rate is not null then
          v_listp := case when p_currency = 'SDG' then private.round_to_step(v_native * p_rate, v_step) else round(v_native / p_rate, 2) end;
          v_rused := true;
        end if;
      end if;
      if v_price is not null and not p_override and v_price is distinct from v_listp then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_price', 'code', 'not_list_price', 'list_price', v_listp);
      end if;
    end if;
    if v_qty is not null and v_price is not null then
      v_gross := private.round_money(v_qty * v_price);
      if v_gross >= 1000000000000 then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_price', 'code', 'invalid');
        v_gross := null;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'discount'), 'null') <> 'null' then
      v_txt := case when jsonb_typeof(v_line -> 'discount') in ('number', 'string') then v_line ->> 'discount' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
        v_disc := v_txt::numeric;
        if v_gross is not null and v_disc > v_gross then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'discount', 'code', 'exceeds');
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'discount', 'code', 'invalid');
      end if;
    end if;
    -- tax (ruling S22): the line's tax IS the item's tax. A tax_id sent that differs from it (a json null when the item has one, another tax, a tax when the
    -- item has none) is refused for every caller; absent = the item's tax.
    v_sent := null; v_taxbad := false;
    if v_line ? 'tax_id' and jsonb_typeof(v_line -> 'tax_id') <> 'null' then
      if jsonb_typeof(v_line -> 'tax_id') <> 'string' or (v_line ->> 'tax_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'invalid');
        v_taxbad := true;
      else
        v_sent := (v_line ->> 'tax_id')::uuid;
      end if;
    end if;
    if v_itemf then
      v_taxid := v_item.tax_id;
      if v_line ? 'tax_id' and not v_taxbad and v_sent is distinct from v_item.tax_id then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_item_tax', 'tax_id', v_item.tax_id);
      end if;
    end if;
    if v_taxid is not null then
      select * into v_tax from public.taxes t where t.company_id = p_company and t.id = v_taxid for key share;
      v_taxf := found;
      if not v_taxf then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_found');
      elsif not v_tax.is_active then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', v_tax.id);
        v_taxf := false;
      end if;
    end if;
    -- batch (an invoice of a tracked item may name one; absent = FEFO at post)
    if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' then
      if not p_invoice then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_allowed');
      elsif v_itemf and not v_item.track_batches then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
      elsif jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
      elsif v_itemf then
        select b.id into v_batch from public.batches b where b.company_id = p_company and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
        if v_batch is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
        end if;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'weight_from_barcode'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'weight_from_barcode') = 'boolean' then
        v_wfb := (v_line ->> 'weight_from_barcode')::boolean;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'weight_from_barcode', 'code', 'invalid');
      end if;
    end if;
    if jsonb_array_length(v_errors) = v_n0 then
      v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'item_unit_id', v_iu.id, 'unit_id', v_iu.unit_id, 'qty', trim_scale(v_qty),
        'factor', trim_scale(v_iu.factor), 'base_qty', trim_scale(v_base), 'unit_price', v_price, 'list_price', v_listp, 'gross', v_gross, 'discount', v_disc,
        'tax_id', v_tax.id, 'tax_rate', v_tax.rate, 'tax_inclusive', v_tax.is_inclusive, 'tax_account_out', v_tax.account_out,
        'batch_id', v_batch, 'weight_from_barcode', v_wfb, 'kind', v_item.kind, 'track_batches', v_item.track_batches);
    end if;
  end loop;

  if jsonb_array_length(v_errors) = 0 then
    -- the invoice discount, spread over (gross - line discount) in cents by the largest-remainder method
    select coalesce(sum((r ->> 'gross')::numeric - (r ->> 'discount')::numeric), 0) * 100 into v_bcents from jsonb_array_elements(v_rows) r;
    if v_h * 100 > v_bcents then
      v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'exceeds');
    elsif v_h > 0 then
      select array_agg(x.share order by x.n) into v_shares from (
        with b as (select n, ((r ->> 'gross')::numeric - (r ->> 'discount')::numeric) * 100 as bc from jsonb_array_elements(v_rows) with ordinality t(r, n)),
             s as (select n, floor(v_h * 100 * bc / v_bcents) as fl, v_h * 100 * bc - floor(v_h * 100 * bc / v_bcents) * v_bcents as fr from b),
             rk as (select n, fl, row_number() over (order by fr desc, n) as rnk from s)
        select rk.n, (rk.fl + case when rk.rnk <= v_h * 100 - (select sum(fl) from rk) then 1 else 0 end) / 100 as share from rk) x;
    end if;
  end if;
  if jsonb_array_length(v_errors) = 0 then
    v_i := 0;
    for v_row in select e from jsonb_array_elements(v_rows) e loop
      v_i := v_i + 1;
      v_after := (v_row ->> 'gross')::numeric - (v_row ->> 'discount')::numeric - coalesce(v_shares[v_i], 0);
      if v_row ->> 'tax_rate' is null then
        v_net := v_after; v_tx := 0;
      else
        select t.net, t.tax into v_net, v_tx from private.compute_tax(v_after, (v_row ->> 'tax_rate')::numeric, (v_row ->> 'tax_inclusive')::boolean) t;
      end if;
      v_out := v_out || (v_row || jsonb_build_object('header_discount', coalesce(v_shares[v_i], 0), 'net', v_net, 'tax_amount', v_tx, 'line_total', v_net + v_tx));
      v_sub := v_sub + (v_row ->> 'gross')::numeric;
      v_dt := v_dt + (v_row ->> 'discount')::numeric + coalesce(v_shares[v_i], 0);
      v_tt := v_tt + v_tx;
      v_nt := v_nt + v_net;
      v_tot := v_tot + v_net + v_tx;
    end loop;
    if v_tot >= 1000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    end if;
  end if;
  return jsonb_build_object('errors', v_errors, 'rate_used', v_rused, 'rows', v_out, 'subtotal', v_sub, 'discount_total', v_dt, 'tax_total', v_tt, 'total', v_tot, 'net_total', v_nt);
end $mzsdl$;
revoke all on function private.sales_doc_lines(uuid, jsonb, numeric, boolean, uuid, uuid, text, numeric, boolean) from public, anon, authenticated;

-- ================================================================ sales_invoice_save_draft
-- Creates (no id) or replaces (id) a DRAFT invoice (decisions B, C). Needs sales.invoice.create at the invoice's branch. A draft moves nothing and takes no
-- number; its totals are computed here (private.sales_doc_lines) and returned. Result {id, number: null, status:'draft', branch_id, warehouse_id,
-- customer_id, invoice_date, due_date, price_list_id, currency, exchange_rate (1 for an SDG draft; for a USD draft the rate in force at the invoice date
-- (private.sales_rate_at: the current rate for today, the rate at the end of that day for an earlier date); the rate of a USD invoice is fixed at post),
-- invoice_discount, subtotal, discount_total, tax_total, total, total_base (null when a USD draft has no rate), notes, created,
-- lines:[{line_id, line_no, item_id, item_unit_id, qty, base_qty, unit_price, discount, header_discount, tax_id, tax_rate, tax_amount, net, line_total,
-- batch_id, list_price}], payments:[...], warnings:[]} (+ replayed:true).
-- Errors: INSUFFICIENT_PERMISSION {sales.invoice.create}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- DUPLICATE {field:'request_id'} (the id was used by another user), VALIDATION_FAILED {errors:[{field, code, line?}]}: unknown keys, lines (invalid | too_many_lines),
-- per line item_id / item_unit_id / qty / unit_price (also not_list_price {list_price}: a price other than the list price needs pos.price.override) / discount / tax_id (also not_item_tax {tax_id}: the line's tax is the item's, for everyone; item_tax_inactive {tax_id}: the item's tax is stopped) / batch_id (see private.sales_doc_lines), warehouse_id (required | not_found | transit | inactive),
-- branch_id (mismatch | not_found), customer_id (not_found | inactive | branch_not_allowed), currency (mismatch | invalid), price_list_id (not_found |
-- inactive | not_customer_list {price_list_id}: another list than the customer's default needs pos.price.override), invoice_date / due_date (invalid | future), discount (invalid | exceeds), payments (per row {field:'payments', line, code}), request_id/conflict
-- (the same request_id with another payload). Every save sets updated_at = clock_timestamp(): the draft's version (approvals are bound to it).
create or replace function public.sales_invoice_save_draft(p_company_id uuid, p_invoice jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_save$
declare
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
      jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'lines', jsonb_array_length(v_calc -> 'rows'), 'created', v_id is null));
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
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'warehouse_id', v_doc.warehouse_id,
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
revoke execute on function public.sales_invoice_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.sales_invoice_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ sales_invoice_post
-- Posts a draft (decisions A, D-J). Needs sales.invoice.post at the invoice's branch. p_approval: null | {token} (the single unmet need) |
-- {discount_token, credit_token} (both unmet); tokens come from approval_request_v2 with the context the refusal returns (detail.context: {type:'sales_invoice',
-- id:<invoice id>, reason:'discount:<pct>:<total>:<version>' | 'credit:<amount>:<total>:<version>'}, see decision G).
-- One transaction: row lock, customer lock (credit), item locks, the stock moves (FEFO for a tracked item that names no batch), the INV number, the revenue entry
-- (source 'sales_invoice') and, when stock left at a cost, the cost entry (source 'sales_invoice_cogs'), the batch rows, the payment rows, the status.
-- Result {id, number, status:'posted', branch_id, warehouse_id, customer_id, invoice_date, due_date, currency, exchange_rate, subtotal, discount_total, tax_total,
-- total, total_base, paid_amount, balance_due, change_amount, journal_entry_id, approved_by, lines:[{line_id, line_no, item_id, qty, base_qty, unit_price, net,
-- tax_amount, line_total}], batches:[{line_no, batch_id, base_qty}], payments:[{line_no, method, cash_account_id, currency, amount, rate, amount_base,
-- change_amount}], warnings:[{code, line?, detail?}]} [+ cogs_entry_id for inventory.cost.view]. NO cost figure is ever returned.
-- Errors: INSUFFICIENT_PERMISSION {sales.invoice.post}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- VALIDATION_FAILED {errors:[{field, code, line?}]}: approval/invalid, warehouse_id (transit | inactive), customer_id (inactive | branch_not_allowed),
-- currency/mismatch, invoice_date (future | before_count | before_opening | no_fiscal_period), lines per line item_id/inactive, tax_id/item_tax_inactive {tax_id}, qty
-- (R54 codes), total/not_positive, payments (required | method_not_allowed | currency_mismatch | credit_cash_customer | duplicate_credit | duplicate_cash_usd |
-- cash_account_required | cash_account_not_found | cash_account_inactive | cash_account_branch | cash_account_currency | cash_account_kind |
-- change_box_missing | change_with_credit | overtender {line} | sum_mismatch {total, paid}), exchange_rate/missing; APPROVAL_REQUIRED {reason:'discount',
-- max_discount_pct, effective_pct, context}; INVALID_APPROVER (also: a token of an older version of the draft or of other figures);
-- CREDIT_LIMIT_EXCEEDED {limit, balance, new_amount, overdue, context}; INSUFFICIENT_STOCK {item_id, warehouse_id, batch_id?, available, requested}; EXPIRED_BATCH; PERIOD_CLOSED.
create or replace function public.sales_invoice_post(p_company_id uuid, p_invoice_id uuid, p_approval jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_post$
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
  v_own_d boolean;
  v_own_c boolean;
  v_tok_d text;
  v_tok_c text;
  v_appr_d uuid;
  v_appr_c uuid;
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
  v_member := private.authorize(p_company_id, 'sales.invoice.post');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'sales.invoice.post', v_pre.branch_id);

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
  if v_doc.branch_id is distinct from v_pre.branch_id then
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
  for r in select l.line_no, l.item_id, l.qty, l.factor, l.tax_id, i.is_active as item_active, iu.unit_id, t.is_active as tax_active
             from public.sales_invoice_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
             join public.item_units iu on iu.company_id = l.company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
             left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
    if not r.item_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
    end if;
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
    v_inst := private.sales_rate_at(p_company_id, v_date);                       -- the rate in force on the invoice date (today's for today)
    v_rate := private.current_rate(p_company_id, 'USD', v_inst);
    v_age := private.rate_age_minutes(p_company_id, 'USD', v_inst);
    if v_age > 1440 then
      v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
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
  if v_credit > 0 then
    v_cc := private.check_credit(p_company_id, v_cust.id, v_credit);
    v_need_c := not (v_cc ->> 'ok')::boolean;
  end if;
  v_own_d := v_need_d and private.has_permission(p_company_id, 'sales.discount.approve');
  v_own_c := v_need_c and private.has_permission(p_company_id, 'sales.credit.override');
  -- a token is bound to the FIGURES it approved and to the draft's version (I-2): the context's reason carries the maximum effective percentage (discount) or
  -- the credit amount, the invoice total and the draft's updated_at (microseconds); any save after the request changes it, so the token no longer matches.
  -- The context the app must request the token with is returned in the refusal (detail.context).
  v_ver := (extract(epoch from v_doc.updated_at) * 1000000)::bigint::text;
  v_rd := 'discount:' || round(v_eff, 4)::text || ':' || v_doc.total::text || ':' || v_ver;
  v_rc := 'credit:' || v_credit::text || ':' || v_doc.total::text || ':' || v_ver;
  if v_need_d then
    if v_own_d then
      v_appr_d := v_member;
    else
      v_tok_d := coalesce(p_approval ->> 'discount_token', case when not (v_need_c and not v_own_c) then p_approval ->> 'token' end);
      if v_tok_d is null then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED',
          detail = jsonb_build_object('reason', 'discount', 'max_discount_pct', v_max, 'effective_pct', round(v_eff, 4),
                                      'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rd))::text;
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
  v_number := private.next_number(p_company_id, v_doc.branch_id, 'sales_invoice');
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
     set status = 'posted', number = v_number, invoice_date = v_date, due_date = v_due, exchange_rate = v_rate,
         total_base = private.round_money(i.total * v_rate), paid_amount = i.total - v_credit, balance_due = v_credit, change_amount = v_change,
         approved_by = coalesce(v_appr_c, v_appr_d), journal_entry_id = v_entry, cogs_entry_id = v_cogs, draft_payments = null,
         posted_at = v_at, posted_by = v_uid, updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = 'draft'
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
  end if;
  perform private.audit_event(p_company_id, 'sales_invoice_post', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'currency', v_doc.currency, 'balance_due', v_doc.balance_due,
                       'entry_id', v_entry, 'approved_by', v_doc.approved_by, 'self_approved_discount', coalesce(v_need_d and v_appr_d = v_member, false),
                       'self_approved_credit', coalesce(v_need_c and v_appr_c = v_member, false)));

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
end $mzsi_post$;
revoke execute on function public.sales_invoice_post(uuid, uuid, jsonb) from public, anon;
grant execute on function public.sales_invoice_post(uuid, uuid, jsonb) to authenticated;

-- ================================================================ sales_invoice_cancel
-- A draft becomes 'cancelled' (nothing moved: no entry, no stock). A posted invoice is reversed as of today: both entries are reversed (reverse_journal) and
-- the stock comes back with 'sale_return' moves at EXACTLY the cost that left (same batches). Needs sales.invoice.cancel at the invoice's branch.
-- A posted invoice needs a reason (1..400 chars); a settled one (a posted voucher allocated to it) is refused: IN_USE {reason:'has_settlements'} (cancel the
-- receipt first). Result {id, number, status:'cancelled', reversal_entry_id, cancelled_at} (no cost figure, and no cost-entry id).
-- Errors: INSUFFICIENT_PERMISSION {sales.invoice.cancel}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status:'cancelled'},
-- VALIDATION_FAILED {errors:[{field:'reason', code:'invalid'}]} | {field:'warehouse_id', code:'inactive'} (the engine refuses stock into a stopped warehouse),
-- IN_USE, PERIOD_CLOSED.
create or replace function public.sales_invoice_cancel(p_company_id uuid, p_invoice_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_cancel$
declare
  v_uid uuid := auth.uid();
  v_pre public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_tz text;
  v_today date;
  v_at timestamptz := now();
  v_items uuid[];
  r record;
  v_rev uuid;
  v_crev uuid;
begin
  perform private.authorize(p_company_id, 'sales.invoice.cancel');
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'sales.invoice.cancel', v_pre.branch_id);
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.cancel', v_doc.branch_id);
  end if;
  if v_doc.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;

  if v_doc.status = 'posted' then
    if v_reason is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
    end if;
    if exists (select 1 from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
                where va.company_id = p_company_id and va.document_type = 'sales_invoice' and va.document_id = v_doc.id and v.status = 'posted') then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements')::text;
    end if;
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    select array_agg(distinct m.item_id) into v_items from public.stock_moves m
     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id;
    perform private.lock_items(v_items);
    perform private.assert_period_open(p_company_id, v_today);
    -- the stock back, move for move, at exactly the cost that left (the engine returns the batches of the sale)
    for r in select m.item_id, m.batch_id, m.source_line_id, - m.qty as qty, - k.cost_amount as amt
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id and m.move_type = 'sale'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      perform private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, r.qty, null,
                'sale_return', 'sales_invoice', v_doc.id, r.source_line_id, v_at, r.amt);
    end loop;
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);
    if v_doc.cogs_entry_id is not null then
      v_crev := private.reverse_journal(p_company_id, v_doc.cogs_entry_id, v_today, v_reason);
    end if;
  end if;

  update public.sales_invoices i
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = v_at, cancelled_by = v_uid, reversal_entry_id = v_rev, cogs_reversal_entry_id = v_crev, draft_payments = null,
         updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = v_doc.status
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'cancelled')::text;
  end if;
  perform private.audit_event(p_company_id, 'sales_invoice_cancel', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was_posted', v_rev is not null, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzsi_cancel$;
revoke execute on function public.sales_invoice_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.sales_invoice_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ sales_quote_save
-- Creates (no id) or replaces (id) a quote; no stock, no entry. Needs sales.invoice.create at the quote's branch. Payload {id?, request_id?, branch_id (required
-- on create), customer_id? (default: the cash customer), quote_date?, valid_until?, price_list_id?, currency?, discount?, notes?, status? ('draft' | 'sent' |
-- 'accepted' | 'rejected'; 'converted' is set by sales_quote_to_invoice only), lines:[{item_id, item_unit_id?, qty, unit_price, discount?, tax_id?}]}.
-- `lines` may be absent on an update that sends only {id, status?, valid_until?, notes?}. The lines of a quote change only while it is draft or sent.
-- The number QUOTE-<branch>-<n> is taken at creation. Result {id, number, status, branch_id, customer_id, quote_date, valid_until, price_list_id, currency,
-- invoice_discount, subtotal, discount_total, tax_total, total, notes, created, lines:[...]} (+ replayed:true).
-- Errors: INSUFFICIENT_PERMISSION {sales.invoice.create}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status} (converted; or lines of an
-- accepted / rejected quote), DUPLICATE {field:'request_id'}, VALIDATION_FAILED (as sales_invoice_save_draft, no warehouse; status/invalid, lines/required,
-- branch_id/required).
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
revoke execute on function public.sales_quote_save(uuid, jsonb) from public, anon;
grant execute on function public.sales_quote_save(uuid, jsonb) to authenticated;

-- ================================================================ sales_quote_to_invoice
-- Makes a DRAFT invoice from a quote (draft, sent or accepted) and marks the quote 'converted' (once; sales_invoices.quote_id is unique). The invoice sits in the
-- branch's default sales warehouse, copies the customer, price list, currency, discount, lines and totals, has no date (taken at post) and no payments.
-- Needs sales.invoice.create at the quote's branch. Returns the invoice id.
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status} (converted / rejected),
-- VALIDATION_FAILED {errors:[{field, code, line?}]}: warehouse_id/required, customer_id (inactive | branch_not_allowed), currency/mismatch, item_id/inactive,
-- valid_until/expired (the quote's valid_until is before today: extend it with sales_quote_save first).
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
  for r in select l.line_no, i.is_active from public.sales_quote_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
            where l.company_id = p_company_id and l.quote_id = v_q.id order by l.item_id for key share of i loop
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
revoke execute on function public.sales_quote_to_invoice(uuid, uuid) from public, anon;
grant execute on function public.sales_quote_to_invoice(uuid, uuid) to authenticated;

-- ================================================================ item_upsert / warehouse_upsert (latest earlier body: 20261219000001)
-- Same signatures and grants (create or replace). The only change: the open-documents lists (an item's stock identity, a warehouse's stop) also name DRAFT sales
-- invoices (a draft with no number is named DRAFT-<first 8 characters of its id>). sales_invoice_save_draft reads the item and warehouse rows FOR KEY SHARE.
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_item_upsert$
declare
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
    v_kind := 'stock'; v_currency := 'SDG'; v_track := false; v_weighed := false; v_alert := 30; v_active := true;
  else
    v_code := v_cur.code; v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_category := v_cur.category_id;
    v_kind := v_cur.kind; v_base := v_cur.base_unit_id; v_currency := v_cur.price_currency; v_tax := v_cur.tax_id;
    v_track := v_cur.track_batches; v_weighed := v_cur.is_weighed; v_scale := v_cur.scale_code;
    v_alert := v_cur.expiry_alert_days; v_min := v_cur.min_stock; v_active := v_cur.is_active;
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
                select k.number
                  from public.stock_count_open_items o join public.stock_counts k on k.company_id = o.company_id and k.id = o.count_id
                 where o.company_id = p_company_id and o.item_id = v_id) x
              order by x.doc limit 20) d;
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'documents', v_docs)::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- write
  begin
    if v_new then
      insert into public.items (company_id, code, name_ar, name_en, category_id, kind, base_unit_id, price_currency, tax_id,
                                track_batches, is_weighed, scale_code, expiry_alert_days, min_stock, is_active,
                                created_by, updated_by)
      values (p_company_id, v_code, v_name_ar, v_name_en, v_category, v_kind, v_base, v_currency, v_tax,
              v_track, v_weighed, v_scale, v_alert, v_min, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.items i
         set code = v_code, name_ar = v_name_ar, name_en = v_name_en, category_id = v_category, kind = v_kind,
             base_unit_id = v_base, price_currency = v_currency, tax_id = v_tax, track_batches = v_track,
             is_weighed = v_weighed, scale_code = v_scale, expiry_alert_days = v_alert, min_stock = v_min,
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
  return v_result;
end $mz12_item_upsert$;

create or replace function public.warehouse_upsert(p_company_id uuid, p_warehouse jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_cur public.warehouses%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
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
               where si.company_id = p_company_id and si.status = 'draft' and si.warehouse_id = v_id) x
            order by x.doc limit 20) d;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', v_docs)::text;
    end if;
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
                                   is_default_sales, is_active, created_by)
    values (v_id, p_company_id, v_branch, v_code, v_name_ar, v_name_en, 'normal',
            coalesce(v_default, false), coalesce(v_active, true), auth.uid());
  else
    update public.warehouses w
       set code = coalesce(v_code, w.code),
           name_ar = coalesce(v_name_ar, w.name_ar),
           name_en = case when p_warehouse ? 'name_en' then v_name_en else w.name_en end,
           is_default_sales = coalesce(v_default, w.is_default_sales),
           is_active = coalesce(v_active, w.is_active),
           updated_at = now(), updated_by = auth.uid()
     where w.id = v_id and w.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;
