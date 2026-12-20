-- Mizan T7-A3: what the anonymous share page shows about the buyer (هوية المشتري على صفحة المشاركة بقاعدة المالك). M7 (20270121000007) made
-- public_document_view return the buyer's tax number and commercial registration on every shared document type, an individual's included. The
-- owner has ruled that this was not intended: they appear ONLY on a sales invoice link, and only when the customer is a company.
--
-- Decisions
--   A. `customer` (sales_invoice, sales_return, sales_quote, customer_receipt):
--        * {name, tax_number, commercial_registration} when the link is a sales_invoice AND the customer is a company (both keys present,
--          null = not set, as before);
--        * {name} alone otherwise: a return, a quote and a customer receipt (whoever the customer), an individual's invoice, the cash
--          customer's invoice (the cash customer is always an individual: customers_cash_identity_check, 20270121000005 C).
--        * null when the document names no readable customer (as before: the live lookup finds no row).
--   B. "The customer is a company" is decided from the document AS IT WAS ISSUED: its party snapshot's `customer_type` (every v1 customer
--      snapshot carries it: private.customer_party_snapshot, 20270121000007 B; the M7 backfill ran after M5 gave every customer a type). Only
--      a document with NO snapshot (a draft quote, a document the M7 backfill did not reach) reads the customer's live row
--      (customers.customer_type, not null). A snapshot whose customer_type is missing, null or anything but the exact text 'company' is NOT a
--      company: in doubt the page shows less, never more. The live row is never consulted when a snapshot exists, so a customer who became an
--      individual after an invoice was issued to his company keeps the invoice's numbers, and a customer who became a company does not
--      reveal numbers on an invoice issued to him as an individual.
--   C. `supplier` of a purchase_order: {name} alone (controller's ruling A3: the order drops the supplier's tax number and registration too;
--      null as before when no supplier row is readable).
--   D. Named keys only (carry ruling 2): what is returned about the buyer is built key by key from the snapshot or the live row, never a
--      stored snapshot passed through. The same for the seller (carry ruling 1, marked T7-A1h): `company` is built from the ten NAMED keys of
--      the stored seller snapshot (no longer `v_seller - 'v'`), so a key a future writer adds to a stored snapshot never reaches an anonymous
--      visitor. For today's data the answer is identical (every v1 seller snapshot holds exactly the version and the ten keys).
--   E. Nothing more reaches an anonymous visitor than before, for any type: still never the national ID, the party's phone, e-mail, address,
--      contact or code, never bank data. The employee of a payslip ({name, code}) and every other part of the answer are unchanged.
--   F. The share views (src/features/sales/components/SharedDocumentView.tsx, src/features/purchases/components/SharedOrderView.tsx) already
--      print a tax number or registration only when present and not blank (partySnapshot / oneLine): {name} alone shows the name, no empty
--      label. No view change; src/types/share.ts documents the rule on SharedParty.
--
-- New: nothing (no table, column, function, permission or error code; scripts/rpc-signatures.json unchanged: 187).
-- Redefined (same signature, volatility, security definer, search_path, settings and grants): public.public_document_view(text) - latest
-- earlier body: 20270122000001_seller_snapshot.sql. Changes marked "T7-A3" (the buyer) and "T7-A1h" (the seller's named keys).
set local lock_timeout = '5s';

-- ================================================================ public_document_view (latest earlier body: 20270122000001)
-- The body of 20270122000001 byte for byte, but for the lines marked "T7-A3" (the buyer: A-C) and "T7-A1h" (the seller's named keys: D).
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
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;
