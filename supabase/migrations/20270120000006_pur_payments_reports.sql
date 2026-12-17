-- T005 Task 6: supplier payments (سداد الموردين), the AP aging, the purchases summary and the owner dashboard, the DATABASE half (plan-T005
-- task-6 brief and carry; owner decisions of 2026-12-11: q1 = a supplier opening line is due on its date + the supplier's terms and a new advance is
-- a payment on the supplier's account; q8 = purchase figures are cost; a USD supplier invoice is booked at the rate of its date and its exchange
-- difference is realised at payment (this task)). The UI is T005 Task 11.
-- New RPCs (added to scripts/rpc-signatures.json): supplier_payment_post(uuid, jsonb), report_ap_aging(uuid, jsonb),
--   report_purchases_summary(uuid, jsonb).
-- New private helper: private.supplier_open_items(uuid, uuid, uuid[]) - the open-items rule of the supplier side, which 20270120000002 E names
--   ("the supplier open items of T005 Task 6") and which the payment's automatic plan, the AP aging, the dashboard and the opening undo read
--   (one rule, as private.customer_open_items is for the customers).
-- New views (the settlement registry's contract): private.settlement_purchase_invoices, private.settlement_supplier_credits,
--   private.settlement_purchase_returns. New column private.settlement_sources.voucher_type, public.vouchers.discount_amount.
-- Redefined (same signatures, volatility, security definer, search_path and grants; changes marked "T5-6" in the bodies):
--   private.allocate_settlement(uuid, uuid, jsonb, timestamptz)   latest earlier body: 20261215000005_acc_cash_vouchers.sql (A, C)
--   private.voucher_post_core(uuid, uuid, timestamptz, timestamptz) latest earlier body: 20270112000004_sales_receipts.sql (C)
--   public.voucher_save_draft(uuid, jsonb)                          latest earlier body: 20270120000002_pur_suppliers.sql (A, J)
--   public.voucher_post(uuid, uuid)                                 latest earlier body: 20270112000004_sales_receipts.sql (J)
--   public.purchase_invoice_cancel(uuid, uuid, text)                latest earlier body: 20270120000004_pur_invoices.sql (K; final fix wave A4:
--                                                                   the purchase_returns check is a static query)
--   private.voucher_named_debit_guard()                             latest earlier body: 20270113000014_sales_receipt_named_debits.sql (B)
--   private.journal_named_debit_guard()                             latest earlier body: 20270113000014_sales_receipt_named_debits.sql (B)
--   public.supplier_opening_undo(uuid, uuid, text)                  latest earlier body: 20270120000002_pur_suppliers.sql (H)
--   public.report_owner_dashboard(uuid, jsonb)                      latest earlier body: 20270113000018_sales_ar_aging_perf.sql (F)
-- Changed policies: vouchers_select, voucher_allocations_select (latest: 20261215000005), payment_attachments_insert on storage.objects
--   (latest: 20270112000007) (I). No new permission, no new top-level error code (VALIDATION_FAILED details only).
-- Decisions:
--  A. THE DIRECTION RULE (carry 1). private.settlement_sources.voucher_type says which voucher settles a document type (null = the classic pair:
--     a customer document by a receipt, a supplier document by a payment). private.allocate_settlement now also accepts a RECEIPT with party
--     supplier (a refund from the supplier) and refuses a line whose type has the other direction: VALIDATION_FAILED {field:'allocations',
--     code:'wrong_direction', line}; voucher_save_draft judges the same at save. Registered: purchase_invoice and supplier_credit (payment),
--     purchase_return (receipt). The customer types keep null (unchanged). The exchange difference keeps its formula (round(amount x rate_pay) -
--     round(amount x rate_doc)); voucher_post_core already books it by the VOUCHER's direction (a receipt gains when it is positive, a payment
--     loses), so a refund of a USD return received at a higher rate is a gain (4211), a payment of a USD invoice at a higher rate a loss (5511).
--  B. Sources. settlement_purchase_invoices: total = balance_due, open = posted (carry 2: a cancelled invoice keeps balance_due) with
--     balance_due > 0. settlement_supplier_credits: the mirror of settlement_customer_debits (a CREDIT line of the supplier that is not a purchase
--     invoice entry nor a reversal, in his currency; key = the journal line) - the supplier openings are named debts this way (brief); only
--     supplier_payment_post names one (the named-debit guard and its mark, extended), and its entry cannot be reversed while a POSTED payment
--     names one of its lines (IN_USE {reason:'has_settlements', document_type:'supplier_credit'}). settlement_purchase_returns (carry 3): open
--     while posted; what a receipt may still name = least(total - named refunds, the supplier's debit balance in the ledger company-wide), so a
--     refund already received on account or a return already netted against our debt is not refunded twice (exceeds_open); their sum too (L).
--     THE OPEN-ITEMS RULE (private.supplier_open_items): items we owe = posted invoices (balance_due - payment allocations) and credit lines
--     (amount - the payments naming them - for a supplier receipt's line, what it allocated to returns); debits on account (payments, purchase
--     returns, refunds paid) less those allocations are applied OLDEST FIRST (due nulls last, date, id); what is left is the supplier's
--     'advance'. sum(owed) - advance = the supplier's ledger balance (credit - debit). Due: invoice_date + terms; an opening line's own due date,
--     else its date + terms (q1); null terms = an invoice due on its date, a credit line never overdue.
--  C. supplier_payment_post(p_company_id, p_payment) - purchases.payment.post AND inventory.cost.view (company-level before anything else,
--     final fix wave 2; then at the box's branch, a replay: at the stored payment's branch; final fix wave A1, q8: its allocations and
--     refusals name purchase invoices and their amounts). A T002 'payment' voucher with party supplier
--     (number PAY-<branch>-<n>, source 'voucher') created and posted in one call by private.voucher_post_core, as customer_receipt_post does:
--     the journal, the allocations (private.allocate_settlement), the exchange difference and the cancel (voucher_cancel releases the
--     allocations) are the voucher's. Payload {request_id (required), supplier_id, cash_account_id, amount, currency?, payment_date?, reference?,
--     notes?, attachment_path?, discount_earned?, allocations?:[{document_type, document_id, amount}]}. The box is the supplier's currency or SDG
--     (cash_account_id/currency_mismatch); amount and discount_earned to the cent; payment_date not in the future; the period must be open. An
--     inactive supplier may still be paid. The supplier row is locked FOR NO KEY UPDATE (payments of one supplier queue; the opening undo takes it).
--     Idempotency (Review Focus 2): same request + same user + same payload = the stored result with replayed:true, nothing written; another
--     user = DUPLICATE {field:'request_id'}; another payload (or a payment of that request since cancelled) = request_id/conflict.
--     discount_earned (optional, same right): the voucher carries it (vouchers.discount_amount, payments to a supplier only); the party line takes
--     amount + discount, Cr 4214 «خصم مكتسب» (the company's active leaf account of that code, else discount_earned/account_missing) for the
--     discount in the box currency, and the allocations may take amount + discount (allocate_settlement's cap); they must take at least the
--     discount (discount_earned/exceeds_allocated {allocated}: a discount is never left on account).
--     The result {id, number, status, supplier_id, payment_date, cash_account_id, currency, amount, discount_earned, exchange_rate, amount_base,
--     journal_entry_id, reference, attachment_path, allocations:[{document_type, document_id, number, supplier_invoice_no, doc_date, currency,
--     amount, rate_doc, rate_pay, fx_diff_base}], unallocated (box currency; on the supplier's account), fx_diff_base (> 0 = fx_loss), warnings}.
--  D. Allocation. Explicit lines: purchase_invoice (the supplier's, on a branch the caller covers, posted, not dated after the payment:
--     before_invoice {invoice_date}; an SDG box pays a USD invoice only of a USD supplier, a USD box never an SDG one: currency_mismatch) or
--     supplier_credit (a live credit line of the supplier on a branch the caller covers, not after the payment: before_credit {credit_date}, from
--     a box of his currency, up to what it still owes: exceeds_open {document_id, open}); purchase_return = wrong_direction; another type =
--     unknown_document_type; duplicate / invalid {line}; the rest is allocate_settlement's. An EMPTY list = all on account: an advance, the
--     supplier's 2111 turns debit (owner q1). NO list = automatic, the O39 mirror: the oldest debt first, openings included, over the caller's
--     branches, dated on or before the payment; an invoice takes what it still owes after the debits on account (so a purchase return or an
--     earlier advance nets against it) and never more than what is not yet allocated to it; a credit line's part stays on account (the rule
--     applies it). An SDG payment to a USD supplier (the S29 mirror) settles USD invoices only and in full: amount/not_fully_allocated
--     {expected, rule:'invoices_only'}, allocations/exceeds_amount, or currency/usd_required_for_opening_balance.
--  E. report_ap_aging(p_company_id, p_filters {branch_ids?, supplier_id?, limit? 1..5000, totals_only?}) - the mirror of report_ar_aging
--     (VOLATILE, statement_timeout 15s, read-only). Rights: purchases.payment.post or purchases.suppliers.manage (else INSUFFICIENT_PERMISSION
--     {permission:'purchases.payment.post'}) AND inventory.cost.view (q8, the supplier_statement rule; ruling of this task, the brief names the
--     two purchases rights); `totals` only with reports.profit.view (absent otherwise; totals_only without it = INSUFFICIENT_PERMISSION
--     {permission:'reports.profit.view'}). Rows per supplier with something owed either way, by code: {supplier_id, code, name, currency,
--     balance (= his statement balance, credit - debit), not_due, d0_30, d31_60, d61_90, d90_plus (days PAST DUE), overdue, due_7d (owed and due
--     within 7 days, overdue included), advance}; with supplier_id also items [{kind 'invoice'|'credit', invoice_id, credit_id (the key a payment
--     names), number, supplier_invoice_no, source_type, entry_number, reference, currency, doc_date, due_date, days_past_due, amount, owed,
--     original, open}]. totals per currency (never summed across). Scope: the caller's branches narrowed by branch_ids (the AR known limit).
--  F. report_owner_dashboard: `recent` also lists posted purchase invoices (kind 'purchase_invoice', party = the supplier, amount = total in its
--     currency) for a caller who reads them (inventory.cost.view and purchases.invoice.post or purchases.order.create); `payables` stays and is
--     completed by payables_due_7d [{currency, amount (due within 7 days, overdue included), overdue, balance, suppliers}] from report_ap_aging
--     totals_only, inside the reports.profit.view block, for a caller who reads the AP aging. A cashier sees neither.
--  G. report_purchases_summary(p_company_id, p_filters {from?, to?, branch_ids?, group_by? 'supplier'|'item'|'day' (default day), supplier_id?,
--     limit?}) - inventory.cost.view, read-only, VOLATILE, 15s. Rows {key, label, invoices, purchases, returns, net} (+ code for supplier and
--     item, + qty in base units for item), amounts SDG: a document group uses total_base (tax included, extra costs excluded); item uses the
--     goods lines' line_total x the document's rate, rounded per line. A return (goods or price credit) belongs to its own date. totals =
--     the documents' {invoices, purchases, returns, net} over the window, whatever the grouping (a price credit note has no item line).
--  H. supplier_opening_undo (carry 4, narrowed as 20270120000002 E allows): refused (opening_id/not_reversible {reason:'paid'}) only when a
--     credit line of the opening no longer owes its whole amount in private.supplier_open_items over the company (a payment named it or a
--     debit on account - an unallocated payment, a purchase return - was applied to it). A payment allocated to an invoice no longer blocks it.
--  I. The receipt image (Bankak) of a supplier payment lives in the existing bucket 'payment-attachments'; the branch-scoped read policy
--     (20270113000019) reads it through vouchers under the caller's RLS, so vouchers_select / voucher_allocations_select let a holder of
--     purchases.payment.post read the supplier payments (and their invoice / credit allocations) of his branches, and the upload policy
--     accepts him.
--  Fix round 1 (review of dd271c1):
--  J. (m1) The generic voucher path (voucher_save_draft, voucher_post) naming a purchase document (purchase_invoice, supplier_credit,
--     purchase_return) needs purchases.payment.post AND inventory.cost.view at the voucher's branch, and purchases.payment.post at each
--     document's branch (INSUFFICIENT_PERMISSION / BRANCH_OUT_OF_SCOPE from private.authorize). The customer path is unchanged.
--  K. (I1) Lock order supplier -> invoice everywhere a supplier and his invoice are both locked: supplier_payment_post (supplier FOR NO KEY
--     UPDATE, then the documents in allocate_settlement) and now purchase_invoice_cancel (the supplier of the pre-read invoice FOR NO KEY
--     UPDATE before the invoice row; it used to lock invoice -> supplier and could deadlock with a payment allocating to that invoice).
--     Proved already consistent: purchase_invoice_post locks a DRAFT invoice -> the supplier, and a payment never waits on a draft row (it
--     names / plans posted invoices only, read after the post committed); purchase_return_post locks invoice -> supplier FOR KEY SHARE, which
--     does not conflict with FOR NO KEY UPDATE; voucher_post takes no supplier lock. A supplier RECEIPT (allocate_settlement) now locks the
--     supplier FOR NO KEY UPDATE before its return rows.
--  L. (m2) The SUM of the purchase_return lines of one supplier receipt is bounded by the supplier's debit balance (allocations/exceeds_open
--     {document_type:'purchase_return', open}); with L's supplier lock two concurrent refunds cannot both use the same balance. This closes the
--     known limit of B.
set local lock_timeout = '5s';

-- ================================================================ the direction of a settleable document (A)
alter table private.settlement_sources add column voucher_type text check (voucher_type is null or voucher_type in ('receipt', 'payment'));
comment on column private.settlement_sources.voucher_type is
  'T5-6: the voucher type that settles this document type; null = the classic pair (customer documents by a receipt, supplier documents by a payment)';

-- ================================================================ vouchers.discount_amount (C)
alter table public.vouchers add column discount_amount numeric(20, 4) not null default 0 check (discount_amount >= 0);
alter table public.vouchers add constraint vouchers_discount_payment_check
  check (discount_amount = 0 or (type = 'payment' and party_type = 'supplier'));

-- ================================================================ settlement relations + registry (B)
-- A posted purchase invoice: total = balance_due (what the supplier is owed for it, = its suppliers line); a cancelled one keeps its
-- balance_due, so is_open needs status 'posted'. Only purchase_invoices is in FROM (allocate_settlement locks that row FOR UPDATE).
create view private.settlement_purchase_invoices with (security_invoker = true) as
  select i.id, i.company_id, i.supplier_id as party_id, i.currency, i.exchange_rate, i.balance_due as total,
         (i.status = 'posted' and i.balance_due > 0) as is_open
    from public.purchase_invoices i;
revoke all on private.settlement_purchase_invoices from public, anon, authenticated;

-- A non-invoice CREDIT line of a supplier (an opening line, ...): the mirror of private.settlement_customer_debits (20270113000014 B). Only
-- journal_lines is in FROM; the supplier and the entry are scalar lookups.
create view private.settlement_supplier_credits with (security_invoker = true) as
  select l.id, l.company_id, l.party_id,
         (select s.currency from public.suppliers s where s.company_id = l.company_id and s.id = l.party_id) as currency,
         case when (select s.currency from public.suppliers s where s.company_id = l.company_id and s.id = l.party_id) = 'SDG' then 1::numeric
              else l.exchange_rate end as exchange_rate,
         case when (select s.currency from public.suppliers s where s.company_id = l.company_id and s.id = l.party_id) = 'SDG' then l.credit
              else l.amount_currency end as total,
         coalesce(l.credit > 0
                  and ((select s.currency from public.suppliers s where s.company_id = l.company_id and s.id = l.party_id) = 'SDG' or l.currency = 'USD')
                  and (select e.status = 'posted' and e.source_type not in ('reversal', 'purchase_invoice')
                         from public.journal_entries e where e.company_id = l.company_id and e.id = l.entry_id), false) as is_open
    from public.journal_lines l
   where l.party_type = 'supplier';
revoke all on private.settlement_supplier_credits from public, anon, authenticated;

-- A purchase return (a CREDIT document: the supplier owes it back), settled by a supplier RECEIPT. total = what is already named to it +
-- what may still be named = least(the return's total - the named refunds, the supplier's debit balance in the ledger, company-wide): so a
-- refund already received on account (it lowered the debit balance), or a return already netted against what we owe him, is not refunded twice.
create view private.settlement_purchase_returns with (security_invoker = true) as
  select r.id, r.company_id, r.supplier_id as party_id, r.currency, r.exchange_rate,
         private.document_allocated(r.company_id, 'purchase_return', r.id)
           + least(r.total - private.document_allocated(r.company_id, 'purchase_return', r.id),
                   greatest((select coalesce(sum(case when r.currency = 'SDG' then l.debit - l.credit
                                                      when l.currency = 'USD' and l.debit > 0 then l.amount_currency
                                                      when l.currency = 'USD' then -l.amount_currency else 0 end), 0)
                               from public.journal_lines l
                               join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                              where l.company_id = r.company_id and l.party_type = 'supplier' and l.party_id = r.supplier_id
                                and e.status = 'posted' and e.source_type <> 'reversal'), 0)) as total,
         r.status = 'posted' as is_open
    from public.purchase_returns r;
revoke all on private.settlement_purchase_returns from public, anon, authenticated;

insert into private.settlement_sources (document_type, relation, party_type, voucher_type) values
  ('purchase_invoice', 'private.settlement_purchase_invoices'::regclass, 'supplier', 'payment'),
  ('supplier_credit', 'private.settlement_supplier_credits'::regclass, 'supplier', 'payment'),
  ('purchase_return', 'private.settlement_purchase_returns'::regclass, 'supplier', 'receipt')
on conflict (document_type) do update set relation = excluded.relation, party_type = excluded.party_type, voucher_type = excluded.voucher_type;

-- ================================================================ private.voucher_named_debit_guard (latest earlier body: 20270113000014 H) (B)
-- T5-6: also guards 'supplier_credit' (a second trigger below); only supplier_payment_post names one (the same transaction-local mark).
create or replace function private.voucher_named_debit_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if current_setting('mizan.named_debit_voucher', true) is distinct from new.id::text then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'allocations', 'code', 'not_allowed', 'document_type',
                           -- T5-6: the named type of this draft
                           case when new.draft_allocations @> '[{"document_type": "customer_debit"}]'::jsonb then 'customer_debit'
                                else 'supplier_credit' end)))::text;
  end if;
  return new;
