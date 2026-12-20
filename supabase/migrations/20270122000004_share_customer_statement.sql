-- Mizan T7-C: a customer's account statement as a share link (كشف حساب العميل كرابط مشاركة يُرسل عبر واتساب), frozen when the link is made.
-- Plan T007 Task 9 (the database half; the public page and the «ذكّر بالدين» button are Task 10).
--
-- Decisions
--   A. A new document type 'customer_statement' whose document id is the CUSTOMER's id. private.share_links gains `snapshot jsonb`: the
--      statement as it was when the link was made. share_links_snapshot_check (fix round 1: one direction only): a snapshot exists only on a
--      'customer_statement' row; a statement row MAY have none, so a later cleanup can drop the ledger copy of an expired or revoked link
--      without deleting the row (share_link_create always writes it; the anonymous page answers NOT_FOUND for a statement row without one).
--      share_links_snapshot_whole_check: a stored snapshot is never branch scoped (document.branch_scoped = false), so a future change of
--      the visibility rule (B) cannot quietly bring partial balances back. Existing rows have no snapshot and another type: unchanged.
--      The column and the three checks are added in ONE alter table (one scan, one lock).
--   B. Who may share (private.share_doc_visible 'customer_statement'; the controller's ruling, fix round 1: a statement link is the
--      customer's WHOLE account or nothing): sales.customers.view AND a member who covers EVERY branch (company_members.all_branches, the
--      same test customer_statement uses for branch_scoped), and a customer of the company. Then 'posted' (a customer has no draft). A
--      branch-limited member would freeze his branches' lines only, a "closing balance" that is not what the customer owes (bought 250 at
--      branch B, paid 250 at the main branch: B's manager would send "you owe 250", the true balance is 0); a reminder quoting a wrong debt is
--      worse than none. So he, anyone without the permission, another company's customer and an unknown id all get null: share_link_create
--      and share_link_revoke answer the same bare NOT_FOUND (no new code, no existence oracle).
--   C. share_link_create for a statement (the controller's ruling C: no user-chosen dates, the signature is fixed):
--        * counted first: the rule ('rpc:share_statement', 'user', 30, 600), key 'u:<uid>:share_statement' through private.hit (the hook
--          does not apply: the scope is not an RPC name); every call counts, a reused link included, because each one reads the ledger.
--          Platform limit (20261126051042): a call that raises rolls its hit back, so refused calls are not counted;
--        * the window is the last 90 days, the company's date (its time zone): public.customer_statement(company, customer, today - 90,
--          null), called AS THE CALLER, who covers every branch (B): the whole account, branch_scoped false (the key is kept, always false;
--          share_links_snapshot_whole_check refuses a snapshot that says true);
--        * snapshot = {company: the ten A1 keys of the company's row now, customer: {name}, document: {as_of, from, to, currency,
--          opening_balance, closing_balance, debit_total, credit_total, truncated, branch_scoped}, lines: [{date, source_type, number, debit,
--          credit, balance}]}. Built key by key: no entry id, branch id, memo or description (no internal free text), no customer id or
--          code, no cost, never the customer's national ID, phone, e-mail, tax number or registration.
--        * one link per statement: a live link of the same customer whose snapshot equals the new one but for document.as_of is returned;
--          else a new token that expires in 7 days (as a payslip). A movement, another day (from/to move), another scope or a profile change
--          makes another snapshot and so another link; the older links stay live until they expire or are revoked. Two members who both
--          cover every branch see the same statement and get the same link (created_by names the first).
--   D. public_document_view: for a statement it returns {type: 'customer_statement', branch: null} || the snapshot's four parts by name
--      (company, customer, document, lines; a key a future writer adds at the top of a stored snapshot never reaches the page); a statement
--      row whose snapshot was cleared is NOT_FOUND, like a revoked one. Nothing is
--      read live: a payment, a new invoice or a profile change after the link was made does not change the page. A revoked or expired
--      link is NOT_FOUND as before; the per-token rate (120 a minute) is unchanged.
--   E. Not redefined: share_link_revoke (20270112000005; it calls share_check_args and share_doc_visible, so it follows them and revokes
--      every live statement link of the customer); private.register_share_token (20270113000021; its type CASE ends in `else false`, so a
--      POS device never registers a statement token: NOT_FOUND).
--
-- New: the column private.share_links.snapshot and its checks share_links_snapshot_check, share_links_snapshot_whole_check; the rate rule 'rpc:share_statement'. No table, no
-- function, no permission, no error code; scripts/rpc-signatures.json unchanged (188). src/types/database.ts unchanged (private schema).
-- Changed constraint: private.share_links.share_links_document_type_check (latest: 20270120000009) - adds 'customer_statement'.
-- Redefined (same signatures, volatility, security definer, search_path, settings and grants; changes marked "T7-C" in the bodies):
--   private.share_check_args(text, uuid)            latest earlier body: 20270120000009_hr_reports_payslip.sql - accepts 'customer_statement';
--   private.share_doc_visible(uuid, text, uuid)     latest earlier body: 20270120000009_hr_reports_payslip.sql - the statement rule (B);
--   public.share_link_create(uuid, text, uuid)      latest earlier body: 20270120000009_hr_reports_payslip.sql - the snapshot, rate, reuse (C);
--   public.public_document_view(text)               latest earlier body: 20270122000002_share_buyer_identity_rule.sql - the snapshot (D).
-- Deferred (fix round 1, the controller): over customer_statement's 2000-line cap the NEWEST lines are dropped (needs a change to
-- customer_statement); created_by of a reused link names the first member; share_link_revoke reaches every live statement link of the customer.
set local lock_timeout = '5s';

