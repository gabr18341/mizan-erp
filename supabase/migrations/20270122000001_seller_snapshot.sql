-- Mizan T7-A1: the seller of a document as it was when the document was issued (هوية البائع كما صدر المستند). Until now the public share page
-- read the company's identity (legal name, tax number, registration, address, ...) from its live row whenever a link was opened: as soon as
-- the owner filled or corrected the company profile, every invoice ever shared re-shared with a new seller. A tax document names its seller as
-- he was on the day it was issued.
--
-- Decisions
--   A. Documents. One NULLABLE column seller_snapshot jsonb (no default) on every document a share link shows:
--        sales_invoices (the invoice, a POS invoice included), sales_returns, sales_quotes, purchase_orders, vouchers (the customer receipt is
--        shared; every posted voucher is stamped, the rule is simpler), payroll_runs (a payslip is one line of a run: its seller is the run's).
--      A column of its own, not keys inside party_snapshot (M7, 20270121000007): party_snapshot is null on purpose for a document without a party
--      (an expense, an employee's advance) and for the payslip; its rules write it again when the party changes; its backfill, the app's reader
--      partySnapshot() and its drift test are built on its shape. The seller is another rule: stamped on every issued document, whatever its
--      party. Left out: purchase_invoices and purchase_returns (never shared; no seller is printed on them).
--   B. The shape (v1): {v:1, name, legal_name, name_en, tax_number, commercial_registration, address, city, country, phone, email}, the company's
--      row (public.companies) at the moment of the stamp. Every key present (null = not set). Nothing private: these are the columns the company
--      prints on its documents (20270121000003 D), no id of any kind, no bank data. A check on every table refuses a stored value that is not an
--      object or whose name is not a string, whoever writes it (coalesce(..., false): without it a missing name, null under
--      jsonb_typeof, would pass the check).
--   C. When it is written: by ONE trigger function, private.seller_snapshot_stamp() (security definer: it reads the company's row whoever writes
--      the document; the only new function, the builder inside it), BEFORE INSERT OR UPDATE on each table, as trigger `party_snapshot_seller`
--      (BEFORE row triggers fire by name: after `party_snapshot`, before the tables' guards `sales_invoices_guard`, `sales_quotes_guard`,
--      `sales_returns_guard`, `vouchers_guard`, `vouchers_named_*`). The value a writer sends is never used: the trigger always puts the value
--      the rules give.
--        * sales_invoices, vouchers: when posted_at becomes set (a posted insert, or an update from null). A POS invoice is inserted as a draft
--          and posted by sales_invoice_post_core inside pos_sync: the server stamps it from ITS company row at the upload, never from anything
--          the device sent. Accepted limit (controller's ruling): the till prints the seller at the sale; if the profile changes between the
--          sale and the upload, the share link can differ from the paper. The device's printed seller is never uploaded.
--        * sales_returns: at its insert (a return is never a draft).
--        * sales_quotes: when it leaves 'draft' (or is created issued); cleared when it goes back to draft (the draft shows live data again).
--          An issued quote that may still be edited keeps its stamp (the seller does not change with its content).
--        * purchase_orders: when it leaves 'draft'; an order cancelled straight from draft (purchase_order_close: draft -> cancelled) was never
--          sent and holds none; cleared when a sent order goes back to draft.
--        * payroll_runs: when approved_at becomes set (payroll_run_approve). A run is cancelled only from draft (payroll_run_cancel), so an
--          approved run keeps approved_at, and its stamp, through 'paid' and back to 'approved' (a cancelled pay voucher).
--   D. Immutable once stamped and issued. Frozen: a sales invoice or voucher with posted_at (the cancel keeps it), every sales return, a quote
--      that is converted, an order that is partly_received, received, closed or cancelled, a run with approved_at. Any UPDATE that changes
--      seller_snapshot of a frozen row, or of an issued quote / order that is still editable, is refused: DOCUMENT_NOT_DRAFT {table,
--      reason:'seller_snapshot_immutable'} (the existing code of the document guards; no new error code). No RPC writes the column; the backfill
--      (F) runs with the triggers off.
--   E. The reader: public.public_document_view (latest earlier body: 20270121000007; changes marked "T7-A1"): `company` is the document's
--      seller_snapshot without its version key `v` (the payslip: its run's), else (a draft quote or order, a document of before T7-A1 the
--      backfill did not reach) the company's live row as before. The same ten keys either way. The buyer part (`customer` / `supplier` /
--      `employee`) is untouched. The app's document pages print no seller block (controller's ruling A1); the POS prints what it printed at
--      the sale.
--   F. Backfill A1-SELLER (the one change to existing data): every issued document without a seller snapshot gets one with the company's NAME
--      ONLY, every other key null (the owner's decision: an old document keeps the look it had; the profile was empty when it was issued or
--      nothing older is known). Six UPDATEs between the markers below, in the order of A, with the tables' triggers off around them (the guards
--      refuse an UPDATE of a posted document, party_snapshot_seller refuses a change of a stamped one, one audit image per document would say
--      nothing). Run again, every statement updates no row (CI job db-upgrade requires six "UPDATE 0"; the pgTAP test
--      seller_snapshot/helpers.test.sql runs a copy, kept identical by scripts/__tests__/seller-snapshot-backfill-drift.test.mjs).
--   G. Read access is unchanged: the column is read with its document under the document's existing RLS (authenticated holds a table-level
--      SELECT on the six tables, no write grant). Every key is a column of public.companies every member already reads.
--
-- New: the six columns and their checks; private.seller_snapshot_stamp() and the six triggers party_snapshot_seller. No public function, no
-- permission, no error code, no table (scripts/rpc-signatures.json unchanged: 187).
-- Redefined (same signature, volatility, security definer, search_path, settings and grants): public.public_document_view(text) - latest
-- earlier body: 20270121000007_party_snapshot.sql.
set local lock_timeout = '5s';