end $$;
revoke execute on function private.voucher_named_debit_guard() from public, anon, authenticated;
create trigger vouchers_named_credit_guard before insert or update of draft_allocations on public.vouchers
  for each row when (jsonb_typeof(new.draft_allocations) = 'array' and new.draft_allocations @> '[{"document_type": "supplier_credit"}]'::jsonb)
  execute function private.voucher_named_debit_guard();

-- ================================================================ private.journal_named_debit_guard (latest earlier body: 20270113000014 I) (B)
-- T5-6: a supplier credit line named by a POSTED payment holds its entry too (cancel the payment first).
create or replace function private.journal_named_debit_guard()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  v_type text;
begin
  select a.document_type into v_type
    from public.journal_lines l
    join public.voucher_allocations a on a.company_id = l.company_id and a.document_type in ('customer_debit', 'supplier_credit')   -- T5-6
                                     and a.document_id = l.id
    join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id and v.status = 'posted'
   where l.company_id = old.company_id and l.entry_id = old.id
   limit 1;
  if v_type is not null then
    raise exception using errcode = 'P0001', message = 'IN_USE',
      detail = jsonb_build_object('reason', 'has_settlements', 'document_type', v_type)::text;
  end if;
  return new;
end $$;
revoke execute on function private.journal_named_debit_guard() from public, anon, authenticated;

-- ================================================================ private.allocate_settlement (latest earlier body: 20261215000005) (A, C)
create or replace function private.allocate_settlement(p_company uuid, p_voucher uuid, p_allocations jsonb,
                                                       p_at timestamptz default null)
returns numeric
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_at timestamptz := coalesce(p_at, clock_timestamp());
  v_errors jsonb := '[]'::jsonb;
  a jsonb;
  v_i int := 0;
  v_dtype text;
  v_did uuid;
  v_amt numeric;
  v_src private.settlement_sources%rowtype;
  d_cur text;
  d_rate numeric;
  d_party uuid;
  d_total numeric;
  d_open boolean;
  v_usd_rate numeric;
  v_rate_pay numeric;
  v_total numeric := 0;
  v_susd numeric := 0;
  v_ssdg numeric := 0;
  v_seen text[] := '{}';
  v_diff numeric;
  v_sret numeric := 0;   -- T5-6 fix round 1 (m2): this receipt's purchase_return allocations
  v_rbal numeric;
