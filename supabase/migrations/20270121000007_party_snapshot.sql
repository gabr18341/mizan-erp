-- Mizan missing fields M7: the party of a document as it was when the document was issued (بيانات العميل / المورد كما كانت يوم إصدار
-- المستند). The owner's rule: a document must show the customer's or supplier's details as they were when it was issued, not as they are
-- today. Until now every page, print and share link read the party's live row, so renaming a customer or correcting his tax number
-- rewrote every invoice ever issued to him.
--
-- Decisions
--   A. Documents. One NULLABLE column party_snapshot jsonb (no default) on every document that names a customer or a supplier and is
--      printed or shared:
--        sales_invoices (customer_id; printed, shared), sales_returns (customer_id; printed, shared), sales_quotes (customer_id; printed,
--        shared at any status), purchase_invoices (supplier_id; printed), purchase_returns (supplier_id; printed: credit notes included, they
--        are kind 'credit_note' of the same table), purchase_orders (supplier_id; printed, shared), vouchers (party_type 'customer' |
--        'supplier', party_id; the customer receipt is shared, the supplier payment printed).
--      Left out: customer_openings / supplier_openings (an opening balance entry, never printed or shared), journal_lines.party_id (a ledger
--      line, not a document), sales_invoice_open (a view), supplier_bank / customer_branches (not documents). A voucher whose party is an
--      employee (an advance) holds none: that is the payroll's party, out of M7, and its page names the employee as before.
--   B. The shape (v1), ONE private builder per party kind, so every writer writes the same shape:
--        private.customer_party_snapshot(public.customers) -> {v:1, kind:'customer', code, name, customer_type, tax_number,
--          commercial_registration, contact_name, phone, email, address, is_cash_customer}
--        private.supplier_party_snapshot(public.suppliers) -> {v:1, kind:'supplier', code, name, tax_number, commercial_registration,
--          contact_name, phone, email, address}
--      Every key is present (null = not set). NEVER the customer's national_id (decision H of 20270121000005: never printed) and NEVER bank
--      data (supplier_bank is its own table, read by the narrowest right; 20270121000006 B). A check on every table refuses a stored snapshot
--      that is not an object or that holds a key national_id, bank_name, bank_account_no or iban, whoever writes it. The builders take the
--      party's row (immutable functions of their argument), executable by nobody but the definer functions.
--   C. When it is written: by ONE trigger function, private.party_snapshot_stamp() (security definer: it reads the party's row whoever
--      writes the document), BEFORE INSERT OR UPDATE on each table, as trigger `party_snapshot` (it fires before the tables' guards, which
--      sort after it by name). The value a writer sends is never used: the trigger always puts the value the rules give.
--        * Posted documents - sales_invoices, purchase_invoices, vouchers: when posted_at is set (the post; a POS invoice is inserted as a
--          draft and posted by sales_invoice_post_core inside pos_sync, so the server builds it from ITS customer row at the upload, never
--          from anything the device sent); sales_returns and purchase_returns are inserted posted (their insert). A draft, and a draft
--          cancelled before any post (posted_at null), holds none (null).
--        * Quotes and purchase orders are issued when they leave 'draft' (sales_quote_save / purchase_order_save move them between draft
--          and sent, and a quote to accepted / rejected; a quote is shared and printed at any status). The snapshot is written when the
--          document leaves draft (or is created issued), and written again when an issued, still-editable document is given another party
--          (a sent quote or order whose content is replaced with another customer / supplier: a new document to a new party). A save that
--          keeps the party keeps it (the party as he was when the document was first issued to him). Back to draft (the code allows a sent
--          / accepted / rejected quote and a sent order to return): cleared, the draft shows live data again. A purchase order cancelled
--          straight from draft (purchase_order_close: draft -> cancelled, the only way an order becomes 'cancelled'; a sent order is
--          'closed') was never sent: it holds none (fix round 1).
--   D. Immutable after posting. Once a document is posted - a sales / purchase invoice or a voucher with posted_at (cancelled ones
--      included: the cancel keeps it), every sales / purchase return, a quote that is converted, an order that is partly_received,
--      received, closed or cancelled - any UPDATE that changes party_snapshot is refused: DOCUMENT_NOT_DRAFT {table,
--      reason:'party_snapshot_immutable'} (the existing code of the document guards; no new error code). An issued quote or order that is
--      still editable (C) refuses the same from a writer: only the trigger changes it, by the rules of C. No exception is needed by the
--      code: no RPC writes the column; the backfill (F) runs with the triggers off, as M5's did.
--   E. Readers use the snapshot first and the party's live row when it is null (a draft, a document of a kind or party that has none):
--        * public.public_document_view (latest body 20270121000003; changes marked "M7"): `customer` of a sales invoice, return, quote or
--          customer receipt and `supplier` of a purchase order grow from {name} to {name, tax_number, commercial_registration} (additive;
--          an older page reads `name` only), from the snapshot first. Nothing else of the party reaches the public page: not its phone,
--          e-mail, contact or address, and never a national ID (not in the snapshot, and the live fallback names the three fields only).
--        * The app's document pages and prints (src/types/party.ts partyShown) and the POS receipt / A4 (the device keeps the customer's
--          name, tax number and registration on its local invoice at the sale and prints them, a reprint too; never uploaded: the server
--          keeps its own snapshot at the upload).
--      Lists keep the party's live name (a list is for finding the customer's documents, not a printed document).
--   F. Backfill (the one change to existing data): every issued document without a snapshot gets one from its party's row NOW (nothing
--      older is known; a cancelled purchase order was cancelled straight from draft, C, and keeps none): the seven UPDATEs between the
--      markers below, with the tables' triggers off around them (the guards would refuse an UPDATE of a posted document, and one audit
--      image per document would say nothing). Run again, every statement updates no row
--      (CI job db-upgrade requires seven "UPDATE 0"; the pgTAP test party_snapshot/helpers.test.sql runs a copy, kept identical by
--      scripts/__tests__/party-snapshot-backfill-drift.test.mjs).
--   G. Read access is unchanged: the column is read with its document under the document's existing RLS (authenticated holds a
--      table-level SELECT on the seven tables, no write grant). Every key of a customer snapshot is a column every member who sees the
--      customer already reads (customers' column grants leave out national_id only); a supplier snapshot's keys are read by any purchases.*
--      right through suppliers_select. vouchers_select also lets cash.vouchers.post, cash.expense.post and reports.profit.view read a
--      supplier payment: by default every role holding them (owner, accountant, external accountant, branch manager) also holds a
--      purchases.* right, so no default reader learns a supplier field he could not read before. One edge is inherent to a snapshot (it is
--      what the paper copy of the document holds): a member who reads a sales document of his branch whose customer was later limited to
--      other branches (customer_branches) reads that customer's snapshot with the document, where the live row is now hidden from him.
--
-- New: the seven columns and their checks; private.customer_party_snapshot(public.customers), private.supplier_party_snapshot(public.suppliers),
-- private.party_snapshot_stamp() and the seven triggers party_snapshot. No public function, no permission, no error code, no table.
-- Redefined (same signature, volatility, security definer, search_path, settings and grants): public.public_document_view(text).
set local lock_timeout = '5s';

-- ================================================================ the columns (A) and their check (B)
alter table public.sales_invoices add column party_snapshot jsonb
  constraint sales_invoices_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));
