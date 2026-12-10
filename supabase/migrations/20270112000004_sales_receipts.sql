-- T004 Task 4: customer receipts and receivables, the DATABASE half (PRD 04 §5, PRD 07 §3, TRD 03 §6 / §10).
-- New: the RPCs customer_receipt_post and report_ar_aging; the private helpers private.voucher_post_core, private.customer_open_items and
-- private.customer_receipt_result; the column vouchers.request_hash. Redefined (same signature and result): private.check_credit, now a reader of
-- private.customer_open_items (fix wave 1: one open-items rule, E1 m-1). Redefined (same signature, grants kept): voucher_post, now the authorization / replay / status prologue around
-- private.voucher_post_core, whose body is the previous voucher_post body (20261218000002) byte for byte except that the posting instant is a parameter
-- (p_at: the instant of the rate and of the allocations; p_posted_at: the posted_at stamp, default p_at).
-- No permission is added: sales.receipt.post (owner, branch_manager, accountant, external_accountant) and sales.customers.view exist.
-- Decisions:
--  A. A receipt IS a T002 receipt voucher (type 'receipt', party customer, number RCV-<branch>-<n>, source 'voucher'): one call creates and posts it through
--     the same posting code as voucher_post (private.voucher_post_core), so its journal, its allocations (private.allocate_settlement), its exchange difference
--     and its cancel (voucher_cancel, which releases the allocations) are the voucher's. What this task adds is the customer side: the customer's checks, the
--     automatic allocation and sales.receipt.post instead of cash.vouchers.post.
--  B. Payload {request_id (REQUIRED uuid), customer_id, cash_account_id, amount, currency?, receipt_date?, reference?, notes?, attachment_path?,
--     allocations?:[{invoice_id, amount}]}. currency absent = the box's; another value = currency/mismatch. The box must be in the customer's currency or SDG
--     (cash_account_id/currency_mismatch): an SDG box may settle dollar invoices at the rate of the receipt date, a dollar box never settles SDG ones. amount: > 0, SDG 2
--     decimals, USD 4 (the voucher rule). receipt_date: default today (company zone), not in the future (receipt_date/future); the period must be open
--     (PERIOD_CLOSED from the journal engine). reference / notes / attachment_path: the voucher rules.
--  C. Customer: found and visible to the caller (the customers policy: all branches, or a restriction row on a branch he covers; else customer_id/not_found),
--     not the cash customer (customer_id/cash_customer: it never owes), open to the box's branch (customer_id/branch_not_allowed). An INACTIVE customer may still
--     pay what he owes. The customer row is locked FOR NO KEY UPDATE first (receipts of one customer queue; an invoice's credit check takes the same lock, a
--     return takes FOR KEY SHARE, which does not conflict).
--  D. Allocation. Explicit [{invoice_id, amount}] (amount in the INVOICE currency; an invoice named twice = allocations/duplicate {line}; an invoice outside the
--     caller's branches = allocations/not_found {line}; an invoice dated after the receipt = allocations/before_invoice {line, invoice_date}; a USD
--     invoice from an SDG box unless the customer is a USD one, or an SDG invoice from a USD box = allocations/currency_mismatch {line}); the rest of the checks are private.allocate_settlement's (party_mismatch, currency_mismatch, not_open,
--     exceeds_open, exceeds_amount, line = the position in the payload). An EMPTY list keeps the whole receipt on account. NO list (absent / null) = automatic:
--     the customer's posted invoices with something open, dated on or before the receipt date, on the caller's branches, OLDEST FIRST = by due date (the invoice's own, else invoice date + the
--     customer's terms; none = last), invoice date, posted_at, number (zero-padded per branch: the posting order), id, each taking min(open, what is left). The receipt's instant is
--     private.sales_rate_at(receipt date) (the rate in force on that day; today = now), used by the plan and by the posting alike. A dollar invoice paid
--     from an SDG box takes the largest amount to 4 decimals whose round_money(dollars x rate) the receipt still covers (computed from amount + 0.005, so
--     a retry with 'expected' finds the same dollars). What is not allocated stays on the customer's account (a credit on account, decision H of Task 3),
--     EXCEPT for an SDG receipt of a USD customer (ruling S29): it settles USD invoices only and must be taken by them in full; otherwise
--     VALIDATION_FAILED amount/not_fully_allocated {expected (SDG the invoices take), rule:'invoices_only'}, or currency/usd_required_for_opening_balance
--     when the plan finds no invoice but a non-invoice USD debit is owed (a USD receipt settles that). An SDG party line is never written for a USD customer.
--     open(invoice) = balance_due - private.document_allocated(invoice) (the open-amount rule of Task 2): a receipt never touches paid_amount / balance_due.
--  E. Idempotency (the house request-id pattern): request_hash = md5 of the payload without request_id, an advisory lock per (company, request), the request id
--     stored in vouchers.client_request_id. The same request by the same user with the same payload replays the stored result (replayed:true, nothing
--     written); another user = DUPLICATE {field:'request_id'}; another payload, or a receipt of that request since cancelled = VALIDATION_FAILED request_id/conflict.
--  F. Result {id, number, status, customer_id, receipt_date, cash_account_id, currency, amount, exchange_rate, amount_base, journal_entry_id,
--     allocations:[{invoice_id, number, currency, amount, rate_doc, rate_pay, fx_diff_base}] (oldest first, as in D), unallocated (receipt currency),
--     fx_diff_base (the sum; > 0 = fx_gain), warnings}. Built from the stored rows, so a replay returns the same figures.
--  G. report_ar_aging(p_company_id, p_filters {branch_ids?, customer_id?, limit? 1..5000 default 1000}) (sales.customers.view, read-only, VOLATILE for the
--     rpc:report_* rate limit, statement_timeout 15s; an unknown key = filters/unknown_key {key}). One row per visible customer that owes or is owed, in the
--     customer's currency, ordered by code: {customer_id, code, name, currency, balance, not_due, d0_30, d31_60, d61_90, d90_plus, overdue, credit}, and
--     with customer_id also items:[{kind 'invoice'|'debit', invoice_id (null for a debit), number, doc_date, due_date, days_past_due, amount, owed}] (the items
--     still owed, oldest first: the first 'invoice' item is the oldest invoice still owed, what a debt reminder links to). THE OPEN-ITEMS RULE is ONE query,
--     private.customer_open_items, which check_credit reads too: the open items are the posted invoices (open as in D; due as in D) and the non-invoice
--     ledger debits (due = entry date + terms); the credits on account U (credit lines of the customer's ledger that are not an invoice entry nor a reversal,
--     minus the explicit allocations to the listed invoices) are applied down the items oldest first (due nulls last, date, id). BUCKETS COUNT DAYS PAST
--     DUE (fix wave 1, E1 I-2): days = as_of - due date (an item without a due date is due on its own date); not_due = due today or later; d0_30 = 1-30
--     days past due, d31_60, d61_90, d90_plus = 91 and more; overdue = d0_30 + d31_60 + d61_90 + d90_plus; credit = U left after every item (a customer in
--     credit has a negative balance and empty buckets). balance = not_due + overdue - credit = the customer's statement balance. totals: one row per currency
--     (never summed across currencies), with the same keys, over every matching customer, not the page; truncated when more rows than limit.
--     Scope: the caller's branches (narrowed by branch_ids): invoices, ledger lines and allocating vouchers on those branches; branch_scoped tells a narrower
--     view. KNOWN LIMIT: a receipt of one branch allocated to an invoice of another (only a member of both can make it) is a credit on account in the
--     receipt's branch view and leaves the invoice open in the invoice's branch view; the whole-company view always equals the statement.
--     The amounts are "now" only (an "as of" date is not built: owner question m-14, as for the stock reports).
set local lock_timeout = '5s';

-- ================================================================ vouchers.request_hash (decision E)
alter table public.vouchers add column request_hash text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$');

-- ================================================================ voucher_post = prologue + private.voucher_post_core (latest earlier body: 20261218000002)
-- The core posts a DRAFT voucher whose row the caller holds FOR UPDATE, at the instant p_at (one instant, one rate). voucher_post keeps its signature,
-- grants, checks, replay and result; customer_receipt_post calls the core with the instant its automatic allocation converted dollars at.
-- p_posted_at (fix wave 1 round 1, review I-1): the real posting time written to posted_at when it differs from the rate instant p_at (a back-dated
-- customer receipt converts at the rate of its day but is stamped when it is posted); null = p_at (voucher_post: one instant for both, as before).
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
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate, v_pside, v.amount));
      elsif v_susd > 0 then
        v_usd_base := private.round_money(v_susd * v_rpay);
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rpay, v_pside, v_susd));
        if v.amount - v_usd_base > 0 then
          v_plines := v_plines || jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                                                                   v_pside, v.amount - v_usd_base));
        end if;
      else
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, v_pside, v.amount));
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
                       'entry_id', v_entry, 'fx_diff_base', v_d));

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

  return private.voucher_post_core(p_company_id, p_voucher_id, clock_timestamp());
