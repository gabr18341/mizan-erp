-- N6 fix round 1 (review I-3): the public share page of a customer receipt. public_document_view (latest body 20270112000005; same signature,
-- volatility, statement timeout, token format, rate limit 'rpc:public_document_view', NOT_FOUND rules and grants: anon only) listed the invoices a
-- receipt settled and nothing else, so a receipt that paid an opening balance or another earlier debt by name (20270113000014) showed no allocation
-- and the page said "a credit on the account". The receipt answer now adds, beside allocations (unchanged):
--   debit_allocations: [{kind 'opening_balance' | 'earlier_debt', date, reference (the customer's own reference of an opening line, else null),
--                        currency, amount}] - the earlier debts it settled by name, oldest first; no id of any kind;
--   on_account: the part of the receipt left on the customer's account, in the receipt currency (= customer_receipt_result.unallocated: amount less
--               the invoices and debts it names). An automatic receipt's share for an older debt (O39) is in on_account, as on the collect screen.
-- Invoices and returns answer exactly as before. Change marked "N6".
set local lock_timeout = '5s';

-- ================================================================ public_document_view (latest earlier body: 20270112000005)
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

  else  -- customer_receipt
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
    || jsonb_build_object(v_more_key, v_more) || v_extra;
end $$;

revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;