-- ================================================================ the columns (A) and their check (B)
alter table public.sales_invoices add column seller_snapshot jsonb
  constraint sales_invoices_seller_snapshot_check check (seller_snapshot is null or (jsonb_typeof(seller_snapshot) = 'object'
    and coalesce(jsonb_typeof(seller_snapshot -> 'name') = 'string', false)));
alter table public.sales_returns add column seller_snapshot jsonb
  constraint sales_returns_seller_snapshot_check check (seller_snapshot is null or (jsonb_typeof(seller_snapshot) = 'object'
    and coalesce(jsonb_typeof(seller_snapshot -> 'name') = 'string', false)));
alter table public.sales_quotes add column seller_snapshot jsonb
  constraint sales_quotes_seller_snapshot_check check (seller_snapshot is null or (jsonb_typeof(seller_snapshot) = 'object'
    and coalesce(jsonb_typeof(seller_snapshot -> 'name') = 'string', false)));
alter table public.purchase_orders add column seller_snapshot jsonb
  constraint purchase_orders_seller_snapshot_check check (seller_snapshot is null or (jsonb_typeof(seller_snapshot) = 'object'
    and coalesce(jsonb_typeof(seller_snapshot -> 'name') = 'string', false)));
alter table public.vouchers add column seller_snapshot jsonb
  constraint vouchers_seller_snapshot_check check (seller_snapshot is null or (jsonb_typeof(seller_snapshot) = 'object'
    and coalesce(jsonb_typeof(seller_snapshot -> 'name') = 'string', false)));
alter table public.payroll_runs add column seller_snapshot jsonb
  constraint payroll_runs_seller_snapshot_check check (seller_snapshot is null or (jsonb_typeof(seller_snapshot) = 'object'
    and coalesce(jsonb_typeof(seller_snapshot -> 'name') = 'string', false)));

comment on column public.sales_invoices.seller_snapshot is 'T7-A1: the company (seller) as it was at the post (v1); null while draft. Never changes after.';
comment on column public.sales_returns.seller_snapshot is 'T7-A1: the company (seller) as it was at the return (v1), written at its insert. Never changes.';
comment on column public.sales_quotes.seller_snapshot is 'T7-A1: the company (seller) as it was when the quote left draft (v1); null while draft, cleared when it goes back to draft; never changes once converted.';
comment on column public.purchase_orders.seller_snapshot is 'T7-A1: the company (buyer on the order, the issuer of the document) as it was when the order left draft (v1); null while draft and for an order cancelled straight from draft, cleared when it goes back to draft; never changes once partly received, received, closed or cancelled.';
comment on column public.vouchers.seller_snapshot is 'T7-A1: the company as it was at the post (v1), every posted voucher; null while draft. Never changes after.';
comment on column public.payroll_runs.seller_snapshot is 'T7-A1: the company (employer) as it was at the approval (v1), the seller of every payslip of the run; null while draft. Never changes after.';