begin
  select * into v from public.vouchers x where x.company_id = p_company and x.id = p_voucher;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- T5-6 (A): a receipt FROM a supplier settles the credit documents of the supplier (a purchase return)
  if not ((v.type = 'receipt' and v.party_type = 'customer') or (v.type = 'payment' and v.party_type = 'supplier')
          or (v.type = 'receipt' and v.party_type = 'supplier'))
     or v.exchange_rate is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'allocations', 'code', 'not_allowed')))::text;
  end if;
  if p_allocations is null or jsonb_typeof(p_allocations) <> 'array' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'allocations', 'code', 'invalid')))::text;
  end if;
  -- T5-6 fix round 1 (m2, I1): a receipt from a supplier serializes on the supplier row FIRST (the lock order supplier -> documents of
  -- supplier_payment_post and purchase_invoice_cancel), so its return lines are bounded by a balance no other refund of his is changing
  if v.type = 'receipt' and v.party_type = 'supplier' then
    perform 1 from public.suppliers s where s.company_id = p_company and s.id = v.party_id for no key update;
  end if;
  if v.currency = 'USD' then
    v_usd_rate := v.exchange_rate;
  end if;

  -- documents are locked in one deterministic order (type, id) whatever the order of the list, so two vouchers settling
  -- the same documents cannot deadlock (final review S1); errors keep the line number of the input list
  for a, v_i in
    select e, n::int from jsonb_array_elements(p_allocations) with ordinality t(e, n)
     order by (case when jsonb_typeof(e) = 'object' then e ->> 'document_type' end),
              lower(case when jsonb_typeof(e) = 'object' then e ->> 'document_id' end), n
  loop
    v_dtype := null; v_did := null; v_amt := null; d_cur := null; d_rate := null; d_party := null;
    d_total := null; d_open := null;
    begin
      if jsonb_typeof(a) <> 'object' or jsonb_typeof(a -> 'document_type') is distinct from 'string'
         or jsonb_typeof(a -> 'document_id') is distinct from 'string' or jsonb_typeof(a -> 'amount') is distinct from 'number' then
        raise exception 'x';
      end if;
      v_dtype := a ->> 'document_type';
      v_did := (a ->> 'document_id')::uuid;
      v_amt := (a ->> 'amount')::numeric;
      if v_amt <= 0 or v_amt <> round(v_amt, 4) or v_amt >= 1000000000000
         or (v_dtype || ':' || v_did::text) = any (v_seen) then
        raise exception 'x';
      end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid', 'line', v_i);
      continue;
    end;
    v_seen := v_seen || (v_dtype || ':' || v_did::text);

    select * into v_src from private.settlement_sources s where s.document_type = v_dtype;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'unknown_document_type', 'line', v_i);
      continue;
    elsif v_src.party_type <> v.party_type then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
      continue;
    elsif coalesce(v_src.voucher_type, case v_src.party_type when 'customer' then 'receipt' else 'payment' end) <> v.type then
      -- T5-6 (A): the direction rule. A document we are owed by the party is settled by a receipt, one we owe by a payment
      -- (settlement_sources.voucher_type; null = the classic pair: customer documents by a receipt, supplier documents by a payment)
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'wrong_direction', 'line', v_i);
      continue;
    end if;

    execute format('select d.currency, d.exchange_rate, d.party_id, d.total, d.is_open from %s d '
                   'where d.company_id = $1 and d.id = $2 for update', v_src.relation)
      into d_cur, d_rate, d_party, d_total, d_open using p_company, v_did;
    if d_cur is null then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_found', 'line', v_i);
      continue;
    elsif d_party is distinct from v.party_id then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
      continue;
    elsif not (d_cur = v.currency or (d_cur = 'USD' and v.currency = 'SDG')) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'currency_mismatch', 'line', v_i);
      continue;
    elsif not coalesce(d_open, false) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_open', 'line', v_i, 'document_id', v_did);
      continue;
    elsif private.document_allocated(p_company, v_dtype, v_did) + v_amt > d_total then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'line', v_i, 'document_id', v_did);
      continue;
    end if;

    if d_cur = 'SDG' then
      v_rate_pay := 1;
      v_ssdg := v_ssdg + v_amt;
    else
      if v_usd_rate is null then
        v_usd_rate := private.current_rate(p_company, 'USD', v_at);
      end if;
      v_rate_pay := v_usd_rate;
      v_susd := v_susd + v_amt;
    end if;
    -- the residual of the two base amounts (final review S1): what the document was booked at (amount x rate_doc) plus
    -- this difference is exactly what the settlement brings in (amount x rate_pay), so no 0.01 is left on the party
    v_diff := private.round_money(v_amt * v_rate_pay) - private.round_money(v_amt * d_rate);
    insert into public.voucher_allocations (company_id, voucher_id, branch_id, document_type, document_id, currency, amount,
                                            rate_doc, rate_pay, amount_base, fx_diff_base)
    values (p_company, p_voucher, v.branch_id, v_dtype, v_did, d_cur, v_amt, d_rate, v_rate_pay,
            private.round_money(v_amt * v_rate_pay), v_diff);
    v_total := v_total + v_diff;
    if v_dtype = 'purchase_return' then v_sret := v_sret + v_amt; end if;   -- T5-6 fix round 1 (m2)
  end loop;

  -- T5-6 fix round 1 (m2): the SUM of the purchase returns a supplier receipt names may not exceed what the supplier owes us (his debit
  -- balance in the ledger, company-wide, in his currency): each line is bounded by it (the view), and so are they together
  if jsonb_array_length(v_errors) = 0 and v_sret > 0 then
    select coalesce(sum(case when s.currency = 'SDG' then l.debit - l.credit when l.currency = 'USD' and l.debit > 0 then l.amount_currency
                             when l.currency = 'USD' then -l.amount_currency else 0 end), 0)
      into v_rbal
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
      join public.suppliers s on s.company_id = l.company_id and s.id = l.party_id
     where l.company_id = p_company and l.party_type = 'supplier' and l.party_id = v.party_id
       and e.status = 'posted' and e.source_type <> 'reversal';
    if v_sret > greatest(v_rbal, 0) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'document_type', 'purchase_return',
                                                 'open', greatest(v_rbal, 0));
    end if;
  end if;
  if jsonb_array_length(v_errors) = 0
     and (case when v.currency = 'SDG' then coalesce(private.round_money(v_susd * v_usd_rate), 0) + v_ssdg else v_susd end) > v.amount + v.discount_amount then   -- T5-6 (C): an earned discount settles too
    v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  return v_total;
end $$;
revoke execute on function private.allocate_settlement(uuid, uuid, jsonb, timestamptz) from public, anon, authenticated;

-- ================================================================ private.voucher_post_core (latest earlier body: 20270112000004) (C)
create or replace function private.voucher_post_core(p_company_id uuid, p_voucher_id uuid, p_at timestamptz, p_posted_at timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_to_branch uuid;
  v_at timestamptz;
  v_rate numeric;
  v_base numeric;
  v_d numeric := 0;
  v_cat_type text;
  v_acc public.accounts%rowtype;
  v_key text;
  v_all jsonb;
  v_final jsonb;
  v_party jsonb;
  v_plines jsonb;
  v_pside text;
  v_susd numeric := 0;
  v_rpay numeric;
  v_usd_base numeric;
  v_cashline jsonb;
  v_desc text;
  v_entry uuid;
  v_number text;
  v_warnings jsonb := '[]'::jsonb;
  v_age int;
  v_disc_acc uuid;   -- T5-6 (C): 4214 «خصم مكتسب»
begin
  -- the caller holds the voucher row FOR UPDATE and has judged permission, scope and status
  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id;

  -- state may have changed since the draft was saved
  select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v.cash_account_id;
  if not v_cash.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account_id', 'code', 'inactive')))::text;
  end if;
  if v.to_cash_account_id is not null then
    select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    if not v_to.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive')))::text;
    end if;
  end if;
  if v.counter_account_id is not null and v.type <> 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    if not found or v_acc.is_group or not v_acc.is_active or v_acc.system_key is not null or v_acc.is_control   -- CA
       or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;
  if v.type = 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    v_cat_type := v_acc.type;
    if v_cat_type is distinct from 'expense' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_expense')))::text;
    end if;
    if v_acc.system_key is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;

  -- one instant, one rate
  v_at := p_at;
  v_rate := private.current_rate(p_company_id, v.currency, v_at);
  v_base := private.round_money(v.amount * v_rate);
  update public.vouchers x set exchange_rate = v_rate, amount_base = v_base, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  if v.draft_allocations is not null and jsonb_array_length(v.draft_allocations) > 0 then
    v_d := private.allocate_settlement(p_company_id, v.id, v.draft_allocations, v_at);
    select coalesce(sum(al.amount) filter (where al.currency = 'USD'), 0), max(al.rate_pay) filter (where al.currency = 'USD')
      into v_susd, v_rpay
      from public.voucher_allocations al where al.company_id = p_company_id and al.voucher_id = v.id;
  end if;

  -- Lines in construction order; debits are then listed first, each side in construction order.
  -- The box line is in the box currency. A party line carries the party; with USD documents it is in USD at the voucher's
  -- USD rate (so the party account's amount_currency clears), an SDG adjustment line on the SAME party account brings its
  -- base to the documents' value (D = the sum of the differences: opposite side of the party line when D > 0, the same
  -- side when D < 0) and D goes to fx_gain / fx_loss (a receipt gains when D > 0, a payment loses).
  v_cashline := jsonb_build_object('account_id', v_cash.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                                   'branch_id', v.branch_id, case when v.type = 'receipt' then 'debit' else 'credit' end, v.amount);
  if v.type = 'transfer' then
    v_all := jsonb_build_array(
      jsonb_build_object('account_id', v_to.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                         'branch_id', v_to.branch_id, 'debit', v.amount),
      v_cashline);
  else
    v_pside := case when v.type = 'receipt' then 'credit' else 'debit' end;
    if v.party_id is not null then
      v_key := case v.party_type when 'customer' then 'ar' when 'supplier' then 'ap' else 'employee_advances' end;
      v_party := jsonb_build_object('account_key', v_key, 'branch_id', v.branch_id,
                                    'party_type', v.party_type, 'party_id', v.party_id);
      if v.currency = 'USD' then
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate, v_pside, v.amount + v.discount_amount));   -- T5-6 (C)
      elsif v_susd > 0 then
        v_usd_base := private.round_money(v_susd * v_rpay);
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rpay, v_pside, v_susd));
        if v.amount + v.discount_amount - v_usd_base > 0 then   -- T5-6 (C)
          v_plines := v_plines || jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                                                                   v_pside, v.amount + v.discount_amount - v_usd_base));
        end if;
      else
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, v_pside, v.amount + v.discount_amount));   -- T5-6 (C)
      end if;
    else
      v_plines := jsonb_build_array(jsonb_build_object('account_id', v.counter_account_id, 'currency', v.currency,
                                    'exchange_rate', v_rate, 'branch_id', v.branch_id, v_pside, v.amount));
    end if;
    if v.type = 'receipt' then
      v_all := jsonb_build_array(v_cashline) || v_plines;
    else
      v_all := v_plines || jsonb_build_array(v_cashline);
    end if;
    -- T5-6 (C): an earned discount (a supplier payment only): the party line above took amount + discount, the discount is credited to the
    -- company's account 4214 «خصم مكتسب» (an active leaf account; found by its code, as 5112 is) in the box currency at the voucher's rate
    if v.discount_amount > 0 then
      select a.id into v_disc_acc from public.accounts a
       where a.company_id = p_company_id and a.code = '4214' and not a.is_group and a.is_active;
      if v_disc_acc is null then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'discount_earned', 'code', 'account_missing', 'account_code', '4214')))::text;
      end if;
      v_all := v_all || jsonb_build_array(jsonb_build_object('account_id', v_disc_acc, 'currency', v.currency, 'exchange_rate', v_rate,
                                                             'branch_id', v.branch_id, 'credit', v.discount_amount));
    end if;
    if v_d <> 0 then
      v_all := v_all || jsonb_build_array(
        v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                      case when v_d > 0 then (case when v_pside = 'credit' then 'debit' else 'credit' end) else v_pside end,
                                      abs(v_d)),
        jsonb_build_object('account_key', case when (v.type = 'receipt') = (v_d > 0) then 'fx_gain' else 'fx_loss' end,
                           'branch_id', v.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                           case when (v.type = 'receipt') = (v_d > 0) then 'credit' else 'debit' end, abs(v_d)));
    end if;
  end if;
  select coalesce(jsonb_agg(e order by n) filter (where e ? 'debit'), '[]'::jsonb)
         || coalesce(jsonb_agg(e order by n) filter (where e ? 'credit'), '[]'::jsonb)
    into v_final from jsonb_array_elements(v_all) with ordinality as t(e, n);

  v_desc := left(case v.type when 'receipt' then 'سند قبض' when 'payment' then 'سند صرف'
                              when 'expense' then 'مصروف' else 'تحويل بين الصناديق' end
                 || coalesce(' - ' || v.notes, ''), 500);
  v_entry := private.post_journal(p_company_id, v.branch_id, v.voucher_date, 'voucher', v.id, v_desc, v_final);

  v_number := private.next_number(p_company_id, v.branch_id, v.type);
  update public.vouchers x
     set status = 'posted', number = v_number, journal_entry_id = v_entry, draft_allocations = null,
         posted_at = coalesce(p_posted_at, v_at), posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'post', 'vouchers', v.id, v_number,
    jsonb_build_object('type', v.type, 'amount', v.amount, 'currency', v.currency, 'exchange_rate', v_rate,
                       'entry_id', v_entry, 'fx_diff_base', v_d, 'discount_amount', v.discount_amount));   -- T5-6 (C)

  if v.currency <> 'SDG' then
    v_age := private.rate_age_minutes(p_company_id, v.currency, v_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v.currency, 'age_minutes', v_age));
    end if;
  end if;
  return jsonb_build_object('id', v.id, 'number', v_number, 'status', 'posted', 'journal_entry_id', v_entry, 'warnings', v_warnings);