-- ================================================================ private.share_links (A)
-- one alter table: the column, the type check (latest: 20270120000009) and the two snapshot checks
alter table private.share_links
  add column snapshot jsonb,
  drop constraint share_links_document_type_check,
  add constraint share_links_document_type_check
    check (document_type in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote', 'purchase_order', 'payslip',
                             'customer_statement')),   -- T7-C: customer_statement
  add constraint share_links_snapshot_check
    check (document_type = 'customer_statement' or snapshot is null),
  add constraint share_links_snapshot_whole_check
    check (snapshot is null or coalesce(snapshot -> 'document' -> 'branch_scoped' = 'false'::jsonb, false));   -- a missing key is refused too

-- ================================================================ the rate rule (C)
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:share_statement', 'user', 30, 600);

-- ================================================================ private.share_check_args (latest earlier body: 20270120000009)
create or replace function private.share_check_args(p_type text, p_id uuid)
returns void
language plpgsql immutable set search_path = ''
as $$
declare v_errors jsonb := '[]'::jsonb;
begin
  if p_type is null or p_type not in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote', 'purchase_order', 'payslip',
                                'customer_statement') then   -- T5-9: payslip; T7-C: customer_statement
    v_errors := v_errors || jsonb_build_object('field', 'doc_type', 'code', 'invalid');
  end if;
  if p_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'doc_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
end $$;