-- ================================================================ the trigger (C, D)
-- One function for the six tables (tg_table_name says when the document is issued and when it is frozen).
create or replace function private.seller_snapshot_stamp()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_issued boolean;
  v_old_issued boolean := false;
  v_frozen boolean := false;
  v_want jsonb;
begin
  -- whether the document is issued (C); one statement per table kind: PL/pgSQL plans a field reference of a record that has no such field
  -- as an error
  if tg_table_name in ('sales_invoices', 'vouchers') then
    v_issued := new.posted_at is not null;
  elsif tg_table_name = 'sales_returns' then
    v_issued := true;
  elsif tg_table_name = 'payroll_runs' then
    v_issued := new.approved_at is not null;
  elsif tg_table_name in ('sales_quotes', 'purchase_orders') then
    v_issued := new.status <> 'draft';
    -- a purchase order cancelled straight from draft (purchase_order_close: draft -> cancelled) was never sent: it keeps none (C)
    if tg_table_name = 'purchase_orders' and new.status = 'cancelled' then
      if tg_op = 'INSERT' then
        v_issued := false;
      elsif old.status = 'draft' then
        v_issued := false;
      end if;
    end if;
  else
    raise exception 'seller_snapshot_stamp: unexpected table %', tg_table_name;
  end if;

  if tg_op = 'UPDATE' then
    -- D: posted / approved / returned = frozen; an issued quote or order that may still be edited or go back to draft is not
    if tg_table_name in ('sales_invoices', 'vouchers') then
      v_old_issued := old.posted_at is not null;
      v_frozen := v_old_issued;
    elsif tg_table_name = 'sales_returns' then
      v_old_issued := true;
      v_frozen := true;
    elsif tg_table_name = 'payroll_runs' then
      v_old_issued := old.approved_at is not null;
      v_frozen := v_old_issued;
    elsif tg_table_name = 'sales_quotes' then
      v_old_issued := old.status <> 'draft';
      v_frozen := old.status = 'converted';
    else
      v_old_issued := old.status <> 'draft';
      v_frozen := old.status in ('partly_received', 'received', 'closed', 'cancelled');
    end if;
    if v_frozen then
      if new.seller_snapshot is distinct from old.seller_snapshot then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
          detail = jsonb_build_object('table', tg_table_name, 'reason', 'seller_snapshot_immutable')::text;
      end if;
      return new;
    end if;
  end if;

  -- C: what the rules give (never the value a writer sent)
  if not v_issued then
    v_want := null;
  elsif tg_op = 'INSERT' or not v_old_issued then
    -- B: the company's row now (v1, every key present)
    select jsonb_build_object('v', 1, 'name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                              'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                              'country', c.country, 'phone', c.phone, 'email', c.email)
      into v_want from public.companies c where c.id = new.company_id;
  else
    -- an issued, still-editable document keeps its stamp; only the trigger changes it (D)
    if new.seller_snapshot is distinct from old.seller_snapshot then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
        detail = jsonb_build_object('table', tg_table_name, 'reason', 'seller_snapshot_immutable')::text;
    end if;
    v_want := old.seller_snapshot;
  end if;
  new.seller_snapshot := v_want;
  return new;
end $$;
revoke execute on function private.seller_snapshot_stamp() from public, anon, authenticated;

create trigger party_snapshot_seller before insert or update on public.sales_invoices for each row execute function private.seller_snapshot_stamp();
create trigger party_snapshot_seller before insert or update on public.sales_returns for each row execute function private.seller_snapshot_stamp();
create trigger party_snapshot_seller before insert or update on public.sales_quotes for each row execute function private.seller_snapshot_stamp();
create trigger party_snapshot_seller before insert or update on public.purchase_orders for each row execute function private.seller_snapshot_stamp();
create trigger party_snapshot_seller before insert or update on public.vouchers for each row execute function private.seller_snapshot_stamp();
create trigger party_snapshot_seller before insert or update on public.payroll_runs for each row execute function private.seller_snapshot_stamp();