end $$;
revoke execute on function private.voucher_post_core(uuid, uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- ================================================================ voucher_save_draft (latest earlier body: 20270120000002) (A)
create or replace function public.voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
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
    if not found then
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
      -- is a payload error, not a soft one); employee: checked from T005 Task 7, when public.employees exists.
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pid))) then
        v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found');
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
  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

revoke execute on function public.voucher_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.voucher_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ voucher_post (latest earlier body: 20270112000004) (J, fix round 1 m1)
create or replace function public.voucher_post(p_company_id uuid, p_voucher_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_to_branch uuid;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;
  -- T002A: a retry of a post that succeeded (lost response): the same result, nothing written
  if v.status = 'posted' and v.client_request_id is not null and v.posted_by is not distinct from auth.uid() then
    return jsonb_build_object('id', v.id, 'number', v.number, 'status', 'posted', 'journal_entry_id', v.journal_entry_id,
                              'warnings', '[]'::jsonb, 'replayed', true);
  end if;
  if v.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;
  -- T5-6 fix round 1 (m1): a draft naming a purchase document is posted only with the rights of supplier_payment_post AND
  -- inventory.cost.view, at the voucher's branch and at each document's branch (voucher_save_draft judges the same)
  if jsonb_typeof(v.draft_allocations) = 'array'
     and exists (select 1 from jsonb_array_elements(v.draft_allocations) e
                  where e ->> 'document_type' in ('purchase_invoice', 'supplier_credit', 'purchase_return')) then
    perform private.authorize(p_company_id, 'purchases.payment.post', v.branch_id);
    perform private.authorize(p_company_id, 'inventory.cost.view', v.branch_id);
    perform private.authorize(p_company_id, 'purchases.payment.post', x.b)
       from (select coalesce(pi.branch_id, pr.branch_id, jl.branch_id) as b
               from jsonb_array_elements(v.draft_allocations) e
               left join public.purchase_invoices pi on e ->> 'document_type' = 'purchase_invoice' and pi.company_id = p_company_id
                                                    and pi.id = (e ->> 'document_id')::uuid
               left join public.purchase_returns pr on e ->> 'document_type' = 'purchase_return' and pr.company_id = p_company_id
                                                   and pr.id = (e ->> 'document_id')::uuid
               left join public.journal_lines jl on e ->> 'document_type' = 'supplier_credit' and jl.company_id = p_company_id
                                                and jl.id = (e ->> 'document_id')::uuid) x
      where x.b is not null;
  end if;

  return private.voucher_post_core(p_company_id, p_voucher_id, clock_timestamp());
end $$;
revoke execute on function public.voucher_post(uuid, uuid) from public, anon;
grant execute on function public.voucher_post(uuid, uuid) to authenticated;

-- ================================================================ private.supplier_open_items (B; new: the open-items rule of the supplier side)
-- (supplier_id, kind, doc_id, doc_date, due_date, branch_id, amount, owed); amounts in the supplier's currency; owed = what WE still owe.
-- p_supplier null = every supplier; p_branches null = every branch, else only the invoices, ledger lines and vouchers of those branches.
--   kind 'invoice': a posted purchase invoice with balance_due > 0 (a cancelled invoice keeps its balance_due: status filters it out);
--                   amount = base = balance_due - the allocations of posted vouchers in scope; due = invoice_date + the supplier's terms.
--   kind 'credit':  a CREDIT line of the supplier's ledger in a posted entry that is neither a purchase invoice entry nor a reversal (an opening
--                   line, a refund received from the supplier, a manual entry); doc_id = the journal line (the 'supplier_credit' key);
--                   amount = the line; base = the line - the payments naming it (supplier_credit allocations) - for the line of a supplier
--                   RECEIPT, what that receipt allocated to purchase returns (it is paired with the return's debit, not owed); due = an opening
--                   line's own due date, else the entry date + the supplier's terms (null terms = no due date).
--   kind 'advance': one row when the debits on account exceed every item: amount = all debits on account, owed = the part nothing absorbed
--                   (an advance paid, a purchase return not yet used). It is what the supplier owes US.
-- Debits on account U = the DEBIT lines of the same entries (payments, purchase returns, refunds paid to him) - the payment allocations to
-- the invoices - the payments naming credit lines - the receipts' allocations to purchase returns; applied OLDEST FIRST over the items' bases
-- (due nulls last, date, id): the customer rule (private.customer_open_items, 20270113000018) with the sides swapped. So a purchase return
-- nets against the oldest debt, and sum(owed) - advance = the supplier's ledger balance (credit - debit) over the scope.
-- Reads only; the callers authorize.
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
    select i.supplier_id as sid, i.id, i.branch_id, i.invoice_date, i.invoice_date + s.payment_terms_days as due,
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

-- ================================================================ supplier_payment_post (C; new)
create or replace function public.supplier_payment_post(p_company_id uuid, p_payment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzspay$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_hash text;
  v_prev public.vouchers%rowtype;
  v_replay boolean := false;
  v_sup public.suppliers%rowtype;
  v_sup_id uuid;
  v_box public.cash_accounts%rowtype;
  v_box_id uuid;
  v_amount numeric;
  v_disc numeric := 0;
  v_total numeric;
  v_date date;
  v_today date;
  v_ref text;
  v_notes text;
  v_att text;
  v_auto boolean := true;
  v_list jsonb := '[]'::jsonb;
  v_a jsonb;
  v_i int := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_doc uuid;
  v_amt numeric;
  v_at timestamptz;
  v_rate numeric;
  v_left numeric;
  v_susd numeric := 0;
  v_ssdg numeric := 0;
  v_take numeric;
  v_icur text;
  v_idate date;
  v_istatus text;
  v_cdate date;
  v_owed numeric;
  v_taken numeric;
  r record;
  v_id uuid;
  v_post jsonb;
  v_scope uuid[];
  v_res jsonb;
begin
  perform private.authorize(p_company_id, 'purchases.payment.post');
  -- final fix wave 2: cost view first, company-level, so no payload (a missing or garbled box included) reaches the allocation refusals
  -- that name purchase documents and their open amounts; the box's / stored payment's branch is judged again below (A1)
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_payment is null or jsonb_typeof(p_payment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'payment', 'code', 'invalid')))::text;
  end if;

  -- the request id first: a repeat is answered before anything is judged again (Review Focus 2)
  if coalesce(jsonb_typeof(p_payment -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_payment -> 'request_id') <> 'string' or (p_payment ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_payment ->> 'request_id')::uuid;
  v_hash := md5((p_payment - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('supplier_payment_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'purchases.payment.post', v_prev.branch_id);
    -- final fix wave A1: the stored result names purchase invoices and their amounts (q8: cost), as the voucher path requires
    perform private.authorize(p_company_id, 'inventory.cost.view', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash or v_prev.status <> 'posted' or v_prev.type <> 'payment'
       or v_prev.party_type is distinct from 'supplier' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_id := v_prev.id;
  else
    -- the box (scope is judged the moment it is found)
    if coalesce(jsonb_typeof(p_payment -> 'cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'cash_account_id') <> 'string' or (p_payment ->> 'cash_account_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    else
      v_box_id := (p_payment ->> 'cash_account_id')::uuid;
      select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = v_box_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
        v_box_id := null;
      else
        perform private.authorize(p_company_id, 'purchases.payment.post', v_box.branch_id);
        -- final fix wave A1: open purchase invoices (numbers, amounts, exceeds_open {open}) are cost (q8); the generic voucher path
        -- (voucher_save_draft / voucher_post) already requires inventory.cost.view at the box's branch
        perform private.authorize(p_company_id, 'inventory.cost.view', v_box.branch_id);
        if not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        end if;
      end if;
    end if;

    -- the supplier: company-wide (no branch restriction); an inactive supplier may still be paid (20270120000002 C). Locked FOR NO KEY UPDATE:
    -- the payments of one supplier queue, and supplier_opening_undo takes the same lock
    if coalesce(jsonb_typeof(p_payment -> 'supplier_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'supplier_id') <> 'string' or (p_payment ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup_id := (p_payment ->> 'supplier_id')::uuid;
      select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_sup_id for no key update;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'not_found');
        v_sup_id := null;
      end if;
    end if;

    -- currency: the box's; the box must be in the supplier's currency or SDG (an SDG box pays dollar invoices at the rate of the payment date)
    if coalesce(jsonb_typeof(p_payment -> 'currency'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'currency') <> 'string' or (p_payment ->> 'currency') not in ('SDG', 'USD') then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
      elsif v_box_id is not null and (p_payment ->> 'currency') <> v_box.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
      end if;
    end if;
    if v_box_id is not null and v_sup_id is not null and v_box.currency <> v_sup.currency and v_box.currency <> 'SDG' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
    end if;

    -- amount and the earned discount: to the cent in SDG and USD (the receipts' rule)
    if coalesce(jsonb_typeof(p_payment -> 'amount'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'amount') <> 'number' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_payment ->> 'amount')::numeric;
      if v_amount <= 0 or v_amount >= 1000000000000 or v_amount <> round(v_amount, 2) then
        v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
        v_amount := null;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'discount_earned'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'discount_earned') <> 'number'
         or (p_payment ->> 'discount_earned')::numeric < 0 or (p_payment ->> 'discount_earned')::numeric >= 1000000000000
         or (p_payment ->> 'discount_earned')::numeric <> round((p_payment ->> 'discount_earned')::numeric, 2) then
        v_errors := v_errors || jsonb_build_object('field', 'discount_earned', 'code', 'invalid');
      else
        v_disc := (p_payment ->> 'discount_earned')::numeric;
        if v_disc > 0 and not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.code = '4214'
                                                                         and not a.is_group and a.is_active) then
          v_errors := v_errors || jsonb_build_object('field', 'discount_earned', 'code', 'account_missing', 'account_code', '4214');
        end if;
      end if;
    end if;

    -- date
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    v_date := v_today;
    if coalesce(jsonb_typeof(p_payment -> 'payment_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_payment -> 'payment_date') <> 'string' or (p_payment ->> 'payment_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          raise exception 'x';
        end if;
        v_date := (p_payment ->> 'payment_date')::date;
        if v_date > v_today then
          v_errors := v_errors || jsonb_build_object('field', 'payment_date', 'code', 'future');
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'payment_date', 'code', 'invalid');
        v_date := v_today;
      end;
    end if;

    -- texts (the voucher rules); the attachment is the receipt image (Bankak) in the existing bucket, '<company_id>/...'
    if coalesce(jsonb_typeof(p_payment -> 'reference'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'reference') = 'string' and char_length(btrim(p_payment ->> 'reference')) <= 120 then
        v_ref := nullif(btrim(p_payment ->> 'reference'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'notes') = 'string' and char_length(btrim(p_payment ->> 'notes')) <= 500 then
        v_notes := nullif(btrim(p_payment ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'attachment_path'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'attachment_path') = 'string'
         and char_length(p_payment ->> 'attachment_path') <= 500
         and (p_payment ->> 'attachment_path') like (p_company_id::text || '/_%')
         and (p_payment ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
        v_att := p_payment ->> 'attachment_path';
      else
        v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
      end if;
    end if;

    -- explicit allocations [{document_type, document_id, amount}] (amount in the document currency, at most 2 decimals)
    if coalesce(jsonb_typeof(p_payment -> 'allocations'), 'null') <> 'null' then
      v_auto := false;
      if jsonb_typeof(p_payment -> 'allocations') <> 'array' or jsonb_array_length(p_payment -> 'allocations') > 500 then
        v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
      else
        for v_a in select e from jsonb_array_elements(p_payment -> 'allocations') e loop
          v_i := v_i + 1;
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'amount') is distinct from 'number'
             or jsonb_typeof(v_a -> 'document_type') is distinct from 'string' or jsonb_typeof(v_a -> 'document_id') is distinct from 'string'
             or (v_a ->> 'document_id') !~ c_uuid then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
            continue;
          end if;
          v_dtype := v_a ->> 'document_type';
          v_doc := (v_a ->> 'document_id')::uuid;
          v_amt := (v_a ->> 'amount')::numeric;
          if v_amt <= 0 or v_amt <> round(v_amt, 2) or v_amt >= 1000000000000 then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
          elsif (v_dtype || ':' || v_doc::text) = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'duplicate');
          elsif v_dtype = 'purchase_return' then
            -- the direction rule (A): a return is what the supplier owes us; a payment never names it (a supplier receipt does)
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'wrong_direction');
          elsif v_dtype = 'purchase_invoice' then
            select i.currency, i.invoice_date, i.status into v_icur, v_idate, v_istatus from public.purchase_invoices i
             where i.company_id = p_company_id and i.id = v_doc and i.supplier_id is not distinct from v_sup_id
               and private.can_access_branch(p_company_id, i.branch_id);
            if not found then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
            elsif v_istatus <> 'posted' then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_open', 'document_id', v_doc);
            elsif v_idate > v_date then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_invoice', 'invoice_date', v_idate);
            elsif v_box_id is not null and v_sup_id is not null
                  and not (v_icur = v_box.currency or (v_icur = 'USD' and v_box.currency = 'SDG' and v_sup.currency = 'USD')) then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
            else
              v_list := v_list || jsonb_build_object('document_type', 'purchase_invoice', 'document_id', v_doc, 'amount', v_amt);
              if v_icur = 'USD' then v_susd := v_susd + v_amt; else v_ssdg := v_ssdg + v_amt; end if;
            end if;
          elsif v_dtype = 'supplier_credit' then
            -- a live credit line of THIS supplier (an opening line, ...) on a branch the caller covers, in his currency
            select l.entry_date into v_cdate
              from public.journal_lines l
              join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
             where l.company_id = p_company_id and l.id = v_doc and l.party_type = 'supplier' and l.party_id = v_sup_id and l.credit > 0
               and e.status = 'posted' and e.source_type not in ('reversal', 'purchase_invoice')
               and (v_sup.currency = 'SDG' or l.currency = 'USD')
               and private.can_access_branch(p_company_id, l.branch_id);
            if not found then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
            elsif v_cdate > v_date then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_credit', 'credit_date', v_cdate);
            elsif v_box_id is not null and v_box.currency <> v_sup.currency then
              -- the S29 mirror: an SDG payment to a USD supplier settles USD invoices only; a USD opening is paid from a USD box
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
            else
              -- at most what the line still owes (after the payments naming it and the debits on account oldest first, company-wide)
              select o.owed into v_owed from private.supplier_open_items(p_company_id, v_sup_id) o where o.kind = 'credit' and o.doc_id = v_doc;
              if v_amt > coalesce(v_owed, 0) then
                v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'exceeds_open', 'document_id', v_doc,
                                                           'open', coalesce(v_owed, 0));
              else
                v_list := v_list || jsonb_build_object('document_type', 'supplier_credit', 'document_id', v_doc, 'amount', v_amt);
                v_ssdg := v_ssdg + case when v_sup.currency = 'SDG' then v_amt else 0 end;
                v_susd := v_susd + case when v_sup.currency = 'USD' then v_amt else 0 end;
              end if;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'unknown_document_type');
          end if;
          v_seen := v_seen || (v_dtype || ':' || v_doc::text);
        end loop;
      end if;
    end if;

    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- one instant: the rate in force on the PAYMENT date (private.sales_rate_at, the receipts' rule) for the plan and the posting alike
    v_at := private.sales_rate_at(p_company_id, v_date);
    if v_box.currency = 'SDG' and v_sup.currency = 'USD' then
      v_rate := private.current_rate(p_company_id, 'USD', v_at);
    end if;
    v_total := v_amount + v_disc;   -- what settles: the money and the earned discount (C)

    -- the automatic plan (D): the OLDEST DEBT first, openings included (the O39 mirror), over the caller's branches, dated on or before the
    -- payment: the supplier's items still owed in private.supplier_open_items (an invoice: what it still owes after the debits on account,
    -- so a purchase return or an earlier advance nets against it; never above what is not yet allocated to it), ordered by due date (nulls
    -- last), date, a credit line before an invoice of the same day, posting time, number, id. A credit line's part stays on account.
    if v_auto then
      v_left := v_total;
      select array_agg(b.id) into v_scope from public.branches b
       where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id);
      for r in
        select x.kind, x.id, x.open from (
          select o.kind, o.doc_id as id,
                 case when o.kind = 'invoice'
                      then least(o.owed, i.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', i.id)) else o.owed end as open,
                 o.due_date as due, o.doc_date as dt, case when o.kind = 'invoice' then 1 else 0 end as k, i.posted_at as pa, i.number as num
            from private.supplier_open_items(p_company_id, v_sup.id, v_scope) o
            left join public.purchase_invoices i on o.kind = 'invoice' and i.company_id = p_company_id and i.id = o.doc_id
           where o.kind in ('invoice', 'credit') and o.owed > 0 and o.doc_date <= v_date
             and not (o.kind = 'credit' and v_box.currency = 'SDG' and v_sup.currency = 'USD')) x
         order by x.due nulls last, x.dt, x.k, x.pa, x.num collate "C", x.id
      loop
        exit when v_left <= 0;
        continue when r.open <= 0;
        if r.kind = 'credit' then
          v_take := least(r.open, v_left);     -- on account, applied to this line by the open-items rule
          v_left := v_left - v_take;
          continue;
        end if;
        if v_sup.currency = 'USD' and v_box.currency = 'SDG' then
          -- the largest take whose round_money(dollars x rate) the payment covers (the receipts' rule, + 0.005 for a retry with 'expected')
          v_take := least(r.open, trunc((v_total + 0.005) / v_rate, 4) - v_susd);
          while v_take > 0 and private.round_money((v_susd + v_take) * v_rate) > v_total loop
            v_take := v_take - 0.0001;
          end loop;
          exit when v_take <= 0;
          v_susd := v_susd + v_take;
          v_left := v_total - private.round_money(v_susd * v_rate);
        else
          v_take := least(r.open, v_left);
          v_left := v_left - v_take;
          if v_sup.currency = 'USD' then v_susd := v_susd + v_take; else v_ssdg := v_ssdg + v_take; end if;
        end if;
        v_list := v_list || jsonb_build_object('document_type', 'purchase_invoice', 'document_id', r.id, 'amount', v_take);
      end loop;
    end if;

    -- the S29 mirror: an SDG payment to a USD supplier settles USD INVOICES only and in full (no SDG party line on a USD supplier)
    if v_box.currency = 'SDG' and v_sup.currency = 'USD' and v_total is distinct from private.round_money(v_susd * v_rate) then
      if v_auto and v_susd = 0 and exists (select 1 from private.supplier_open_items(p_company_id, v_sup.id) o where o.kind = 'credit' and o.owed > 0) then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'usd_required_for_opening_balance');
      elsif private.round_money(v_susd * v_rate) > v_total then
        v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount',
                                                   'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
      else
        v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'not_fully_allocated',
                                                   'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
      end if;
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- C: an earned discount settles debts: what the allocations take (in the box currency) must cover it, else it would sit on account
    if v_disc > 0 then
      v_taken := case when v_box.currency = 'USD' then v_susd
                      else v_ssdg + coalesce(private.round_money(v_susd * coalesce(v_rate, private.current_rate(p_company_id, 'USD', v_at))), 0) end;
      if v_taken < v_disc then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'discount_earned', 'code', 'exceeds_allocated', 'allocated', v_taken)))::text;
      end if;
    end if;

    v_id := gen_random_uuid();
    -- only this RPC may carry 'supplier_credit' allocations (private.voucher_named_debit_guard, the customer_receipt_post mark)
    perform set_config('mizan.named_debit_voucher', v_id::text, true);
    insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                                 amount, discount_amount, reference, notes, attachment_path, draft_allocations, created_by, client_request_id, request_hash)
    values (v_id, p_company_id, v_box.branch_id, 'payment', 'draft', v_date, v_box.id, 'supplier', v_sup.id, v_box.currency,
            case when v_box.currency = 'SDG' then 1 end, v_amount, v_disc, v_ref, v_notes, v_att,
            case when jsonb_array_length(v_list) > 0 then v_list end, v_uid, v_req, v_hash);
    perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
    v_post := private.voucher_post_core(p_company_id, v_id, v_at, clock_timestamp());
    perform set_config('mizan.named_debit_voucher', '', true);
  end if;

  -- the result, from the stored rows (a replay returns the same figures)
  select jsonb_build_object(
    'id', v.id, 'number', v.number, 'status', v.status, 'supplier_id', v.party_id, 'payment_date', v.voucher_date,
    'cash_account_id', v.cash_account_id, 'currency', v.currency, 'amount', v.amount, 'discount_earned', v.discount_amount,
    'exchange_rate', v.exchange_rate, 'amount_base', v.amount_base, 'journal_entry_id', v.journal_entry_id,
    'reference', v.reference, 'attachment_path', v.attachment_path,
    'allocations', coalesce(al.list, '[]'::jsonb),
    'unallocated', v.amount + v.discount_amount
                   - case when v.currency = 'USD' then al.usd else al.sdg + coalesce(private.round_money(al.usd * al.rate_usd), 0) end,
    'fx_diff_base', al.fx)
    into v_res
    from public.vouchers v
    cross join lateral (
      select jsonb_agg(jsonb_build_object('document_type', a.document_type, 'document_id', a.document_id, 'number', i.number,
                                          'supplier_invoice_no', i.supplier_invoice_no, 'doc_date', coalesce(i.invoice_date, l.entry_date),
                                          'currency', a.currency, 'amount', a.amount, 'rate_doc', a.rate_doc, 'rate_pay', a.rate_pay,
                                          'fx_diff_base', a.fx_diff_base)
                       order by coalesce(i.invoice_date, l.entry_date), i.posted_at nulls first, i.number collate "C", a.document_id) as list,
             coalesce(sum(a.amount) filter (where a.currency = 'SDG'), 0) as sdg,
             coalesce(sum(a.amount) filter (where a.currency = 'USD'), 0) as usd,
             max(a.rate_pay) filter (where a.currency = 'USD') as rate_usd,
             coalesce(sum(a.fx_diff_base), 0) as fx
        from public.voucher_allocations a
        left join public.purchase_invoices i on a.document_type = 'purchase_invoice' and i.company_id = a.company_id and i.id = a.document_id
        left join public.journal_lines l on a.document_type = 'supplier_credit' and l.company_id = a.company_id and l.id = a.document_id
       where a.company_id = v.company_id and a.voucher_id = v.id) al
   where v.company_id = p_company_id and v.id = v_id;

  if v_replay then
    return v_res || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
  end if;
  perform private.audit_event(p_company_id, 'supplier_payment_post', 'vouchers', v_id, v_res ->> 'number',
    jsonb_build_object('supplier_id', v_sup.id, 'amount', v_amount, 'discount_earned', v_disc, 'currency', v_box.currency,
                       'allocations', jsonb_array_length(v_res -> 'allocations'), 'auto', v_auto));
  return v_res || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzspay$;
revoke execute on function public.supplier_payment_post(uuid, jsonb) from public, anon;
grant execute on function public.supplier_payment_post(uuid, jsonb) to authenticated;

-- ================================================================ supplier_opening_undo (latest earlier body: 20270120000002) (H)
create or replace function public.supplier_opening_undo(p_company_id uuid, p_opening_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_reason text;
  v_o public.supplier_openings%rowtype;
  v_sup uuid;
  v_entry uuid;
begin
  v_member := private.authorize(p_company_id, 'accounting.opening');
  if not exists (select 1 from public.company_members m where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'owner')::text;
  end if;
  v_reason := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if p_opening_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'invalid')))::text;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));
  select o.supplier_id into v_sup from public.supplier_openings o where o.company_id = p_company_id and o.id = p_opening_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_sup for no key update;   -- payments of the supplier queue
  select * into v_o from public.supplier_openings o where o.company_id = p_company_id and o.id = p_opening_id for update;
  perform private.authorize(p_company_id, 'accounting.opening', v_o.branch_id);
  if v_o.status <> 'posted' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_o.status)::text;
  end if;
  -- O12: a closed fiscal year is final (fiscal_year_close takes the same opening lock)
  if exists (select 1 from public.fiscal_years f
              where f.company_id = p_company_id and f.status = 'closed' and v_o.entry_date between f.start_date and f.end_date) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'period', 'code', 'year_closed')))::text;
  end if;
  -- T5-6 (H): untouched only, the customer rule (20270113000005 G): every credit line of the opening still owes its whole amount in
  -- private.supplier_open_items over the whole company (no payment named it, no debit on account was applied to it)
  if exists (select 1 from public.journal_lines l
               left join private.supplier_open_items(p_company_id, v_sup) x on x.kind = 'credit' and x.doc_id = l.id
              where l.company_id = p_company_id and l.entry_id = v_o.journal_entry_id and l.party_type = 'supplier' and l.credit > 0
                and (x.doc_id is null or x.owed <> x.amount)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'paid')))::text;
  end if;

  v_entry := private.reverse_journal(p_company_id, v_o.journal_entry_id, v_o.entry_date, v_reason);
  update public.supplier_openings o
     set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason, undo_entry_id = v_entry
   where o.company_id = p_company_id and o.id = v_o.id and o.status = 'posted';
  perform private.audit_event(p_company_id, 'supplier_opening_undo', 'supplier_openings', v_o.id, null,
    jsonb_build_object('supplier_id', v_o.supplier_id, 'reason', v_reason, 'entry_id', v_o.journal_entry_id, 'undo_entry_id', v_entry));
  return jsonb_build_object('id', v_o.id, 'status', 'undone', 'undo_entry_id', v_entry);
