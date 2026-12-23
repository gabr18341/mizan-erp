-- Mizan T008-5: one builder of a document's view, for its share link and for a signed-in member.
--
-- Printing inside the app needs what the share page shows. Read table by table it is not the same for a member of one branch (what is still
-- owed on an invoice, another branch's invoice settled by a receipt), and making a link for each print leaves a live link behind.
--
-- Decisions
--   A. private.document_view_build(company, type, id) holds the whole body that public_document_view had: the six document types, the snapshots
--      of the seller and the party, the customer's phone and address (T8-4). It asks NO permission and is granted to nobody; its two callers
--      decide first. Its text is the body of 20270122000012 from the first type on, with v_link's three columns named p_company, p_type, p_id
--      (scripts/__tests__/document-view-body.test.mjs compares them). STABLE: one snapshot for the document, its lines and its settlements.
--   B. public_document_view(p_token) keeps its signature, its grant (anon alone), its token, rate, expiry and revocation rules, the frozen
--      customer statement and its answers.
--   C. document_view(p_company_id, p_doc_type, p_doc_id): for a signed-in member, the arguments, types and field names of share_link_create,
--      and the same jsonb the link gives. WHO: exactly who may make the document's link today (private.share_doc_visible: the permissions of
--      each type at the document's branch), after private.authorize(company, null, null, false): an active member, his second factor, also while
--      the subscription is read-only. pos.use stays in that rule on purpose: a cashier reads the invoices, returns and quotes of his branch by
--      the tables' own policies, and may make their links. So nobody gets a paper that he could not already get.
--   D. What a member of one branch reads here and not by his own reads (what is still owed when another branch took the money, the number of
--      another branch's invoice on a receipt) is what the link of the same document shows him today, and anyone who holds it.
--      A payslip follows its line's branch, not the employee's present one: it opens for whom its link could be made.
--   E. Errors: NOT_FOUND for an absent document, one of another company or branch, and one he may not see, all alike; a draft (invoice, receipt,
--      payroll run) VALIDATION_FAILED {doc_id, not_posted}, as share_link_create; a draft quote or order is shown, as by its link; an unknown
--      type, and customer_statement (its link is a frozen copy, and the app has the live account): VALIDATION_FAILED {doc_type, invalid}.
--   F. It writes nothing: no link, no token, no status, no audit row.
-- New: private.document_view_build, public.document_view.
-- Redefined (same signature, volatility, security definer, search_path, settings and grants):
--   public.public_document_view(text)   latest earlier body: 20270122000012_share_customer_contact.sql, of the same release; before the release:
--                                       20270122000005_share_customer_statement.sql
set local lock_timeout = '5s';

create function private.document_view_build(p_company uuid, p_type text, p_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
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
  v_invoice_buyer boolean := false; -- T7-A3b: a sales invoice link (any customer type): its buyer's tax number and registration are shown
  v_out jsonb;
begin
  if p_type = 'sales_invoice' then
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
     where i.company_id = p_company and i.id = p_id and i.status <> 'draft';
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
       where l.company_id = p_company and l.invoice_id = p_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = p_company and p.document_type = 'sales_invoice' and p.document_id = p_id;
    end if;

  elsif p_type = 'sales_return' then
    select r.branch_id, r.customer_id, r.party_snapshot, r.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.sales_returns r
      left join public.sales_invoices oi on oi.company_id = r.company_id and oi.id = r.original_invoice_id
     where r.company_id = p_company and r.id = p_id;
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
       where l.company_id = p_company and l.return_id = p_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = p_company and p.document_type = 'sales_return' and p.document_id = p_id;
    end if;

  elsif p_type = 'sales_quote' then   -- Q: a quote of any status; no cost, no id, no member
    select q.branch_id, q.customer_id, q.party_snapshot, q.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.sales_quotes q
      join public.companies co on co.id = q.company_id
     where q.company_id = p_company and q.id = p_id;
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
       where l.company_id = p_company and l.quote_id = p_id;
    end if;

  elsif p_type = 'purchase_order' then   -- PO (decision G): item, unit and quantity only - never a cost, never received_qty
    select o.branch_id, o.supplier_id, o.party_snapshot, o.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.purchase_orders o
     where o.company_id = p_company and o.id = p_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.purchase_order_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.units u on u.company_id = l.company_id and u.id = l.unit_id
       where l.company_id = p_company and l.order_id = p_id;
    end if;

  elsif p_type = 'payslip' then   -- T5-9 (D): one employee's line of an approved / paid run; no id, no bank, no account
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
     where l.company_id = p_company and l.id = p_id and r.status in ('approved', 'paid');
    if found then
      -- the employee's own allowances and deductions (an employer contribution is not his pay; no account ids)
      select coalesce(jsonb_agg(jsonb_build_object('kind', x ->> 'kind', 'code', x ->> 'code', 'name_ar', x ->> 'name_ar', 'amount', (x ->> 'amount')::numeric)
                                order by case x ->> 'kind' when 'allowance' then 0 else 1 end, (x ->> 'code') collate "C"), '[]'::jsonb)
        into v_lines
        from public.payroll_lines l, jsonb_array_elements(l.components) x
       where l.company_id = p_company and l.id = p_id and x ->> 'kind' in ('allowance', 'deduction');
      v_more_key := 'adjustments';
      select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'amount', a.amount) order by a.created_at, a.id), '[]'::jsonb)
        into v_more
        from public.payroll_adjustments a
       where a.company_id = p_company and a.line_id = p_id;
    end if;

  elsif p_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id, v.party_snapshot, v.seller_snapshot,   -- M7: + the snapshot; T7-A1: + the seller snapshot
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_party, v_seller, v_doc   -- T7-A1: + v_seller
      from public.vouchers v
      join public.cash_accounts ca on ca.company_id = v.company_id and ca.id = v.cash_account_id
     where v.company_id = p_company and v.id = p_id and v.type = 'receipt' and v.party_type = 'customer' and v.status <> 'draft';
    if found then
      v_more_key := 'allocations';
      select coalesce(jsonb_agg(jsonb_build_object('number', i.number, 'currency', a.currency, 'amount', a.amount)
                                order by i.due_date nulls last, i.invoice_date, i.posted_at, i.number collate "C"), '[]'::jsonb)
        into v_more
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
       where a.company_id = p_company and a.voucher_id = p_id and a.document_type = 'sales_invoice';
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
           where a.company_id = p_company and a.voucher_id = p_id and a.document_type = 'customer_debit'),
        'on_account', (private.customer_receipt_result(p_company, p_id) -> 'unallocated'));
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
      into v_company from public.companies c where c.id = p_company;
  end if;
  -- T7-A3b (the owner's decision of 2026-12-20; was T7-A3 B): every sales invoice link shows its buyer's tax number and registration, whatever
  -- the customer's type; their values come from the snapshot as issued (the live row only when the invoice holds none), null = not set
  v_invoice_buyer := p_type = 'sales_invoice';
  v_out := jsonb_build_object(
    'type', p_type,
    'company', v_company,   -- M3: was jsonb_build_object('name', <name>); T7-A1: the seller snapshot first
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = p_company and b.id = v_branch),
    -- M7: the customer as the document was issued to him (its snapshot), else as he is now; never his national ID, e-mail or contact
    -- (T8-4: his phone and address are added below, on an invoice and a quote alone). T7-A3b (A): his name, tax number and registration on a sales invoice (any type); {name} alone on every other document
    'customer', case when v_party is not null
                     then case when v_invoice_buyer   -- T7-A3b
                               then jsonb_build_object('name', v_party ->> 'name', 'tax_number', v_party ->> 'tax_number',
                                                       'commercial_registration', v_party ->> 'commercial_registration')
                               else jsonb_build_object('name', v_party ->> 'name') end   -- T7-A3
                     else (select case when v_invoice_buyer   -- T7-A3b
                                       then jsonb_build_object('name', cu.name, 'tax_number', cu.tax_number, 'commercial_registration', cu.commercial_registration)
                                       else jsonb_build_object('name', cu.name) end   -- T7-A3
                             from public.customers cu where cu.company_id = p_company and cu.id = v_customer) end,
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  -- T8-4: the customer's phone and address on a sales invoice and a quote, as they are now (contact data, not his tax identity: never in the
  -- snapshot); a key only for what is written, and nothing for the walk-in customer
  if p_type in ('sales_invoice', 'sales_quote') and jsonb_typeof(v_out -> 'customer') = 'object' then
    v_out := jsonb_set(v_out, '{customer}', (v_out -> 'customer') || coalesce(
      (select jsonb_strip_nulls(jsonb_build_object('phone', nullif(btrim(cu.phone), ''), 'address', nullif(btrim(cu.address), '')))
         from public.customers cu where cu.company_id = p_company and cu.id = v_customer and not cu.is_cash_customer), '{}'::jsonb));
  end if;
  -- T8-4 end
  if p_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             -- M7: the supplier as the order was sent to him (its snapshot), else as he is now; never his bank data, phone, e-mail, contact or
             -- address. T7-A3 (C): his name alone (M7's tax number and registration dropped: the controller's ruling A3)
             || jsonb_build_object('supplier', case when v_party is not null
                                                    then jsonb_build_object('name', v_party ->> 'name')   -- T7-A3
                                                    else (select jsonb_build_object('name', s.name)   -- T7-A3
                                                            from public.suppliers s where s.company_id = p_company and s.id = v_supplier) end);
  elsif p_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = p_company and e.id = v_employee));
  end if;
  return v_out;
end $$;
revoke all on function private.document_view_build(uuid, text, uuid) from public, anon, authenticated, service_role;

create or replace function public.public_document_view(p_token text)
returns jsonb
language plpgsql volatile security definer set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_link  record;
  v_rule  record;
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

  return private.document_view_build(v_link.company_id, v_link.document_type, v_link.document_id);   -- T8-5: was the body itself
end $$;

create function public.document_view(p_company_id uuid, p_doc_type text, p_doc_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
set statement_timeout = '5s'
as $$
declare v_state text;
begin
  perform private.authorize(p_company_id, null, null, false);
  perform private.share_check_args(p_doc_type, p_doc_id);
  if p_doc_type = 'customer_statement' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_type', 'code', 'invalid')))::text;
  end if;
  v_state := private.share_doc_visible(p_company_id, p_doc_type, p_doc_id);
  if v_state is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_state = 'draft' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_id', 'code', 'not_posted')))::text;
  end if;
  return private.document_view_build(p_company_id, p_doc_type, p_doc_id);
end $$;

revoke all on function public.document_view(uuid, text, uuid) from public, anon;
grant execute on function public.document_view(uuid, text, uuid) to authenticated;