-- ================================================================ the backfill (F)
-- the triggers off around it: the guards refuse an UPDATE of a posted document, party_snapshot_seller refuses a change of a stamped one (D),
-- party_snapshot is left out of the way, and the audit image of each document would say nothing - the backfill is the one writer allowed
alter table public.sales_invoices disable trigger party_snapshot_seller, disable trigger party_snapshot, disable trigger sales_invoices_guard, disable trigger audit_sales_invoices;
alter table public.sales_returns disable trigger party_snapshot_seller, disable trigger party_snapshot, disable trigger sales_returns_guard, disable trigger audit_sales_returns;
alter table public.sales_quotes disable trigger party_snapshot_seller, disable trigger party_snapshot, disable trigger sales_quotes_guard, disable trigger audit_sales_quotes;
alter table public.purchase_orders disable trigger party_snapshot_seller, disable trigger party_snapshot, disable trigger audit_purchase_orders;
alter table public.vouchers disable trigger party_snapshot_seller, disable trigger party_snapshot, disable trigger vouchers_guard, disable trigger audit_vouchers;
alter table public.payroll_runs disable trigger party_snapshot_seller, disable trigger audit_payroll_runs;
-- ==== BEGIN BACKFILL A1-SELLER ====
update public.sales_invoices d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.posted_at is not null;
update public.sales_returns d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null;
update public.sales_quotes d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.status <> 'draft';
update public.purchase_orders d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.status not in ('draft', 'cancelled');
update public.vouchers d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.posted_at is not null;
update public.payroll_runs d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and (d.approved_at is not null or d.status = 'paid');
-- ==== END BACKFILL A1-SELLER ====
alter table public.sales_invoices enable trigger party_snapshot_seller, enable trigger party_snapshot, enable trigger sales_invoices_guard, enable trigger audit_sales_invoices;
alter table public.sales_returns enable trigger party_snapshot_seller, enable trigger party_snapshot, enable trigger sales_returns_guard, enable trigger audit_sales_returns;
alter table public.sales_quotes enable trigger party_snapshot_seller, enable trigger party_snapshot, enable trigger sales_quotes_guard, enable trigger audit_sales_quotes;
alter table public.purchase_orders enable trigger party_snapshot_seller, enable trigger party_snapshot, enable trigger audit_purchase_orders;
alter table public.vouchers enable trigger party_snapshot_seller, enable trigger party_snapshot, enable trigger vouchers_guard, enable trigger audit_vouchers;
alter table public.payroll_runs enable trigger party_snapshot_seller, enable trigger audit_payroll_runs;

-- ================================================================ public_document_view (E; latest earlier body: 20270121000007)
-- The body of 20270121000007 byte for byte, but for the lines marked "T7-A1": each document branch also reads its seller_snapshot (the payslip:
-- its run's), and `company` is built from it first (without the version key), else from the company's live row. The buyer part is unchanged.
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
  v_seller jsonb;                  -- T7-A1: the document's seller snapshot (null: none, the company's live row is read)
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
    select i.branch_id, i.customer_id, i.party_snapshot, i.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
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
    select r.branch_id, r.customer_id, r.party_snapshot, r.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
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
    select q.branch_id, q.customer_id, q.party_snapshot, q.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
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
    select o.branch_id, o.supplier_id, o.party_snapshot, o.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_party, v_seller, v_doc   -- T7-A1: + v_seller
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
    select l.branch_id, l.employee_id, r.seller_snapshot,   -- T7-A1: + the run's seller snapshot (a payslip is a line of its run)
           jsonb_build_object('number', r.number, 'month', to_char(r.month, 'YYYY-MM'), 'kind', r.kind, 'status', r.status, 'currency', 'SDG',
                              'salary_currency', l.salary_currency, 'salary_basic', l.salary_basic, 'days_served', l.days_served,
                              'absent_days', l.absent_days, 'late_minutes', l.late_minutes, 'overtime_hours', l.overtime_hours,
                              'basic', l.basic, 'absence', l.absence, 'late', l.late, 'overtime', l.overtime, 'allowances', l.allowances,
                              'deductions', l.deductions, 'adjustments', l.adjustments, 'advances', l.advances, 'net', l.net,
                              'paid_amount', l.paid_amount)
      into v_branch, v_employee, v_seller, v_doc   -- T7-A1: + v_seller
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
    select v.branch_id, v.party_id, v.party_snapshot, v.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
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

  -- T7-A1: the seller as the document was issued (its seller snapshot without the version key: the same ten keys); else (a draft quote or
  -- order, a document the backfill did not reach) the company as it is now, as before
  if v_seller is not null then
    v_company := v_seller - 'v';
  else
    -- M3: the name as before, and the identity the company prints on its documents (null = not set; nothing private, no id)
    select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                              'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                              'country', c.country, 'phone', c.phone, 'email', c.email)
      into v_company from public.companies c where c.id = v_link.company_id;
  end if;
  v_out := jsonb_build_object(
    'type', v_link.document_type,
    'company', v_company,   -- M3: was jsonb_build_object('name', <name>); T7-A1: the seller snapshot first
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