end $$;
revoke execute on function public.supplier_opening_undo(uuid, uuid, text) from public, anon;
grant execute on function public.supplier_opening_undo(uuid, uuid, text) to authenticated;

-- ================================================================ purchase_invoice_cancel (latest earlier body: 20270120000004) (K, fix round 1 I1)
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
    -- 3. consumed (Review Focus 3): the goods are gone when the warehouse (batch) holds less than the invoice received there, or the company less
    --    than it received of the item; refused whatever allow_negative_stock says (read under the item locks)
    for r in select l.line_no, x.item_id, x.batch_id, x.q, x.bal
               from (select m.item_id, m.batch_id, sum(m.qty) as q, min(m.source_line_id::text)::uuid as line_id,
                            coalesce((select sb.qty from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_doc.warehouse_id
                                        and sb.item_id = m.item_id and sb.batch_id is not distinct from m.batch_id), 0) as bal
                       from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
                      group by m.item_id, m.batch_id) x
               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.bal < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_strip_nulls(jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'batch_id', r.batch_id,
                                                        'received', trim_scale(r.q), 'available', trim_scale(greatest(r.bal, 0))))::text;
      end if;
    end loop;
    for r in select l.line_no, x.item_id, x.q,
                    coalesce((select sum(sb.qty) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
                               where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit'), 0) as cq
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
    -- 4. the period of today
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    perform private.assert_period_open(p_company_id, v_today);

    -- the goods back to the supplier, move for move, at EXACTLY the cost they came in at (decision J)
    for r in select m.item_id, m.batch_id, m.source_line_id, m.qty, k.cost_amount
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      -- the receipt's own amount: the invoice entry is reversed below; when the item's value cannot carry it, the engine itself posts and records
      -- the shortfall (its cost difference on this move, decision J)
      perform private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.qty, null,
                'purchase_return', 'purchase_invoice', v_doc.id, r.source_line_id, v_at, r.cost_amount);
    end loop;
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);

    -- the orders take back what this invoice received (decision H)
    update public.purchase_order_lines ol
       set received_qty = greatest(ol.received_qty - x.q, 0)
      from (select l.order_line_id, sum(round(l.base_qty / pl.factor, 6)) as q
              from public.purchase_invoice_lines l join public.purchase_order_lines pl on pl.company_id = l.company_id and pl.id = l.order_line_id
             where l.company_id = p_company_id and l.invoice_id = v_doc.id group by l.order_line_id) x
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
  perform private.audit_event(p_company_id, 'purchase_invoice_cancel', 'purchase_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was', v_was, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzpi_cancel$;
revoke execute on function public.purchase_invoice_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.purchase_invoice_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ report_ap_aging (E; new: the mirror of report_ar_aging, 20270113000018)
create or replace function public.report_ap_aging(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzapag$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_sup uuid;
  v_limit int := 1000;
  v_scope uuid[];
  v_nall int;
  v_today date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
  v_tot boolean := false;
  v_profit boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- who reads it (E): purchases.payment.post or purchases.suppliers.manage, AND inventory.cost.view (q8: what the company owes for purchases
  -- is cost; supplier_statement's rule); the totals (and totals_only) also need reports.profit.view
  if not (private.has_permission(p_company_id, 'purchases.payment.post') or private.has_permission(p_company_id, 'purchases.suppliers.manage')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'purchases.payment.post')::text;
  end if;
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;
  v_profit := private.has_permission(p_company_id, 'reports.profit.view');
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k not in ('branch_ids', 'supplier_id', 'limit', 'totals_only') then
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'supplier_id') <> 'string' or (v_f ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup := (v_f ->> 'supplier_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
       or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 5000 then
      v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'totals_only'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'totals_only') <> 'boolean'
       or ((v_f -> 'totals_only') = 'true'::jsonb and coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null') then
      v_errors := v_errors || jsonb_build_object('field', 'totals_only', 'code', 'invalid');
    else
      v_tot := (v_f -> 'totals_only') = 'true'::jsonb;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_tot and not v_profit then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'reports.profit.view')::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  -- the caller's branches of this company, then the requested ones inside them (the accounting reports' rule)
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;

  -- ONE pass over the open items of every supplier (private.supplier_open_items; null = every branch). Suppliers are company-wide.
  with it as (
    select o.supplier_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.branch_id, o.amount, o.owed,
           -- a credit line without a due date (null payment terms) is never overdue (the O38 mirror); an invoice without one is due on its date
           case when o.kind = 'credit' and o.due_date is null then 0 else v_today - coalesce(o.due_date, o.doc_date) end as dpd
      from private.supplier_open_items(p_company_id, v_sup, case when cardinality(v_scope) = v_nall then null else v_scope end) o),
  itc as not materialized (
    select t.supplier_id,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd > 90), 0) as b4,
           -- due within 7 days, overdue included (the dashboard's payables_due_7d); a credit line without a due date never falls due
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd >= -7 and not (t.kind = 'credit' and t.due_date is null)), 0) as d7,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance'), 0) as owed,
           coalesce(sum(t.owed) filter (where t.kind = 'advance'), 0) as adv
      from it t
     group by t.supplier_id),
  agg as (
    select s.id, s.code, s.name, s.currency, x.nd, x.b1, x.b2, x.b3, x.b4, x.d7, x.owed, x.adv
      from public.suppliers s join itc x on x.supplier_id = s.id
     where s.company_id = p_company_id),
  fin as (
    select agg.*, agg.b1 + agg.b2 + agg.b3 + agg.b4 as overdue, row_number() over (order by agg.code collate "C", agg.id) as rn
      from agg where agg.owed > 0 or agg.adv > 0)
  select case when v_tot then '[]'::jsonb else (select coalesce(jsonb_agg(jsonb_build_object('supplier_id', f.id, 'code', f.code, 'name', f.name, 'currency', f.currency,
                                                       'balance', f.owed - f.adv, 'not_due', f.nd, 'd0_30', f.b1, 'd31_60', f.b2, 'd61_90', f.b3,
                                                       'd90_plus', f.b4, 'overdue', f.overdue, 'due_7d', f.d7, 'advance', f.adv)
                                    || case when v_sup is null then '{}'::jsonb else jsonb_build_object('items', (
                                         select coalesce(jsonb_agg(jsonb_build_object(
                                                  'kind', t.kind, 'invoice_id', case when t.kind = 'invoice' then t.doc_id end,
                                                  'credit_id', case when t.kind = 'credit' then t.doc_id end,
                                                  'number', pi.number, 'supplier_invoice_no', pi.supplier_invoice_no,
                                                  'source_type', case when t.kind = 'invoice' then 'purchase_invoice' else je.source_type end,
                                                  'entry_number', je.number, 'reference', ol.reference, 'currency', f.currency,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed,
                                                  'original', case when t.kind = 'invoice' then pi.balance_due else t.amount end,
                                                  -- what a payment may still name: an invoice up to what is not yet allocated, a credit line up to what it owes
                                                  'open', case when t.kind = 'invoice'
                                                               then greatest(pi.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', t.doc_id), 0)
                                                               else coalesce(w.owed, 0) end)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.purchase_invoices pi on t.kind = 'invoice' and pi.company_id = p_company_id and pi.id = t.doc_id
                                           left join public.journal_lines jl on t.kind = 'credit' and jl.company_id = p_company_id and jl.id = t.doc_id
                                           left join public.journal_entries je on je.company_id = p_company_id and je.id = jl.entry_id
                                           left join public.supplier_opening_lines ol on je.source_type = 'supplier_opening' and ol.company_id = p_company_id
                                                                                     and ol.opening_id = je.source_id and ol.line_no = jl.line_no
                                           left join private.supplier_open_items(p_company_id, f.id) w on t.kind = 'credit' and w.kind = 'credit' and w.doc_id = t.doc_id
                                          where t.supplier_id = f.id and t.kind <> 'advance' and t.owed > 0)) end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_limit) end,
         case when v_tot then false else (select count(*) > v_limit from fin) end,
         (select coalesce(jsonb_agg(t.j order by t.currency), '[]'::jsonb) from (
            select f.currency, jsonb_build_object('currency', f.currency, 'suppliers', count(*), 'balance', sum(f.owed - f.adv), 'not_due', sum(f.nd),
                                                  'd0_30', sum(f.b1), 'd31_60', sum(f.b2), 'd61_90', sum(f.b3), 'd90_plus', sum(f.b4),
                                                  'overdue', sum(f.overdue), 'due_7d', sum(f.d7), 'advance', sum(f.adv)) as j
              from fin f group by f.currency) t)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('as_of', v_today, 'branch_scoped', cardinality(v_scope) < v_nall, 'rows', v_rows, 'truncated', v_trunc)
         || case when v_profit then jsonb_build_object('totals', v_totals) else '{}'::jsonb end;
end $mzapag$;
revoke execute on function public.report_ap_aging(uuid, jsonb) from public, anon;
grant execute on function public.report_ap_aging(uuid, jsonb) to authenticated;

-- ================================================================ report_purchases_summary (G; new)
create or replace function public.report_purchases_summary(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzpsum$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_group text := 'day';
  v_sup uuid;
  v_a record;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  -- every figure of a purchase document is cost (q8): inventory.cost.view, read-only
  v_member := private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'group_by'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'group_by') <> 'string' or (v_f ->> 'group_by') not in ('supplier', 'item', 'day') then
      v_errors := v_errors || jsonb_build_object('field', 'group_by', 'code', 'invalid');
    else
      v_group := v_f ->> 'group_by';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'supplier_id') <> 'string' or (v_f ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup := (v_f ->> 'supplier_id')::uuid;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- the other keys (branch_ids, from, to, limit; an unknown key, from > to) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'group_by' - 'supplier_id', 'purchases');

  with inv as (
    select i.id, i.branch_id, i.supplier_id, i.invoice_date as d, i.total_base as amt, i.exchange_rate as rate
      from public.purchase_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to and (v_sup is null or i.supplier_id = v_sup)),
  ret as (
    select r.id, r.branch_id, r.supplier_id, r.return_date as d, r.total_base as amt, r.exchange_rate as rate
      from public.purchase_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches)
       and r.return_date between v_a.o_from and v_a.o_to and (v_sup is null or r.supplier_id = v_sup)),
  -- one row per document (day / supplier) or per line (item: goods lines, line_total x the document's rate rounded per line, base quantity)
  src as (
    select case v_group when 'day' then x.d::text else x.supplier_id::text end as key, x.id as inv_id, x.amt as pur, 0::numeric as ret, null::numeric as qty
      from inv x where v_group <> 'item'
    union all
    select case v_group when 'day' then y.d::text else y.supplier_id::text end, null, 0, y.amt, null
      from ret y where v_group <> 'item'
    union all
    select l.item_id::text, x.id, private.round_money(l.line_total * x.rate), 0, l.base_qty
      from inv x join public.purchase_invoice_lines l on l.company_id = p_company_id and l.invoice_id = x.id
     where v_group = 'item'
    union all
    select l.item_id::text, null, 0, private.round_money(l.line_total * y.rate), -l.base_qty
      from ret y join public.purchase_return_lines l on l.company_id = p_company_id and l.return_id = y.id
     where v_group = 'item'),
  g as (
    select s.key, count(distinct s.inv_id) as invoices, sum(s.pur) as pur, sum(s.ret) as ret, sum(s.qty) as qty
      from src s group by s.key),
  lab as (
    select g.*,
           case v_group when 'day' then g.key
                        when 'supplier' then (select su.name from public.suppliers su where su.company_id = p_company_id and su.id = g.key::uuid)
                        else (select it.name_ar from public.items it where it.company_id = p_company_id and it.id = g.key::uuid) end as label,
           case v_group when 'supplier' then (select su.code from public.suppliers su where su.company_id = p_company_id and su.id = g.key::uuid)
                        when 'item' then (select it.code from public.items it where it.company_id = p_company_id and it.id = g.key::uuid) end as code
      from g),
  fin as (
    select lab.*, row_number() over (order by case when v_group = 'day' then lab.key end,
                                              lab.pur - lab.ret desc, lab.label collate "C", lab.key) as rn
      from lab)
  select (select coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'invoices', f.invoices, 'purchases', f.pur,
                                                       'returns', f.ret, 'net', f.pur - f.ret)
                                    || case when v_group = 'supplier' then jsonb_build_object('code', f.code)
                                            when v_group = 'item' then jsonb_build_object('code', f.code, 'qty', f.qty) else '{}'::jsonb end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_a.o_limit),
         (select count(*) > v_a.o_limit from fin),
         -- the totals are the DOCUMENTS' (total_base) whatever the grouping: item rows count goods lines only (a price credit note has no line)
         jsonb_build_object('invoices', (select count(*) from inv), 'purchases', (select coalesce(sum(amt), 0) from inv),
                            'returns', (select coalesce(sum(amt), 0) from ret),
                            'net', (select coalesce(sum(amt), 0) from inv) - (select coalesce(sum(amt), 0) from ret))
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'group_by', v_group, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzpsum$;
revoke execute on function public.report_purchases_summary(uuid, jsonb) from public, anon;
grant execute on function public.report_purchases_summary(uuid, jsonb) to authenticated;

-- ================================================================ report_owner_dashboard (latest earlier body: 20270113000018) (F)
create or replace function public.report_owner_dashboard(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzdash$
declare
  v_member uuid;
  v_a record;
  v_month date;
  v_sub jsonb := '{}'::jsonb;              -- the branch filter passed on to the reports this one reads
  v_res jsonb;
  v_x jsonb;
  v_nall int;
  v_alerts jsonb := '[]'::jsonb;
  v_age int;
  v_n int;
  v_ends timestamptz;
  v_ap text;
  v_ap_ids uuid[];
  v_pur boolean;   -- T5-6 (F): the caller reads purchase invoices (inventory.cost.view and a purchases right, their RLS rule)
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.sales_report_args(p_company_id, v_member, p_filters, 'dash');
  v_month := date_trunc('month', v_a.o_today)::date;
  if coalesce(jsonb_typeof(p_filters -> 'branch_ids'), 'null') = 'array' and jsonb_array_length(p_filters -> 'branch_ids') > 0 then
    v_sub := jsonb_build_object('branch_ids', to_jsonb(v_a.o_branches));
    if cardinality(v_a.o_branches) = 0 then
      v_sub := jsonb_build_object('branch_ids', jsonb_build_array(gen_random_uuid()));   -- nothing requested is visible: an empty scope downstream too
    end if;
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;
  v_res := jsonb_build_object('as_of', v_a.o_today, 'branch_scoped', cardinality(v_a.o_branches) < v_nall);

  -- sales (decision A)
  if private.has_permission(p_company_id, 'sales.invoice.create') or private.has_permission(p_company_id, 'sales.invoice.post')
     or private.has_permission(p_company_id, 'reports.profit.view') then
    with inv as (
      select i.branch_id, i.invoice_date as d, i.total_base as amt
        from public.sales_invoices i
       where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
         and i.invoice_date between v_month and v_a.o_today),
    ret as (
      select r.branch_id, r.return_date as d, r.total_base as amt
        from public.sales_returns r
       where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_month and v_a.o_today),
    br as (
      select b.id, b.name_ar as name,
             coalesce((select sum(inv.amt) from inv where inv.branch_id = b.id and inv.d = v_a.o_today), 0)
               - coalesce((select sum(ret.amt) from ret where ret.branch_id = b.id and ret.d = v_a.o_today), 0) as today,
             coalesce((select sum(inv.amt) from inv where inv.branch_id = b.id), 0)
               - coalesce((select sum(ret.amt) from ret where ret.branch_id = b.id), 0) as month
        from public.branches b
       where b.company_id = p_company_id and b.id = any (v_a.o_branches))
    select jsonb_build_object(
             'sales_today', coalesce((select sum(br.today) from br), 0),
             'invoices_today', (select count(*) from inv where inv.d = v_a.o_today),
             'branch_sales', coalesce((select jsonb_agg(jsonb_build_object('branch_id', br.id, 'name', br.name, 'today', br.today, 'month', br.month)
                                                 order by br.today desc, br.name collate "C") from br), '[]'::jsonb))
      into v_x;
    v_res := v_res || v_x;

    -- the latest operations: posted invoices, returns, posted customer receipts (PRD 07 §3); T5-6 (F): and posted purchase invoices for a caller
    -- who reads them (q8: inventory.cost.view and purchases.invoice.post or purchases.order.create, the purchase_invoices_select rule)
    v_pur := private.has_permission(p_company_id, 'inventory.cost.view')
             and (private.has_permission(p_company_id, 'purchases.invoice.post') or private.has_permission(p_company_id, 'purchases.order.create'));
    select coalesce(jsonb_agg(t.j order by t.at desc, t.id), '[]'::jsonb) into v_x
      from (
        (select i.posted_at as at, i.id,
                jsonb_build_object('kind', 'sales_invoice', 'id', i.id, 'number', i.number, 'at', i.posted_at, 'party', cu.name,
                                   'amount', i.total, 'currency', i.currency) as j
           from public.sales_invoices i join public.customers cu on cu.company_id = i.company_id and cu.id = i.customer_id
          where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
          order by i.posted_at desc limit 10)
        union all
        (select r.created_at, r.id,
                jsonb_build_object('kind', 'sales_return', 'id', r.id, 'number', r.number, 'at', r.created_at, 'party', cu.name,
                                   'amount', r.total, 'currency', r.currency)
           from public.sales_returns r join public.customers cu on cu.company_id = r.company_id and cu.id = r.customer_id
          where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches)
          order by r.created_at desc limit 10)
        union all
        (select v.posted_at, v.id,
                jsonb_build_object('kind', 'receipt', 'id', v.id, 'number', v.number, 'at', v.posted_at, 'party', cu.name,
                                   'amount', v.amount, 'currency', v.currency)
           from public.vouchers v join public.customers cu on cu.company_id = v.company_id and cu.id = v.party_id
          where v.company_id = p_company_id and v.type = 'receipt' and v.status = 'posted' and v.party_type = 'customer'
            and v.branch_id = any (v_a.o_branches)
          order by v.posted_at desc limit 10)
        union all
        -- T5-6 (F)
        (select pi.posted_at, pi.id,
                jsonb_build_object('kind', 'purchase_invoice', 'id', pi.id, 'number', pi.number, 'at', pi.posted_at, 'party', su.name,
                                   'amount', pi.total, 'currency', pi.currency)
           from public.purchase_invoices pi join public.suppliers su on su.company_id = pi.company_id and su.id = pi.supplier_id
          where v_pur and pi.company_id = p_company_id and pi.status = 'posted' and pi.branch_id = any (v_a.o_branches)
          order by pi.posted_at desc limit 10)
        order by 1 desc, 2 limit 10) t;
    v_res := v_res || jsonb_build_object('recent', v_x);
  end if;

  -- receivables (report_ar_aging, as the caller). S6: the totals only, the rows are not built
  if private.has_permission(p_company_id, 'sales.customers.view') then
    v_x := public.report_ar_aging(p_company_id, v_sub || '{"totals_only":true}');
    v_res := v_res || jsonb_build_object('receivables', coalesce((
      select jsonb_agg(jsonb_build_object('currency', t ->> 'currency', 'balance', (t ->> 'balance')::numeric, 'overdue', (t ->> 'overdue')::numeric,
                                          'not_due', (t ->> 'not_due')::numeric, 'customers', (t ->> 'customers')::int) order by t ->> 'currency')
        from jsonb_array_elements(v_x -> 'totals') t), '[]'::jsonb));
  end if;

  -- profit, cash, payables (decision B, C)
  if private.has_permission(p_company_id, 'reports.profit.view') then
    begin
      v_x := public.report_income_statement(p_company_id, v_sub || jsonb_build_object('from', v_month, 'to', v_a.o_today));
      v_res := v_res || jsonb_build_object('net_profit_month', (v_x -> 'totals' ->> 'net_income')::numeric,
                                           'profit_month', jsonb_build_object('revenue', (v_x -> 'totals' ->> 'revenue')::numeric,
                                                                              'expense', (v_x -> 'totals' ->> 'expense')::numeric,
                                                                              'net_income', (v_x -> 'totals' ->> 'net_income')::numeric));
    exception when sqlstate 'P0001' then
      if sqlerrm <> 'INSUFFICIENT_PERMISSION' then
        raise;
      end if;
    end;

    v_x := public.report_cash_movement(p_company_id, v_sub || jsonb_build_object('from', v_a.o_today, 'to', v_a.o_today));
    v_res := v_res || jsonb_build_object('cash_balances', jsonb_build_object(
      'total', (v_x -> 'totals' ->> 'closing')::numeric,
      'boxes', coalesce((select jsonb_agg(jsonb_build_object('cash_account_id', b ->> 'cash_account_id', 'name', b ->> 'name', 'kind', b ->> 'kind',
                                                             'currency', b ->> 'currency', 'branch_name', b ->> 'branch_name',
                                                             'balance', (b ->> 'closing')::numeric)
                                          || case when b ? 'currency_amounts'
                                                  then jsonb_build_object('currency_balance', (b -> 'currency_amounts' ->> 'closing')::numeric)
                                                  else '{}'::jsonb end)
                           from jsonb_array_elements(v_x -> 'rows') b), '[]'::jsonb)));

    select a.code into v_ap from public.accounts a where a.company_id = p_company_id and a.system_key = 'ap';
    -- R20 (fix wave 1, E1 I-6): the AP lines of a RESTRICTED entry (an opening Dr inventory / Cr AP, a manual stock purchase) carry stock cost; for a
    -- caller without inventory.cost.view whose scan holds such a line the block is ABSENT (decision C), as report_balance_sheet refuses the same scan
    select coalesce(array_agg(a.id), '{}'::uuid[]) into v_ap_ids
      from public.accounts a where a.company_id = p_company_id and v_ap is not null and starts_with(a.code, v_ap);
    if not private.report_scope_restricted(p_company_id, v_a.o_branches, null, 'infinity'::date, v_ap_ids, null, false) then
      v_res := v_res || jsonb_build_object('payables', coalesce((
        select sum(l.credit - l.debit)
          from public.journal_lines l
         where l.company_id = p_company_id and l.account_id = any (v_ap_ids) and l.branch_id = any (v_a.o_branches)), 0));
    end if;
    -- T5-6 (F): what falls due within 7 days (overdue included), per currency, from report_ap_aging's totals (totals_only, as the caller): for a
    -- caller who reads the AP aging (purchases.payment.post or purchases.suppliers.manage, and inventory.cost.view)
    if (private.has_permission(p_company_id, 'purchases.payment.post') or private.has_permission(p_company_id, 'purchases.suppliers.manage'))
       and private.has_permission(p_company_id, 'inventory.cost.view') then
      v_x := public.report_ap_aging(p_company_id, v_sub || '{"totals_only":true}');
      v_res := v_res || jsonb_build_object('payables_due_7d', coalesce((
        select jsonb_agg(jsonb_build_object('currency', t ->> 'currency', 'amount', (t ->> 'due_7d')::numeric, 'overdue', (t ->> 'overdue')::numeric,
                                            'balance', (t ->> 'balance')::numeric, 'suppliers', (t ->> 'suppliers')::int) order by t ->> 'currency')
          from jsonb_array_elements(v_x -> 'totals') t), '[]'::jsonb));
    end if;
  end if;

  -- quantities (every member)
  v_x := public.report_low_stock(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  v_res := v_res || jsonb_build_object('low_stock_count', (select count(distinct x ->> 'item_id') from jsonb_array_elements(v_x -> 'rows') x));
  v_x := public.report_expiry(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  v_res := v_res || jsonb_build_object('expiring_count', jsonb_array_length(v_x -> 'rows'));

  -- alerts (decision D)
  v_age := private.rate_age_minutes(p_company_id, 'USD', now());
  if v_age is null or v_age > 1440 then
    v_alerts := v_alerts || jsonb_build_object('code', 'fx_stale', 'age_minutes', v_age);
  end if;
  select count(*)::int into v_n from public.sync_issues s
   where s.company_id = p_company_id and s.status = 'open' and s.branch_id = any (v_a.o_branches);
  if v_n > 0 then
    v_alerts := v_alerts || jsonb_build_object('code', 'sync_issues', 'count', v_n);
  end if;
  v_x := public.report_negative_stock(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  if jsonb_array_length(v_x -> 'rows') > 0 then
    v_alerts := v_alerts || jsonb_build_object('code', 'negative_stock', 'count', jsonb_array_length(v_x -> 'rows'));
  end if;
  select coalesce(c.subscription_ends_at, c.trial_ends_at) into v_ends from public.companies c where c.id = p_company_id;
  if v_ends is not null and v_ends < now() + interval '7 days' then
    v_alerts := v_alerts || jsonb_build_object('code', 'subscription_ending', 'ends_at', v_ends);
  end if;

  return v_res || jsonb_build_object('alerts', v_alerts);
end $mzdash$;
revoke execute on function public.report_owner_dashboard(uuid, jsonb) from public, anon;
grant execute on function public.report_owner_dashboard(uuid, jsonb) to authenticated;

-- ================================================================ who reads a supplier payment and its receipt image (I)
-- vouchers_select / voucher_allocations_select (latest earlier bodies: 20261215000005, final review I1): a member holding
-- purchases.payment.post also reads the supplier PAYMENTS of his branches (and their allocations), so the payment screen and the receipt image
-- (payment_attachments_select reads vouchers under the caller's RLS, 20270113000019) work for him. CHANGED: the marked T5-6 alternative;
-- its allocations to purchase invoices and supplier credits also need inventory.cost.view (final fix wave A1, q8).
drop policy if exists vouchers_select on public.vouchers;
create policy vouchers_select on public.vouchers
  for select to authenticated using (
    ((select private.has_permission(company_id, 'cash.vouchers.post'))
     or (select private.has_permission(company_id, 'cash.expense.post'))
     or (select private.has_permission(company_id, 'reports.profit.view'))
     or (type = 'payment' and party_type = 'supplier' and (select private.has_permission(company_id, 'purchases.payment.post'))))   -- T5-6
    and ((select private.can_access_branch(company_id, branch_id))
         or exists (select 1 from public.cash_accounts d
                     where d.company_id = vouchers.company_id and d.id = vouchers.to_cash_account_id
                       and private.can_access_branch(d.company_id, d.branch_id))));
drop policy if exists voucher_allocations_select on public.voucher_allocations;
create policy voucher_allocations_select on public.voucher_allocations
  for select to authenticated using (
    ((select private.has_permission(company_id, 'cash.vouchers.post'))
     or (select private.has_permission(company_id, 'cash.expense.post'))
     or (select private.has_permission(company_id, 'reports.profit.view'))
     or ((select private.has_permission(company_id, 'purchases.payment.post'))                                                       -- T5-6
         and (select private.has_permission(company_id, 'inventory.cost.view'))                       -- final fix wave A1 (q8: cost)
         and document_type in ('purchase_invoice', 'supplier_credit')))
    and (select private.can_access_branch(company_id, branch_id)));

-- payment_attachments_insert (latest earlier body: 20270112000007 I): a member holding purchases.payment.post uploads the receipt image of a
-- supplier payment into his company's folder. CHANGED: the marked T5-6 permission; the select policy (20270113000019) is unchanged.
drop policy if exists payment_attachments_insert on storage.objects;
create policy payment_attachments_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'payment-attachments' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.invoice.create')
                  or private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.receipt.post')
                  or private.has_permission(((storage.foldername(name))[1])::uuid, 'purchases.payment.post')   -- T5-6
             else false end));