end $$;

-- ================================================================ private.customer_open_items (fix wave 1, from the reviewed 10d4781: E1 I-3, m-1)
-- (customer_id, kind, doc_id, doc_date, due_date, branch_id, amount, owed). p_customer null = every customer of the company; p_branches null = every
-- branch, else only the invoices, ledger lines and receipts of those branches (the scope of a branch-limited reader).
--   kind 'invoice': a posted invoice, amount = balance_due - explicit allocations; kind 'debit': a debit line of the customer's ledger of a posted entry
--   that is neither an invoice entry nor a reversal (opening balances, manual entries, refunds), amount = the debit; due = the invoice's due_date, else
--   invoice date + payment_terms_days; entry date + payment_terms_days (null terms = null due). owed = what is left after the credits on account were
--   applied oldest first (due nulls last, date, id).
--   kind 'credit': one row when credits on account exceed every debit: amount = all credits on account, owed = the part nothing absorbed.
-- Credits on account = every credit line of the customer's ledger (customer currency) of a posted entry that is not an invoice entry and not a
-- reversal, minus the explicit allocations already applied to the listed invoices. Entries reversed by a cancel are 'reversed' and their reversal a
-- 'reversal' entry: both are out. Reads only; the callers authorize. Moved here from private.check_credit (same statements, now for one or all customers).
create or replace function private.customer_open_items(p_company uuid, p_customer uuid default null, p_branches uuid[] default null)
returns table (customer_id uuid, kind text, doc_id uuid, doc_date date, due_date date, branch_id uuid, amount numeric, owed numeric)
language plpgsql stable security definer set search_path = ''
as $fn$
begin
  -- Executed dynamically on purpose: the statement is planned with the ACTUAL arguments, so a call for one customer is driven by that customer's
  -- indexes (journal_lines_party_idx, sales_invoices_open_idx, voucher_allocations_document_idx) and a call for the company is one pass; a plan
  -- made for "p_customer is null or ..." could do neither. Per-customer totals are computed ONCE (group by) and joined, never as a subquery per customer.
  return query execute $q$
  with cust as (
    select c.id, c.currency, c.payment_terms_days
      from public.customers c
     where c.company_id = $1 $q$ || case when p_customer is null then '' else 'and c.id = $2' end || $q$),
  inv as (
    select i.customer_id as cid, i.id, i.branch_id, i.balance_due, i.invoice_date,
           coalesce(i.due_date, i.invoice_date + c.payment_terms_days) as due
      from public.sales_invoices i
      join cust c on c.id = i.customer_id
     where i.company_id = $1 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3))),
  al as (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
     where a.company_id = $1 and a.document_type = 'sales_invoice' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and a.document_id in (select x.id from inv x)
     group by a.document_id),
  led as (
    select l.id, l.party_id as cid, l.entry_date, l.branch_id,
           case when c.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
           case when c.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr_amt
      from public.journal_lines l
      join cust c on c.id = l.party_id
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where l.company_id = $1 and l.party_type = 'customer'
       and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
       and ($3 is null or l.branch_id = any ($3))),
  itm as (
    select x.cid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id,
           greatest(x.balance_due - coalesce(al.amt, 0), 0) as amt
      from inv x left join al on al.document_id = x.id
    union all
    select y.cid, 'debit'::text, y.id, y.entry_date, y.entry_date + c.payment_terms_days, y.branch_id, y.dr
      from led y join cust c on c.id = y.cid
     where y.dr > 0),
  ledc as (select y.cid, sum(y.cr_amt) as cr from led y group by y.cid),
  alc as (select x.cid, sum(al.amt) as amt from al join inv x on x.id = al.document_id group by x.cid),
  cru as (
    select c.id as cid, greatest(coalesce(lc.cr, 0) - coalesce(ac.amt, 0), 0) as u
      from cust c left join ledc lc on lc.cid = c.id left join alc ac on ac.cid = c.id),
  ow as (
    select t.cid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt,
           greatest(t.amt - greatest(cru.u - coalesce(sum(t.amt) over (partition by t.cid order by t.due nulls last, t.dt, t.id
                                                                        rows between unbounded preceding and 1 preceding), 0), 0), 0) as owed
      from itm t join cru on cru.cid = t.cid
     where t.amt > 0),
  ab as (select o.cid, sum(o.amt - o.owed) as absorbed from ow o group by o.cid)
  select z.cid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.cid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed from ow o
          union all
          select cru.cid, 'credit'::text, null::uuid, null::date, null::date, null::uuid, cru.u, cru.u - coalesce(ab.absorbed, 0)
            from cru left join ab on ab.cid = cru.cid
           where cru.u - coalesce(ab.absorbed, 0) > 0) z
   order by z.cid, (z.kind = 'credit'), z.due nulls last, z.dt, z.id
  $q$ using p_company, p_customer, p_branches;
