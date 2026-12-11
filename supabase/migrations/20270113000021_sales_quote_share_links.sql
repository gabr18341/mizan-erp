-- T004 follow-ups Task 8: share links for sales quotes (عروض الأسعار), the DATABASE half. A quote is shared like an invoice: share_link_create /
-- share_link_revoke (members) and the anonymous public_document_view accept 'sales_quote'. No new function, no new permission, no signature changes.
-- Decisions:
--  A. A quote may be shared in ANY status (draft, sent, accepted, rejected, converted): it is numbered at creation (QUOTE-<branch>-<n>), so
--     share_doc_visible answers 'posted' for every status and share_link_create never answers doc_id/not_posted for a quote. Sending the link on
--     WhatsApp marks a draft quote as sent in the UI (Task 9, through sales_quote_save); nothing here changes a quote.
--  B. Who may share = who may read: the branch scope AND one of sales.invoice.create, sales.invoice.post, pos.use, reports.profit.view
--     (exactly sales_quotes_select). Another branch, another company or a missing quote = NOT_FOUND.
--  C. The public answer for a quote: {type:'sales_quote', company:{name}, branch:{name_ar,name_en,address,phone}, customer:{name},
--     document:{number, date (quote_date), valid_until, expired, status, currency, subtotal, discount_total, tax_total, total, notes},
--     lines:[{line_no,item_name_ar,item_name_en,unit_name_ar,unit_name_en,qty,unit_price,discount,tax_amount,line_total}]}. No id, no cost or
--     margin (list_price and price_rate are not read), no member, no payments or allocations. `expired` = valid_until < today in the COMPANY zone
--     (the "today" sales_quote_to_invoice judges with), false without a valid_until. No logo (the share page has no session).
--  D. private.register_share_token (POS offline) keeps refusing quotes: its type CASE ended in a bare else that looked up a receipt voucher, so a
--     type newly accepted by share_check_args would have registered against a voucher id. Redefined with explicit branches (sales_invoice,
--     sales_return, customer_receipt) and NOT_FOUND for every other type (pinned by qsh_06).
--  E. public_document_view stays the ONLY function anon executes, with the same signature, volatility, statement timeout, token format, rate
--     limit and NOT_FOUND rules. Invoices, returns and receipts answer exactly as before (qsh_07).
-- Redefines (same signatures):
--   private.share_check_args(text, uuid)               latest earlier body: 20270112000005
--   private.share_doc_visible(uuid, text, uuid)        latest earlier body: 20270112000005
--   private.register_share_token(uuid,text,uuid,text,uuid) latest earlier body: 20270112000005
--   public.public_document_view(text)                  latest earlier body: 20270113000015
-- Changes are marked "Q" in the bodies.
set local lock_timeout = '5s';

-- ================================================================ the type check (Q)
alter table private.share_links drop constraint share_links_document_type_check,
  add constraint share_links_document_type_check check (document_type in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote'));

-- ================================================================ private.share_check_args (latest earlier body: 20270112000005)
create or replace function private.share_check_args(p_type text, p_id uuid)
returns void
language plpgsql immutable set search_path = ''
as $$
declare v_errors jsonb := '[]'::jsonb;
begin
  if p_type is null or p_type not in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote') then   -- Q: sales_quote
    v_errors := v_errors || jsonb_build_object('field', 'doc_type', 'code', 'invalid');
  end if;
  if p_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'doc_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
end $$;

-- ================================================================ private.share_doc_visible (latest earlier body: 20270112000005)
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
  else
    return null;
  end if;
  if v_branch is null or not v_ok or not private.can_access_branch(p_company, v_branch) then
    return null;
  end if;
  return case when v_status = 'draft' then 'draft' else 'posted' end;
end $$;

-- ================================================================ private.register_share_token (latest earlier body: 20270112000005)
create or replace function private.register_share_token(p_company uuid, p_doc_type text, p_doc_id uuid, p_token text, p_member uuid)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare v_found boolean; v_type text; v_id uuid;
begin
  perform private.share_check_args(p_doc_type, p_doc_id);
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'token', 'code', 'invalid')))::text;
  end if;
  v_found := case p_doc_type
    when 'sales_invoice' then exists (select 1 from public.sales_invoices i where i.company_id = p_company and i.id = p_doc_id and i.status <> 'draft')
    when 'sales_return' then exists (select 1 from public.sales_returns r where r.company_id = p_company and r.id = p_doc_id)
    when 'customer_receipt' then exists (select 1 from public.vouchers v where v.company_id = p_company and v.id = p_doc_id and v.type = 'receipt'
                                                   and v.party_type = 'customer' and v.status <> 'draft')
    else false end;   -- Q: was a bare else (any type that passed share_check_args looked up a receipt voucher); now every other type, quotes included, is refused
  if not v_found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('share-token:' || p_token, 0));
  select s.document_type, s.document_id into v_type, v_id from private.share_links s where s.token = p_token;
  if found then
    if v_type = p_doc_type and v_id = p_doc_id
       and exists (select 1 from private.share_links s where s.token = p_token and s.company_id = p_company) then
      return;
    end if;
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'token', 'code', 'conflict')))::text;
  end if;
  insert into private.share_links (company_id, token, document_type, document_id, created_by)
  values (p_company, p_token, p_doc_type, p_doc_id, p_member);
end $$;

-- ================================================================ public.public_document_view (latest earlier body: 20270113000015)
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
  v_company text;
  v_extra jsonb := '{}'::jsonb;   -- N6: the receipt's named non-invoice settlements and its on-account part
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
    select i.branch_id, i.customer_id,
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)
      into v_branch, v_customer, v_doc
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
    select r.branch_id, r.customer_id,
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_doc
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
    select q.branch_id, q.customer_id,
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_doc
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

  elsif v_link.document_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id,
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_doc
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

  select c.name into v_company from public.companies c where c.id = v_link.company_id;
  return jsonb_build_object(
    'type', v_link.document_type,
    'company', jsonb_build_object('name', v_company),
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = v_link.company_id and b.id = v_branch),
    'customer', (select jsonb_build_object('name', cu.name) from public.customers cu where cu.company_id = v_link.company_id and cu.id = v_customer),
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
end $$;

revoke all on function private.share_doc_visible(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.share_check_args(text, uuid) from public, anon, authenticated;
revoke all on function private.register_share_token(uuid, text, uuid, text, uuid) from public, anon, authenticated;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;