-- ================================================================ private.share_doc_visible (latest earlier body: 20270120000009)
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
  elsif p_type = 'payslip' then   -- T5-9 (C): a payroll line; hr.payroll.view at the line's branch; a draft / cancelled run is not posted
    select l.branch_id, case when r.status in ('approved', 'paid') then 'posted' else 'draft' end into v_branch, v_status
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = p_company and l.id = p_id;
    v_ok := private.has_permission(p_company, 'hr.payroll.view');
  elsif p_type = 'customer_statement' then   -- T7-C (B): a customer's WHOLE account or nothing
    -- sales.customers.view and a member who covers every branch (customer_statement's own test for branch_scoped), and a customer of the
    -- company; no branch of its own, so it returns here. A branch-limited member and anyone else = null = NOT_FOUND, as for every type.
    if private.has_permission(p_company, 'sales.customers.view')
       and exists (select 1 from public.company_members m
                    where m.company_id = p_company and m.user_id = auth.uid() and m.status = 'active' and m.all_branches)
       and exists (select 1 from public.customers c where c.company_id = p_company and c.id = p_id) then
      return 'posted';
    end if;
    return null;
  else
    return null;
  end if;
  if v_branch is null or not v_ok or not private.can_access_branch(p_company, v_branch) then
    return null;
  end if;
  return case when v_status = 'draft' then 'draft' else 'posted' end;
end $$;

-- ================================================================ public.share_link_create (latest earlier body: 20270120000009)
create or replace function public.share_link_create(p_company_id uuid, p_doc_type text, p_doc_id uuid)
returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare v_member uuid; v_state text; v_token text;
  v_rule record; v_today date; v_stmt jsonb; v_snapshot jsonb;   -- T7-C: the statement's rate rule, the company's date, the statement, its snapshot
begin
  v_member := private.authorize(p_company_id, null, null, false);
  perform private.share_check_args(p_doc_type, p_doc_id);
  v_state := private.share_doc_visible(p_company_id, p_doc_type, p_doc_id);
  if v_state is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_state = 'draft' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_id', 'code', 'not_posted')))::text;
  end if;

  -- T7-C (C, D): a statement is counted (30 per 10 minutes per user) and frozen now: the last 90 days of customer_statement, read AS THE
  -- CALLER (who covers every branch: B), the seller's identity of today, named keys only (no entry id, branch id, memo or description);
  -- share_links_snapshot_whole_check refuses the insert of a snapshot whose branch_scoped is not false
  if p_doc_type = 'customer_statement' then
    select r.max_hits, r.window_seconds into v_rule from private.rate_limit_rules r where r.scope = 'rpc:share_statement';
    if found then
      perform private.hit('u:' || auth.uid()::text || ':share_statement', v_rule.max_hits, v_rule.window_seconds);
    end if;
    select (now() at time zone co.timezone)::date into v_today from public.companies co where co.id = p_company_id;
    v_stmt := public.customer_statement(p_company_id, p_doc_id, v_today - 90, null);
    v_snapshot := jsonb_build_object(
      'company', (select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                                            'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                                            'country', c.country, 'phone', c.phone, 'email', c.email)
                    from public.companies c where c.id = p_company_id),
      'customer', jsonb_build_object('name', v_stmt -> 'customer' -> 'name'),
      'document', jsonb_build_object('as_of', v_today, 'from', v_stmt -> 'from', 'to', v_stmt -> 'to', 'currency', v_stmt -> 'currency',
                                     'opening_balance', v_stmt -> 'opening_balance', 'closing_balance', v_stmt -> 'closing_balance',
                                     'debit_total', v_stmt -> 'totals' -> 'debit', 'credit_total', v_stmt -> 'totals' -> 'credit',
                                     'truncated', v_stmt -> 'truncated', 'branch_scoped', v_stmt -> 'branch_scoped'),
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('date', x -> 'entry_date', 'source_type', x -> 'source_type', 'number', x -> 'number',
                                                             'debit', x -> 'debit', 'credit', x -> 'credit', 'balance', x -> 'balance')
                                          order by o), '[]'::jsonb)
                  from jsonb_array_elements(v_stmt -> 'rows') with ordinality a(x, o)));
  end if;

  perform pg_advisory_xact_lock(hashtextextended('share:' || p_company_id::text || ':' || p_doc_type || ':' || p_doc_id::text, 0));
  select s.token into v_token from private.share_links s
   where s.company_id = p_company_id and s.document_type = p_doc_type and s.document_id = p_doc_id
     and s.revoked_at is null and (s.expires_at is null or s.expires_at > now())
     -- T7-C (D): a statement link is reused only when it froze the same statement (its as_of aside)
     and (p_doc_type <> 'customer_statement' or s.snapshot #- '{document,as_of}' = v_snapshot #- '{document,as_of}')
   order by s.created_at desc, s.id limit 1;
  if v_token is not null then
    return v_token;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into private.share_links (company_id, token, document_type, document_id, created_by, expires_at, snapshot)   -- T7-C: + snapshot
  values (p_company_id, v_token, p_doc_type, p_doc_id, v_member,
          case when p_doc_type in ('payslip', 'customer_statement') then now() + interval '7 days' end,   -- T5-9 (B, q11): a payslip link lives 7 days; T7-C: a statement too
          v_snapshot);   -- T7-C: null for every other type
  return v_token;
end $$;

-- ================================================================ public.public_document_view (latest earlier body: 20270122000002)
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
  v_company_buyer boolean := false; -- T7-A3: a sales invoice to a company (as issued): its buyer's tax number and registration are shown
  v_out jsonb;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select r.max_hits, r.window_seconds into v_rule from private.rate_limit_rules r where r.scope = 'rpc:public_document_view';
  if found then
    perform private.hit('tok:' || md5(p_token), v_rule.max_hits, v_rule.window_seconds);
  end if;

  select s.company_id, s.document_type, s.document_id, s.snapshot into v_link   -- T7-C: + the statement's snapshot
    from private.share_links s
   where s.token = p_token and s.revoked_at is null and (s.expires_at is null or s.expires_at > now());
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  -- T7-C (E): a statement is the snapshot frozen when the link was made, nothing read live; its four parts by name
  if v_link.document_type = 'customer_statement' then
    if v_link.snapshot is null then   -- a cleared ledger copy (A): nothing to show
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    return jsonb_build_object('type', 'customer_statement', 'branch', null)
           || jsonb_build_object('company', v_link.snapshot -> 'company', 'customer', v_link.snapshot -> 'customer',
                                 'document', v_link.snapshot -> 'document', 'lines', v_link.snapshot -> 'lines');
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
    -- T7-A1h: the ten NAMED keys of the stored snapshot (was v_seller - 'v'): a key added to a stored snapshot never reaches the page
    v_company := jsonb_build_object('name', v_seller -> 'name', 'legal_name', v_seller -> 'legal_name', 'name_en', v_seller -> 'name_en',
                                    'tax_number', v_seller -> 'tax_number', 'commercial_registration', v_seller -> 'commercial_registration',
                                    'address', v_seller -> 'address', 'city', v_seller -> 'city', 'country', v_seller -> 'country',
                                    'phone', v_seller -> 'phone', 'email', v_seller -> 'email');
  else
    -- M3: the name as before, and the identity the company prints on its documents (null = not set; nothing private, no id)
    select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                              'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                              'country', c.country, 'phone', c.phone, 'email', c.email)
      into v_company from public.companies c where c.id = v_link.company_id;
  end if;
  -- T7-A3 (B): a sales invoice whose customer is a company AS THE INVOICE WAS ISSUED (its snapshot's customer_type); the live row only when
  -- the invoice holds no snapshot. Anything but the exact text 'company' (a missing or null type included) is not a company: show less.
  if v_link.document_type = 'sales_invoice' then
    if v_party is not null then
      v_company_buyer := coalesce(v_party ->> 'customer_type' = 'company', false);
    else
      v_company_buyer := coalesce((select cu.customer_type = 'company' from public.customers cu
                                    where cu.company_id = v_link.company_id and cu.id = v_customer), false);
    end if;
  end if;
  v_out := jsonb_build_object(
    'type', v_link.document_type,
    'company', v_company,   -- M3: was jsonb_build_object('name', <name>); T7-A1: the seller snapshot first
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = v_link.company_id and b.id = v_branch),
    -- M7: the customer as the document was issued to him (its snapshot), else as he is now; never his national ID, phone, e-mail, contact
    -- or address. T7-A3 (A): his name, tax number and registration on a company's sales invoice only; {name} alone on every other document
    'customer', case when v_party is not null
                     then case when v_company_buyer   -- T7-A3
                               then jsonb_build_object('name', v_party ->> 'name', 'tax_number', v_party ->> 'tax_number',
                                                       'commercial_registration', v_party ->> 'commercial_registration')
                               else jsonb_build_object('name', v_party ->> 'name') end   -- T7-A3
                     else (select case when v_company_buyer   -- T7-A3
                                       then jsonb_build_object('name', cu.name, 'tax_number', cu.tax_number, 'commercial_registration', cu.commercial_registration)
                                       else jsonb_build_object('name', cu.name) end   -- T7-A3
                             from public.customers cu where cu.company_id = v_link.company_id and cu.id = v_customer) end,
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  if v_link.document_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             -- M7: the supplier as the order was sent to him (its snapshot), else as he is now; never his bank data, phone, e-mail, contact or
             -- address. T7-A3 (C): his name alone (M7's tax number and registration dropped: the controller's ruling A3)
             || jsonb_build_object('supplier', case when v_party is not null
                                                    then jsonb_build_object('name', v_party ->> 'name')   -- T7-A3
                                                    else (select jsonb_build_object('name', s.name)   -- T7-A3
                                                            from public.suppliers s where s.company_id = v_link.company_id and s.id = v_supplier) end);
  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = v_link.company_id and e.id = v_employee));
  end if;
  return v_out;
end $$;

revoke all on function private.share_doc_visible(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.share_check_args(text, uuid) from public, anon, authenticated;
revoke all on function public.share_link_create(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.share_link_create(uuid, text, uuid) to authenticated;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;