end
$fn$;
revoke execute on function private.customer_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;

-- ================================================================ private.check_credit (latest earlier body: 20270112000002)
-- Same signature and result {ok, limit, balance, overdue}; the overdue pass is now a reader of private.customer_open_items (the rule, its header and
-- its tests are unchanged): overdue = some open item keeps an amount > 0 with its due date before today in the company zone.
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
    select coalesce(bool_or(o.owed > 0 and o.due_date < v_today), false) into v_over
      from private.customer_open_items(p_company, p_customer) o
     where o.kind <> 'credit';
  end if;
  return jsonb_build_object(
    'ok', not v_over and (v_c.credit_limit is null or v_bal + p_new_amount <= v_c.credit_limit),
    'limit', v_c.credit_limit, 'balance', v_bal, 'overdue', v_over);
end $$;

-- ================================================================ private.customer_receipt_result (decision F)
create or replace function private.customer_receipt_result(p_company uuid, p_voucher uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', v.id, 'number', v.number, 'status', v.status, 'customer_id', v.party_id, 'receipt_date', v.voucher_date,
    'cash_account_id', v.cash_account_id, 'currency', v.currency, 'amount', v.amount, 'exchange_rate', v.exchange_rate,
    'amount_base', v.amount_base, 'journal_entry_id', v.journal_entry_id,
    'allocations', coalesce(al.list, '[]'::jsonb),
    'unallocated', v.amount - case when v.currency = 'USD' then al.usd
                                   else al.sdg + coalesce(private.round_money(al.usd * al.rate_usd), 0) end,
    'fx_diff_base', al.fx,
    'warnings', '[]'::jsonb)
    from public.vouchers v
    cross join lateral (
      select jsonb_agg(jsonb_build_object('invoice_id', a.document_id, 'number', i.number, 'currency', a.currency, 'amount', a.amount,
                                          'rate_doc', a.rate_doc, 'rate_pay', a.rate_pay, 'fx_diff_base', a.fx_diff_base)
                       order by coalesce(i.due_date, i.invoice_date + c.payment_terms_days) nulls last, i.invoice_date, i.posted_at, i.number collate "C", i.id) as list,
             coalesce(sum(a.amount) filter (where a.currency = 'SDG'), 0) as sdg,
             coalesce(sum(a.amount) filter (where a.currency = 'USD'), 0) as usd,
             max(a.rate_pay) filter (where a.currency = 'USD') as rate_usd,
             coalesce(sum(a.fx_diff_base), 0) as fx
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
        join public.customers c on c.company_id = i.company_id and c.id = i.customer_id
       where a.company_id = v.company_id and a.voucher_id = v.id and a.document_type = 'sales_invoice') al
   where v.company_id = p_company and v.id = p_voucher