alter table public.sales_returns add column party_snapshot jsonb
  constraint sales_returns_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));
alter table public.sales_quotes add column party_snapshot jsonb
  constraint sales_quotes_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));
alter table public.purchase_invoices add column party_snapshot jsonb
  constraint purchase_invoices_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));
alter table public.purchase_returns add column party_snapshot jsonb
  constraint purchase_returns_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));
alter table public.purchase_orders add column party_snapshot jsonb
  constraint purchase_orders_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));
alter table public.vouchers add column party_snapshot jsonb
  constraint vouchers_party_snapshot_check check (party_snapshot is null or (jsonb_typeof(party_snapshot) = 'object'
    and not party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban']));

comment on column public.sales_invoices.party_snapshot is 'M7: the customer as he was at the post (private.customer_party_snapshot); null while draft. Never changes after.';
comment on column public.sales_returns.party_snapshot is 'M7: the customer as he was at the return (private.customer_party_snapshot), written at its insert (a return is never a draft). Never changes.';
comment on column public.sales_quotes.party_snapshot is 'M7: the customer as he was when the quote left draft (private.customer_party_snapshot); null while draft. Written again when an issued quote that may still be edited is given another customer, cleared when it goes back to draft; never changes once converted.';
comment on column public.purchase_invoices.party_snapshot is 'M7: the supplier as he was at the post (private.supplier_party_snapshot); null while draft. Never changes after.';
comment on column public.purchase_returns.party_snapshot is 'M7: the supplier as he was at the return (private.supplier_party_snapshot), written at its insert (a return is never a draft). Never changes.';
comment on column public.purchase_orders.party_snapshot is 'M7: the supplier as he was when the order left draft (private.supplier_party_snapshot); null while draft and for an order cancelled straight from draft. Written again when a sent order is given another supplier, cleared when it goes back to draft; never changes once partly received, received, closed or cancelled.';
comment on column public.vouchers.party_snapshot is 'M7: the customer / supplier party as he was at the post; null while draft and for an employee or no party. Never changes after.';

-- ================================================================ the builders (B)
-- A customer as a document keeps him (v1). Every key present, null = not set; never national_id.
create or replace function private.customer_party_snapshot(p_c public.customers)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p_c.id is null then null else jsonb_build_object(
    'v', 1, 'kind', 'customer', 'code', p_c.code, 'name', p_c.name, 'customer_type', p_c.customer_type, 'tax_number', p_c.tax_number,
    'commercial_registration', p_c.commercial_registration, 'contact_name', p_c.contact_name, 'phone', p_c.phone, 'email', p_c.email,
    'address', p_c.address, 'is_cash_customer', p_c.is_cash_customer) end;
$$;
revoke execute on function private.customer_party_snapshot(public.customers) from public, anon, authenticated;

-- A supplier as a document keeps him (v1). Every key present, null = not set; never bank data (supplier_bank is not read).
create or replace function private.supplier_party_snapshot(p_s public.suppliers)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p_s.id is null then null else jsonb_build_object(
    'v', 1, 'kind', 'supplier', 'code', p_s.code, 'name', p_s.name, 'tax_number', p_s.tax_number,
    'commercial_registration', p_s.commercial_registration, 'contact_name', p_s.contact_name, 'phone', p_s.phone, 'email', p_s.email,
    'address', p_s.address) end;
$$;
revoke execute on function private.supplier_party_snapshot(public.suppliers) from public, anon, authenticated;

-- ================================================================ the trigger (C, D)
-- One function for the seven tables (tg_table_name says which columns name the party and when the document is issued).
create or replace function private.party_snapshot_stamp()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_kind text;            -- 'customer' | 'supplier' | null (no party that keeps a snapshot)
  v_party uuid;
  v_old_kind text;
  v_old_party uuid;
  v_issued boolean;
  v_old_issued boolean := false;
  v_frozen boolean := false;
  v_want jsonb;
begin
  -- the party, and whether the document is issued (C)
  if tg_table_name in ('sales_invoices', 'sales_returns', 'sales_quotes') then
    v_kind := 'customer'; v_party := new.customer_id;
  elsif tg_table_name in ('purchase_invoices', 'purchase_returns', 'purchase_orders') then
    v_kind := 'supplier'; v_party := new.supplier_id;
  elsif tg_table_name = 'vouchers' then
    v_kind := case when new.party_type in ('customer', 'supplier') then new.party_type end; v_party := new.party_id;
  else
    raise exception 'party_snapshot_stamp: unexpected table %', tg_table_name;
  end if;
  -- (one statement per table kind: PL/pgSQL plans a field reference of a record that has no such field as an error)
  if tg_table_name in ('sales_invoices', 'purchase_invoices', 'vouchers') then
    v_issued := new.posted_at is not null;
  elsif tg_table_name in ('sales_returns', 'purchase_returns') then
    v_issued := true;
  else
    v_issued := new.status <> 'draft';
    -- a purchase order cancelled straight from draft (purchase_order_close: draft -> cancelled, the one way to 'cancelled') was never sent:
    -- it keeps none (C)
    if tg_table_name = 'purchase_orders' and new.status = 'cancelled' then
      if tg_op = 'INSERT' then
        v_issued := false;
      elsif old.status = 'draft' then
        v_issued := false;
      end if;
    end if;
  end if;
  if tg_op = 'UPDATE' then
    if tg_table_name in ('sales_invoices', 'sales_returns', 'sales_quotes') then
      v_old_kind := 'customer'; v_old_party := old.customer_id;
    elsif tg_table_name in ('purchase_invoices', 'purchase_returns', 'purchase_orders') then
      v_old_kind := 'supplier'; v_old_party := old.supplier_id;
    else
      v_old_kind := case when old.party_type in ('customer', 'supplier') then old.party_type end; v_old_party := old.party_id;
    end if;
    -- D: posted = frozen; an issued quote or order that may still be edited or go back to draft is not
    if tg_table_name in ('sales_invoices', 'purchase_invoices', 'vouchers') then
      v_old_issued := old.posted_at is not null;
      v_frozen := v_old_issued;
    elsif tg_table_name in ('sales_returns', 'purchase_returns') then
      v_old_issued := true;
      v_frozen := true;
    elsif tg_table_name = 'sales_quotes' then
      v_old_issued := old.status <> 'draft';
      v_frozen := old.status = 'converted';
    else
      v_old_issued := old.status <> 'draft';
      v_frozen := old.status in ('partly_received', 'received', 'closed', 'cancelled');
    end if;
    if v_frozen then
      if new.party_snapshot is distinct from old.party_snapshot then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
          detail = jsonb_build_object('table', tg_table_name, 'reason', 'party_snapshot_immutable')::text;
      end if;
      return new;
    end if;
  end if;

  -- C: what the rules give (never the value a writer sent)
  if not v_issued or v_kind is null then
    v_want := null;
  elsif tg_op = 'INSERT' or not v_old_issued or v_kind is distinct from v_old_kind or v_party is distinct from v_old_party then
    if v_kind = 'customer' then
      select private.customer_party_snapshot(c) into v_want from public.customers c where c.company_id = new.company_id and c.id = v_party;
    else
      select private.supplier_party_snapshot(s) into v_want from public.suppliers s where s.company_id = new.company_id and s.id = v_party;
    end if;
  else
    v_want := old.party_snapshot;
    -- an issued, still-editable document: only the trigger changes its snapshot (D)
    if new.party_snapshot is distinct from old.party_snapshot then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
        detail = jsonb_build_object('table', tg_table_name, 'reason', 'party_snapshot_immutable')::text;
    end if;
  end if;
  new.party_snapshot := v_want;
  return new;
end $$;
revoke execute on function private.party_snapshot_stamp() from public, anon, authenticated;

create trigger party_snapshot before insert or update on public.sales_invoices for each row execute function private.party_snapshot_stamp();
create trigger party_snapshot before insert or update on public.sales_returns for each row execute function private.party_snapshot_stamp();
create trigger party_snapshot before insert or update on public.sales_quotes for each row execute function private.party_snapshot_stamp();
create trigger party_snapshot before insert or update on public.purchase_invoices for each row execute function private.party_snapshot_stamp();
create trigger party_snapshot before insert or update on public.purchase_returns for each row execute function private.party_snapshot_stamp();
create trigger party_snapshot before insert or update on public.purchase_orders for each row execute function private.party_snapshot_stamp();
create trigger party_snapshot before insert or update on public.vouchers for each row execute function private.party_snapshot_stamp();

-- ================================================================ the backfill (F)
-- the triggers off around it: the guards refuse an UPDATE of a posted document, the audit image of each document would say nothing, and
-- party_snapshot itself refuses a change of a posted document's snapshot (D) - the backfill is the one writer allowed to set it
alter table public.sales_invoices disable trigger party_snapshot, disable trigger sales_invoices_guard, disable trigger audit_sales_invoices;
alter table public.sales_returns disable trigger party_snapshot, disable trigger sales_returns_guard, disable trigger audit_sales_returns;
alter table public.sales_quotes disable trigger party_snapshot, disable trigger sales_quotes_guard, disable trigger audit_sales_quotes;
alter table public.purchase_invoices disable trigger party_snapshot, disable trigger audit_purchase_invoices;
alter table public.purchase_returns disable trigger party_snapshot, disable trigger purchase_returns_guard, disable trigger audit_purchase_returns;
alter table public.purchase_orders disable trigger party_snapshot, disable trigger audit_purchase_orders;
alter table public.vouchers disable trigger party_snapshot, disable trigger vouchers_guard, disable trigger audit_vouchers;
-- ==== BEGIN BACKFILL M7-SNAP ====
update public.sales_invoices d
   set party_snapshot = private.customer_party_snapshot(p)
  from public.customers p
 where p.company_id = d.company_id and p.id = d.customer_id and d.party_snapshot is null and d.posted_at is not null;
update public.sales_returns d
   set party_snapshot = private.customer_party_snapshot(p)
  from public.customers p
 where p.company_id = d.company_id and p.id = d.customer_id and d.party_snapshot is null;
update public.sales_quotes d
   set party_snapshot = private.customer_party_snapshot(p)
  from public.customers p
 where p.company_id = d.company_id and p.id = d.customer_id and d.party_snapshot is null and d.status <> 'draft';
update public.purchase_invoices d
   set party_snapshot = private.supplier_party_snapshot(p)
  from public.suppliers p
 where p.company_id = d.company_id and p.id = d.supplier_id and d.party_snapshot is null and d.posted_at is not null;
update public.purchase_returns d
   set party_snapshot = private.supplier_party_snapshot(p)
  from public.suppliers p
 where p.company_id = d.company_id and p.id = d.supplier_id and d.party_snapshot is null;
update public.purchase_orders d
   set party_snapshot = private.supplier_party_snapshot(p)
  from public.suppliers p
 where p.company_id = d.company_id and p.id = d.supplier_id and d.party_snapshot is null and d.status not in ('draft', 'cancelled');
update public.vouchers d
   set party_snapshot = case d.party_type when 'customer' then (select private.customer_party_snapshot(c) from public.customers c
                                                                  where c.company_id = d.company_id and c.id = d.party_id)
                                          else (select private.supplier_party_snapshot(s) from public.suppliers s
                                                 where s.company_id = d.company_id and s.id = d.party_id) end
 where d.party_snapshot is null and d.posted_at is not null and d.party_type in ('customer', 'supplier')
   and (exists (select 1 from public.customers c where d.party_type = 'customer' and c.company_id = d.company_id and c.id = d.party_id)
        or exists (select 1 from public.suppliers s where d.party_type = 'supplier' and s.company_id = d.company_id and s.id = d.party_id));
-- ==== END BACKFILL M7-SNAP ====
alter table public.sales_invoices enable trigger party_snapshot, enable trigger sales_invoices_guard, enable trigger audit_sales_invoices;
alter table public.sales_returns enable trigger party_snapshot, enable trigger sales_returns_guard, enable trigger audit_sales_returns;
alter table public.sales_quotes enable trigger party_snapshot, enable trigger sales_quotes_guard, enable trigger audit_sales_quotes;
alter table public.purchase_invoices enable trigger party_snapshot, enable trigger audit_purchase_invoices;
alter table public.purchase_returns enable trigger party_snapshot, enable trigger purchase_returns_guard, enable trigger audit_purchase_returns;
alter table public.purchase_orders enable trigger party_snapshot, enable trigger audit_purchase_orders;
alter table public.vouchers enable trigger party_snapshot, enable trigger vouchers_guard, enable trigger audit_vouchers;

-- ================================================================ public_document_view (E; latest earlier body: 20270121000003)
-- The body of 20270121000003 byte for byte, but for the lines marked "M7": each document branch also reads its party_snapshot, and the
-- `customer` / `supplier` object is built from it first (name, tax_number, commercial_registration), else from the party's live row.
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
  v_company jsonb;                -- M3: the company's name and legal identity (was its name, text)
  v_extra jsonb := '{}'::jsonb;   -- N6: the receipt's named non-invoice settlements and its on-account part
  v_supplier uuid;                 -- PO: the supplier of a purchase order
  v_employee uuid;                 -- T5-9: the employee of a payslip
  v_party jsonb;                   -- M7: the document's party snapshot (null: none, the live row is read)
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
    select i.branch_id, i.customer_id, i.party_snapshot,   -- M7: + the snapshot
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)
      into v_branch, v_customer, v_party, v_doc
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
    select r.branch_id, r.customer_id, r.party_snapshot,   -- M7: + the snapshot
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_party, v_doc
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
    select q.branch_id, q.customer_id, q.party_snapshot,   -- M7: + the snapshot
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_party, v_doc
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
    select o.branch_id, o.supplier_id, o.party_snapshot,   -- M7: + the snapshot
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_party, v_doc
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

  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): one employee's line of an approved / paid run; no id, no bank, no account
    select l.branch_id, l.employee_id,
           jsonb_build_object('number', r.number, 'month', to_char(r.month, 'YYYY-MM'), 'kind', r.kind, 'status', r.status, 'currency', 'SDG',
                              'salary_currency', l.salary_currency, 'salary_basic', l.salary_basic, 'days_served', l.days_served,
                              'absent_days', l.absent_days, 'late_minutes', l.late_minutes, 'overtime_hours', l.overtime_hours,
                              'basic', l.basic, 'absence', l.absence, 'late', l.late, 'overtime', l.overtime, 'allowances', l.allowances,
                              'deductions', l.deductions, 'adjustments', l.adjustments, 'advances', l.advances, 'net', l.net,
                              'paid_amount', l.paid_amount)
      into v_branch, v_employee, v_doc
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = v_link.company_id and l.id = v_link.document_id and r.status in ('approved', 'paid');
    if found then
      -- the employee's own allowances and deductions (an employer contribution is not his pay; no account ids)
      select coalesce(jsonb_agg(jsonb_build_object('kind', x ->> 'kind', 'code', x ->> 'code', 'name_ar', x ->> 'name_ar', 'amount', (x ->> 'amount')::numeric)
                                order by case x ->> 'kind' when 'allowance' then 0 else 1 end, (x ->> 'code') collate "C"), '[]'::jsonb)
        into v_lines
        from public.payroll_lines l, jsonb_array_elements(l.components) x
       where l.company_id = v_link.company_id and l.id = v_link.document_id and x ->> 'kind' in ('allowance', 'deduction');
      v_more_key := 'adjustments';
      select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'amount', a.amount) order by a.created_at, a.id), '[]'::jsonb)
        into v_more
        from public.payroll_adjustments a
       where a.company_id = v_link.company_id and a.line_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id, v.party_snapshot,   -- M7: + the snapshot
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_party, v_doc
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

  -- M3: the name as before, and the identity the company prints on its documents (null = not set; nothing private, no id)
  select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                            'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                            'country', c.country, 'phone', c.phone, 'email', c.email)
    into v_company from public.companies c where c.id = v_link.company_id;
  v_out := jsonb_build_object(
    'type', v_link.document_type,
    'company', v_company,   -- M3: was jsonb_build_object('name', <name>)
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = v_link.company_id and b.id = v_branch),
    -- M7: the customer as the document was issued to him (its snapshot), else as he is now: his name, tax number and registration only
    -- (was {name}); never his national ID, phone, e-mail, contact or address
    'customer', case when v_party is not null
                     then jsonb_build_object('name', v_party ->> 'name', 'tax_number', v_party ->> 'tax_number',
                                             'commercial_registration', v_party ->> 'commercial_registration')
                     else (select jsonb_build_object('name', cu.name, 'tax_number', cu.tax_number, 'commercial_registration', cu.commercial_registration)
                             from public.customers cu where cu.company_id = v_link.company_id and cu.id = v_customer) end,
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  if v_link.document_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             -- M7: the supplier as the order was sent to him (its snapshot), else as he is now: name, tax number, registration (was {name});
             -- never his bank data, phone, e-mail, contact or address
             || jsonb_build_object('supplier', case when v_party is not null
                                                    then jsonb_build_object('name', v_party ->> 'name', 'tax_number', v_party ->> 'tax_number',
                                                                            'commercial_registration', v_party ->> 'commercial_registration')
                                                    else (select jsonb_build_object('name', s.name, 'tax_number', s.tax_number,
                                                                                    'commercial_registration', s.commercial_registration)
                                                            from public.suppliers s where s.company_id = v_link.company_id and s.id = v_supplier) end);
  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = v_link.company_id and e.id = v_employee));
  end if;
  return v_out;
end $$;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;
