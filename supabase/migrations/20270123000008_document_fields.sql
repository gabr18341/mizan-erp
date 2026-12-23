-- T009 PR A, 8: the new fields on the papers and their links (الحقول على الورق والروابط).
-- Marks as 20270123000002: a copied body without its /*T9-A>*/ ... /*<T9-A*/ parts is its latest earlier one.
--
-- Decisions
--   A. customer_party_snapshot holds name_en when the customer has one, so a document issued from now on keeps it. A snapshot already written is not touched
--      (no backfill): an old document prints as it did.
--   B. document_view_build (the link, and the same paper inside the app), each key only when there is a value, so a company that fills nothing gets the
--      answers of before: customer.name_en on every type that names a customer (the snapshot's; a draft's from the live row), branch.city,
--      invoice_footer and bank_accounts on a sales invoice and a quote (today's values, on an old document too), document.delivery {name_ar, name_en,
--      address} on a purchase order whose warehouse has an address. Never the passport number, the second phone, the WhatsApp number or the category.
--   C. A customer statement's link freezes customer.name_en with the rest of its copy.
-- Redefined (same signatures, volatility, security, settings and grants): private.customer_party_snapshot, private.document_view_build,
--   public.share_link_create.
set local lock_timeout = '5s';

-- ================================================================ private.customer_party_snapshot (latest earlier body: 20270121000007_party_snapshot.sql)
create or replace function private.customer_party_snapshot(p_c public.customers)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p_c.id is null then null else jsonb_build_object(
    'v', 1, 'kind', 'customer', 'code', p_c.code, 'name', p_c.name, 'customer_type', p_c.customer_type, 'tax_number', p_c.tax_number,
    'commercial_registration', p_c.commercial_registration, 'contact_name', p_c.contact_name, 'phone', p_c.phone, 'email', p_c.email,
    'address', p_c.address, 'is_cash_customer', p_c.is_cash_customer)/*T9-A>*/
    || case when p_c.name_en is null then '{}'::jsonb else jsonb_build_object('name_en', p_c.name_en) end/*<T9-A*/ end;
$$;

-- ================================================================ private.document_view_build (latest earlier body: 20270122000013_document_view.sql)
create or replace function private.document_view_build(p_company uuid, p_type text, p_id uuid)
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
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)/*T9-A>*/ || case when b.city is null then '{}'::jsonb else jsonb_build_object('city', b.city) end/*<T9-A*/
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
/*T9-A>*/  -- the customer's English name on every paper that names him: the one of the day of issue (an older snapshot has none), of a draft today's
  if jsonb_typeof(v_out -> 'customer') = 'object' then
    v_out := jsonb_set(v_out, '{customer}', (v_out -> 'customer') || jsonb_strip_nulls(jsonb_build_object('name_en',
      case when v_party is not null then v_party ->> 'name_en'
           else (select cu.name_en from public.customers cu where cu.company_id = p_company and cu.id = v_customer) end)));
  end if;
  -- what the company prints under an invoice and a quote, as it is now; a key only for what is set
  if p_type in ('sales_invoice', 'sales_quote') then
    v_out := v_out || (select jsonb_strip_nulls(jsonb_build_object('invoice_footer', nullif(btrim(c.settings ->> 'invoice_footer', E' \t\r\n'), ''),
                                                                   'bank_accounts', c.settings -> 'print_bank_accounts'))
                         from public.companies c where c.id = p_company);
  end if;/*<T9-A*/
  if p_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             -- M7: the supplier as the order was sent to him (its snapshot), else as he is now; never his bank data, phone, e-mail, contact or
             -- address. T7-A3 (C): his name alone (M7's tax number and registration dropped: the controller's ruling A3)
             || jsonb_build_object('supplier', case when v_party is not null
                                                    then jsonb_build_object('name', v_party ->> 'name')   -- T7-A3
                                                    else (select jsonb_build_object('name', s.name)   -- T7-A3
                                                            from public.suppliers s where s.company_id = p_company and s.id = v_supplier) end);
/*T9-A>*/    -- where the goods are to be delivered, when the order's warehouse has an address
    v_out := jsonb_set(v_out, '{document}', (v_out -> 'document') || coalesce(
      (select jsonb_build_object('delivery', jsonb_build_object('name_ar', w.name_ar, 'name_en', w.name_en, 'address', w.address))
         from public.purchase_orders o join public.warehouses w on w.company_id = o.company_id and w.id = o.warehouse_id
        where o.company_id = p_company and o.id = p_id and w.address is not null), '{}'::jsonb));/*<T9-A*/
  elsif p_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = p_company and e.id = v_employee));
  end if;
  return v_out;
end $$;

-- ================================================================ public.share_link_create (latest earlier body: 20270122000005_share_customer_statement.sql)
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
      'customer', jsonb_build_object('name', v_stmt -> 'customer' -> 'name')/*T9-A>*/
                  || (select case when cu.name_en is null then '{}'::jsonb else jsonb_build_object('name_en', cu.name_en) end
                        from public.customers cu where cu.company_id = p_company_id and cu.id = p_doc_id)/*<T9-A*/,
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