$$;
revoke execute on function private.customer_receipt_result(uuid, uuid) from public, anon, authenticated;

-- ================================================================ customer_receipt_post (decisions A-F)
create or replace function public.customer_receipt_post(p_company_id uuid, p_receipt jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzrcp$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_hash text;
  v_prev public.vouchers%rowtype;
  v_cust public.customers%rowtype;
  v_cust_id uuid;
  v_box public.cash_accounts%rowtype;
  v_box_id uuid;
  v_amount numeric;
  v_date date;
  v_today date;
  v_ref text;
  v_notes text;
  v_att text;
  v_auto boolean := true;
  v_list jsonb := '[]'::jsonb;
  v_a jsonb;
  v_i int := 0;
  v_seen uuid[] := '{}';
  v_inv uuid;
  v_amt numeric;
  v_at timestamptz;
  v_rate numeric;
  v_left numeric;
  v_susd numeric := 0;
  v_take numeric;
  v_icur text;
  v_idate date;
  r record;
  v_id uuid;
  v_post jsonb;
begin
  perform private.authorize(p_company_id, 'sales.receipt.post');
  if p_receipt is null or jsonb_typeof(p_receipt) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'receipt', 'code', 'invalid')))::text;
  end if;

  -- the request id first: a repeat is answered before anything is judged again (decision E)
  if coalesce(jsonb_typeof(p_receipt -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_receipt -> 'request_id') <> 'string' or (p_receipt ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_receipt ->> 'request_id')::uuid;
  v_hash := md5((p_receipt - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('customer_receipt_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'sales.receipt.post', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash or v_prev.status <> 'posted' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    return private.customer_receipt_result(p_company_id, v_prev.id) || jsonb_build_object('replayed', true);
  end if;

  -- the box (scope is judged the moment it is found)
  if coalesce(jsonb_typeof(p_receipt -> 'cash_account_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  elsif jsonb_typeof(p_receipt -> 'cash_account_id') <> 'string' or (p_receipt ->> 'cash_account_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
  else
    v_box_id := (p_receipt ->> 'cash_account_id')::uuid;
    select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = v_box_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      v_box_id := null;
    else
      perform private.authorize(p_company_id, 'sales.receipt.post', v_box.branch_id);
      if not v_box.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
      end if;
    end if;
  end if;

  -- the customer (decision C)
  if coalesce(jsonb_typeof(p_receipt -> 'customer_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
  elsif jsonb_typeof(p_receipt -> 'customer_id') <> 'string' or (p_receipt ->> 'customer_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
  else
    v_cust_id := (p_receipt ->> 'customer_id')::uuid;
    select * into v_cust from public.customers c
     where c.company_id = p_company_id and c.id = v_cust_id
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id
                                         and private.can_access_branch(c.company_id, cb.branch_id)))
       for no key update;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
      v_cust_id := null;
    elsif v_cust.is_cash_customer then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'cash_customer');
    elsif v_box_id is not null and not v_cust.all_branches
          and not exists (select 1 from public.customer_branches cb
                           where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_box.branch_id) then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
    end if;
  end if;

  -- currency (decision B)
  if coalesce(jsonb_typeof(p_receipt -> 'currency'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'currency') <> 'string' or (p_receipt ->> 'currency') not in ('SDG', 'USD') then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    elsif v_box_id is not null and (p_receipt ->> 'currency') <> v_box.currency then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
    end if;
  end if;
  if v_box_id is not null and v_cust_id is not null and v_box.currency <> v_cust.currency and v_box.currency <> 'SDG' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
  end if;

  -- amount
  if coalesce(jsonb_typeof(p_receipt -> 'amount'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
  elsif jsonb_typeof(p_receipt -> 'amount') <> 'number' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
  else
    v_amount := (p_receipt ->> 'amount')::numeric;
    if v_amount <= 0 or v_amount >= 1000000000000
       or (v_box_id is not null and v_amount <> round(v_amount, case when v_box.currency = 'SDG' then 2 else 4 end)) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
      v_amount := null;
    end if;
  end if;

  -- date
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_date := v_today;
  if coalesce(jsonb_typeof(p_receipt -> 'receipt_date'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_receipt -> 'receipt_date') <> 'string' or (p_receipt ->> 'receipt_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_receipt ->> 'receipt_date')::date;
      if v_date > v_today then
        v_errors := v_errors || jsonb_build_object('field', 'receipt_date', 'code', 'future');
      end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'receipt_date', 'code', 'invalid');
      v_date := v_today;
    end;
  end if;

  -- texts (the voucher rules)
  if coalesce(jsonb_typeof(p_receipt -> 'reference'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'reference') = 'string' and char_length(btrim(p_receipt ->> 'reference')) <= 120 then
      v_ref := nullif(btrim(p_receipt ->> 'reference'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_receipt -> 'notes'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'notes') = 'string' and char_length(btrim(p_receipt ->> 'notes')) <= 500 then
      v_notes := nullif(btrim(p_receipt ->> 'notes'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_receipt -> 'attachment_path'), 'null') <> 'null' then
    if jsonb_typeof(p_receipt -> 'attachment_path') = 'string'
       and char_length(p_receipt ->> 'attachment_path') <= 500
       and (p_receipt ->> 'attachment_path') like (p_company_id::text || '/_%')
       and (p_receipt ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
      v_att := p_receipt ->> 'attachment_path';
    else
      v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
    end if;
  end if;

  -- explicit allocations (decision D)
  if coalesce(jsonb_typeof(p_receipt -> 'allocations'), 'null') <> 'null' then
    v_auto := false;
    if jsonb_typeof(p_receipt -> 'allocations') <> 'array' or jsonb_array_length(p_receipt -> 'allocations') > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
    else
      for v_a in select e from jsonb_array_elements(p_receipt -> 'allocations') e loop
        v_i := v_i + 1;
        if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'invoice_id') is distinct from 'string' or (v_a ->> 'invoice_id') !~ c_uuid
           or jsonb_typeof(v_a -> 'amount') is distinct from 'number' then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
          continue;
        end if;
        v_inv := (v_a ->> 'invoice_id')::uuid;
        v_amt := (v_a ->> 'amount')::numeric;
        if v_amt <= 0 or v_amt <> round(v_amt, 4) or v_amt >= 1000000000000 then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
        elsif v_inv = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'duplicate');
        else
          select i.currency, i.invoice_date into v_icur, v_idate from public.sales_invoices i
           where i.company_id = p_company_id and i.id = v_inv and private.can_access_branch(p_company_id, i.branch_id);
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
          elsif v_idate > v_date then
            -- a back-dated receipt cannot settle an invoice made after it (decision D)
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_invoice', 'invoice_date', v_idate);
          elsif v_box_id is not null and v_cust_id is not null
                and not (v_icur = v_box.currency or (v_icur = 'USD' and v_box.currency = 'SDG' and v_cust.currency = 'USD')) then
            -- an SDG box settles a USD invoice only of a USD customer (decision S29): never a USD party line on an SDG customer
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
          else
            v_list := v_list || jsonb_build_object('document_type', 'sales_invoice', 'document_id', v_inv, 'amount', v_amt);
            if v_icur = 'USD' then
              v_susd := v_susd + v_amt;
            end if;
          end if;
        end if;
        v_seen := v_seen || v_inv;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- one instant for the conversion below and for the posting: the rate in force on the RECEIPT date (private.sales_rate_at, as the invoices do;
  -- today = now), so a back-dated receipt converts at the rate of its own day (fix wave 1, E1 I-1)
  v_at := private.sales_rate_at(p_company_id, v_date);
  if v_box.currency = 'SDG' and v_cust.currency = 'USD' then
    v_rate := private.current_rate(p_company_id, 'USD', v_at);
  end if;

  -- automatic allocation, oldest first (decision D); an invoice dated after a back-dated receipt is skipped
  if v_auto then
    v_left := v_amount;
    for r in
      select i.id, i.currency, i.balance_due - private.document_allocated(p_company_id, 'sales_invoice', i.id) as open
        from public.sales_invoices i
       where i.company_id = p_company_id and i.customer_id = v_cust.id and i.status = 'posted' and i.balance_due > 0
         and i.invoice_date <= v_date
         and private.can_access_branch(p_company_id, i.branch_id)
       order by coalesce(i.due_date, i.invoice_date + v_cust.payment_terms_days) nulls last, i.invoice_date, i.posted_at, i.number collate "C", i.id
    loop
      exit when v_left <= 0;
      continue when r.open <= 0;
      if r.currency = 'USD' and v_box.currency = 'SDG' then
        -- the largest take whose round_money(dollars x rate) the receipt covers; + 0.005 so that a retry with 'expected' (a rounded figure) finds
        -- the same dollars again (re-review I-3: trunc(expected / rate) alone can fall one 0.0001 short)
        v_take := least(r.open, trunc((v_amount + 0.005) / v_rate, 4) - v_susd);
        while v_take > 0 and private.round_money((v_susd + v_take) * v_rate) > v_amount loop
          v_take := v_take - 0.0001;
        end loop;
        exit when v_take <= 0;
        v_susd := v_susd + v_take;
        v_left := v_amount - private.round_money(v_susd * v_rate);
      else
        v_take := least(r.open, v_left);
        v_left := v_left - v_take;
      end if;
      v_list := v_list || jsonb_build_object('document_type', 'sales_invoice', 'document_id', r.id, 'amount', v_take);
    end loop;
  end if;

  -- ruling S29: an SDG receipt of a USD customer settles USD INVOICES only and in full. What they do not take would be an SDG line on the
  -- customer that a USD customer's balance, statement and aging never count, so it is refused with the amount the invoices can take
  -- ('expected'); with no invoice to take it but a non-invoice USD debit owed (an opening balance, a manual debit) the code says a USD receipt
  -- settles that debit. No SDG party line for a USD customer, ever.
  if v_box.currency = 'SDG' and v_cust.currency = 'USD' and v_amount is distinct from private.round_money(v_susd * v_rate) then
    if v_auto and v_susd = 0 and exists (select 1 from private.customer_open_items(p_company_id, v_cust.id) o where o.kind = 'debit' and o.owed > 0) then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'usd_required_for_opening_balance');
    elsif private.round_money(v_susd * v_rate) > v_amount then
      -- named allocations worth MORE than the receipt (review m-6): their own code, with what they would need
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount',
                                                 'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
    else
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'not_fully_allocated',
                                                 'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
    end if;
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  v_id := gen_random_uuid();
  insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                               amount, reference, notes, attachment_path, draft_allocations, created_by, client_request_id, request_hash)
  values (v_id, p_company_id, v_box.branch_id, 'receipt', 'draft', v_date, v_box.id, 'customer', v_cust.id, v_box.currency,
          case when v_box.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att,
          case when jsonb_array_length(v_list) > 0 then v_list end, v_uid, v_req, v_hash);
  perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
  -- the rate instant of the receipt date for the conversion; the real time for posted_at (review I-1)
  v_post := private.voucher_post_core(p_company_id, v_id, v_at, clock_timestamp());

  return private.customer_receipt_result(p_company_id, v_id) || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzrcp$;
revoke execute on function public.customer_receipt_post(uuid, jsonb) from public, anon;
grant execute on function public.customer_receipt_post(uuid, jsonb) to authenticated;

-- ================================================================ report_ar_aging (decision G)
create or replace function public.report_ar_aging(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzaging$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_cust uuid;
  v_limit int := 1000;
  v_scope uuid[];
  v_nall int;
  v_today date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, 'sales.customers.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k not in ('branch_ids', 'customer_id', 'limit') then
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
  if coalesce(jsonb_typeof(v_f -> 'customer_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'customer_id') <> 'string' or (v_f ->> 'customer_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
    else
      v_cust := (v_f ->> 'customer_id')::uuid;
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
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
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

  -- ONE pass over the open items of every customer (private.customer_open_items, the rule check_credit reads too); null = every branch
  with cust as (
    select c.id, c.code, c.name, c.currency
      from public.customers c
     where c.company_id = p_company_id and (v_cust is null or c.id = v_cust)
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope)))),
  it as (
    select o.customer_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.branch_id, o.amount, o.owed,
           v_today - coalesce(o.due_date, o.doc_date) as dpd
      from private.customer_open_items(p_company_id, v_cust, case when cardinality(v_scope) = v_nall then null else v_scope end) o),
  agg as (
    select cu.id, cu.code, cu.name, cu.currency,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd > 90), 0) as b4,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit'), 0) as owed,
           coalesce(sum(t.owed) filter (where t.kind = 'credit'), 0) as credit
      from cust cu join it t on t.customer_id = cu.id
     group by cu.id, cu.code, cu.name, cu.currency),
  fin as (
    select agg.*, agg.b1 + agg.b2 + agg.b3 + agg.b4 as overdue, row_number() over (order by agg.code collate "C", agg.id) as rn
      from agg where agg.owed > 0 or agg.credit > 0)
  select (select coalesce(jsonb_agg(jsonb_build_object('customer_id', f.id, 'code', f.code, 'name', f.name, 'currency', f.currency,
                                                       'balance', f.owed - f.credit, 'not_due', f.nd, 'd0_30', f.b1, 'd31_60', f.b2, 'd61_90', f.b3,
                                                       'd90_plus', f.b4, 'overdue', f.overdue, 'credit', f.credit)
                                    || case when v_cust is null then '{}'::jsonb else jsonb_build_object('items', (
                                         select coalesce(jsonb_agg(jsonb_build_object(
                                                  'kind', t.kind, 'invoice_id', case when t.kind = 'invoice' then t.doc_id end, 'number', si.number,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.sales_invoices si on t.kind = 'invoice' and si.company_id = p_company_id and si.id = t.doc_id
                                          where t.customer_id = f.id and t.kind <> 'credit' and t.owed > 0)) end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_limit),
         (select count(*) > v_limit from fin),
         (select coalesce(jsonb_agg(t.j order by t.currency), '[]'::jsonb) from (
            select f.currency, jsonb_build_object('currency', f.currency, 'customers', count(*), 'balance', sum(f.owed - f.credit), 'not_due', sum(f.nd),
                                                  'd0_30', sum(f.b1), 'd31_60', sum(f.b2), 'd61_90', sum(f.b3), 'd90_plus', sum(f.b4),
                                                  'overdue', sum(f.overdue), 'credit', sum(f.credit)) as j
              from fin f group by f.currency) t)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('as_of', v_today, 'branch_scoped', cardinality(v_scope) < v_nall, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzaging$;
revoke execute on function public.report_ar_aging(uuid, jsonb) from public, anon;
grant execute on function public.report_ar_aging(uuid, jsonb) to authenticated;

-- ================================================================ public.sales_invoice_open (fix wave 1, controller addition for E4-C2)
-- THE client-readable source of what is still owed on an invoice (the open-amount rule: balance_due is frozen at post; open = balance_due - the
-- allocations of POSTED vouchers; a draft or cancelled invoice owes 0). security_invoker: the caller's own RLS applies to every table read, so a
-- row exists only for an invoice the caller may read (sales_invoices_select: branch scope + a sales permission); nothing is elevated.
-- The allocations are read under the caller's RLS too (voucher_allocations_select / vouchers_select: cash.vouchers.post, cash.expense.post or
-- reports.profit.view, in the voucher's branch). For a caller who holds none of those three (e.g. a cashier with pos.use only) the figures would
-- be silently incomplete, so allocated and open_amount are NULL for him on a POSTED invoice (the UI then shows no open figure rather than a wrong
-- one; a consumer must not filter `open_amount > 0` nor fall back to balance_due for such a reader); a draft or cancelled invoice is 0 for everyone.
-- KNOWN LIMIT (as the aging's): an invoice of branch B settled by a receipt of branch A (only a member of both can make it) shows that allocation
-- only to a reader of branch A; a B-only reader sees the invoice still open by that amount.
create view public.sales_invoice_open with (security_invoker = on) as
select i.company_id, i.id as invoice_id, i.branch_id, i.customer_id, i.number, i.invoice_date, i.due_date, i.status, i.currency, i.balance_due,
       -- a draft or cancelled invoice owes nothing and counts no allocation, whoever reads it (no allocation needs to be read for that)
       case when i.status <> 'posted' then 0 when p.ok then coalesce(al.allocated, 0) end as allocated,
       case when i.status <> 'posted' then 0
            when not p.ok then null
            else greatest(i.balance_due - coalesce(al.allocated, 0), 0) end as open_amount
  from public.sales_invoices i
  cross join lateral (select (select private.has_permission(i.company_id, 'cash.vouchers.post'))
                             or (select private.has_permission(i.company_id, 'cash.expense.post'))
                             or (select private.has_permission(i.company_id, 'reports.profit.view')) as ok) p
  left join lateral (select sum(a.amount) as allocated
                       from public.voucher_allocations a
                       join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
                      where a.company_id = i.company_id and a.document_type = 'sales_invoice' and a.document_id = i.id
                        and v.status = 'posted') al on true;
revoke all on public.sales_invoice_open from public, anon, authenticated;
grant select on public.sales_invoice_open to authenticated;
