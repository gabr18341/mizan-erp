-- T004 Task 5: public share links, the DATABASE half (PRD 04 §6, TRD 02 §3, TRD 03 §6, TRD 04 §9, TRD 07 §1.5).
-- New: the table private.share_links; the RPCs share_link_create, share_link_revoke (members) and public_document_view (anon only); the private helpers
-- private.share_doc_visible (who may share a document) and private.register_share_token (a token a POS device made offline, registered at sync by
-- pos_sync in Task 6). No permission is added.
-- Decisions:
--  A. A link is a bearer secret: token = 32 random bytes in base64url (43 characters, ^[A-Za-z0-9_-]{43}$). The table lives in PRIVATE, not public:
--     no API role reads it (anon and authenticated get "permission denied"), a member gets a token only from share_link_create, and the token is
--     never copied into audit.log (a public table would need the audit trigger and an authenticated SELECT policy, invariants 10 / 12). Who made and
--     who revoked a link are columns of the row.
--  B. Document types: 'sales_invoice' (posted or cancelled), 'sales_return', 'customer_receipt' (a T002 receipt voucher with a customer party,
--     posted or cancelled). A draft has no number: doc_id/not_posted. Another type = doc_type/invalid (quotes, statements and payslips come with
--     their own tasks and extend the check and the view).
--  C. Who may share = who may read the document: the select policy of its table, evaluated for the caller (private.share_doc_visible): the branch
--     scope AND one of the permissions that read the table (sales_invoices_select, sales_returns_select; a receipt: vouchers_select or
--     sales.receipt.post). A document the caller cannot read, of another company, or that does not exist = NOT_FOUND (no difference is shown).
--     Sharing reads: it is allowed in a read-only subscription (authorize p_write = false), and so is revoking.
--  D. One live link per document: share_link_create returns the live token (not revoked, not expired) when there is one, else makes a new one,
--     under an advisory lock per (company, type, document) so two concurrent calls return one token. share_link_revoke(company, type, document)
--     revokes every live link of the document ({revoked: n}); the next create makes a new token. expires_at is null (no expiry) unless set later.
--  E. public_document_view(p_token) is the ONLY function anon executes (TRD 07 §1.5); authenticated does not (the share page uses a session-less
--     client). It takes no company id: the token alone names the document. It is VOLATILE and counts 120 views a minute per token
--     (private.rate_limit_rules 'rpc:public_document_view', key 'tok:' || md5(token), the token itself is never written). A malformed, unknown,
--     revoked or expired token = NOT_FOUND. KNOWN LIMIT (platform_rate_limit): a raising call rolls its hit back, so only views of live tokens are
--     counted; guessing a 256-bit token is not a threat, and the per-IP limit of the Vercel firewall (TRD 07 §1.6) covers floods.
--  F. The answer shows the document and nothing else: no id of any kind, no company_id, no cost, no member, no internal note of a voucher.
--     {type, company:{name}, branch:{name_ar, name_en, address, phone}, customer:{name}, document:{...}, lines:[...], payments:[...] | allocations:[...]}
--     invoice document: {number, date, due_date, status, currency, subtotal, discount_total, tax_total, total, paid_amount, balance_due, change_amount,
--     notes, open_amount}; balance_due is the credit part frozen at post, open_amount = what is still owed now (balance_due - the posted receipts'
--     allocations, 0 for a cancelled invoice): the page shows open_amount as «المتبقي» (fix wave 1, E1 I-5); return: {number, date, status, original_number, currency, subtotal, discount_total, tax_total, total, cash_refund, balance_credit, notes};
--     lines: {line_no, item_name_ar, item_name_en, unit_name_ar, unit_name_en, qty, unit_price, discount, tax_amount, line_total} (discount = the line's
--     share of every discount); payments: {method, currency, amount, change_amount}; receipt document: {number, date, status, currency, amount,
--     method ('cash' | 'bank', the box kind), reference}, allocations: {number, currency, amount} (the invoices it settled, oldest first).
--     The logo is not served yet: company logos are not uploaded anywhere (companies.logo_path has no storage bucket); it joins the answer with them.
--  G. private.register_share_token(company, type, document, token, member): a token a POS device made offline (TRD 04 §9). Same checks of type and
--     format; the document must exist in the company and be posted (else NOT_FOUND); the same token for the same document again = nothing (a re-sent
--     batch); the token already used for another document = VALIDATION_FAILED token/conflict. Not executable by any API role.
set local lock_timeout = '5s';

-- ================================================================ private.share_links (decision A)
create table private.share_links (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  token         text not null unique check (token ~ '^[A-Za-z0-9_-]{43}$'),
  document_type text not null check (document_type in ('sales_invoice', 'sales_return', 'customer_receipt')),
  document_id   uuid not null,
  created_at    timestamptz not null default now(),
  created_by    uuid,
  revoked_at    timestamptz,
  revoked_by    uuid,
  expires_at    timestamptz,
  foreign key (company_id, created_by) references public.company_members (company_id, id) on delete restrict,
  foreign key (company_id, revoked_by) references public.company_members (company_id, id) on delete restrict,
  check (revoked_by is null or revoked_at is not null)
);
create index share_links_doc_idx on private.share_links (company_id, document_type, document_id);
create index share_links_created_by_idx on private.share_links (company_id, created_by);
create index share_links_revoked_by_idx on private.share_links (company_id, revoked_by);
revoke all on private.share_links from public, anon, authenticated;

-- ================================================================ who may share a document (decision C)
-- 'posted' | 'draft' when the caller can read the document of that type in the company, null when not (missing, another company, out of scope).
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
  else
    return null;
  end if;
  if v_branch is null or not v_ok or not private.can_access_branch(p_company, v_branch) then
    return null;
  end if;
  return case when v_status = 'draft' then 'draft' else 'posted' end;
end $$;

-- ================================================================ share_link_create / share_link_revoke (decisions B-D)
create or replace function private.share_check_args(p_type text, p_id uuid)
returns void
language plpgsql immutable set search_path = ''
as $$
declare v_errors jsonb := '[]'::jsonb;
begin
  if p_type is null or p_type not in ('sales_invoice', 'sales_return', 'customer_receipt') then
    v_errors := v_errors || jsonb_build_object('field', 'doc_type', 'code', 'invalid');
  end if;
  if p_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'doc_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
end $$;

create or replace function public.share_link_create(p_company_id uuid, p_doc_type text, p_doc_id uuid)
returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare v_member uuid; v_state text; v_token text;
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

  perform pg_advisory_xact_lock(hashtextextended('share:' || p_company_id::text || ':' || p_doc_type || ':' || p_doc_id::text, 0));
  select s.token into v_token from private.share_links s
   where s.company_id = p_company_id and s.document_type = p_doc_type and s.document_id = p_doc_id
     and s.revoked_at is null and (s.expires_at is null or s.expires_at > now())
   order by s.created_at desc, s.id limit 1;
  if v_token is not null then
    return v_token;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into private.share_links (company_id, token, document_type, document_id, created_by)
  values (p_company_id, v_token, p_doc_type, p_doc_id, v_member);
  return v_token;
end $$;

create or replace function public.share_link_revoke(p_company_id uuid, p_doc_type text, p_doc_id uuid)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare v_member uuid; v_n int;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  perform private.share_check_args(p_doc_type, p_doc_id);
  if private.share_doc_visible(p_company_id, p_doc_type, p_doc_id) is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('share:' || p_company_id::text || ':' || p_doc_type || ':' || p_doc_id::text, 0));
  update private.share_links s set revoked_at = now(), revoked_by = v_member
   where s.company_id = p_company_id and s.document_type = p_doc_type and s.document_id = p_doc_id
     and s.revoked_at is null and (s.expires_at is null or s.expires_at > now());
  get diagnostics v_n = row_count;
  return jsonb_build_object('revoked', v_n);
end $$;

-- ================================================================ private.register_share_token (decision G)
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
    else exists (select 1 from public.vouchers v where v.company_id = p_company and v.id = p_doc_id and v.type = 'receipt'
                                                   and v.party_type = 'customer' and v.status <> 'draft') end;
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

-- ================================================================ public_document_view (decisions E, F)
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
    || jsonb_build_object(v_more_key, v_more);
end $$;

-- ================================================================ grants (TRD 07 §1.5: anon executes public_document_view and nothing else)
revoke all on function private.share_doc_visible(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.share_check_args(text, uuid) from public, anon, authenticated;
revoke all on function private.register_share_token(uuid, text, uuid, text, uuid) from public, anon, authenticated;
revoke all on function public.share_link_create(uuid, text, uuid) from public, anon, authenticated;
revoke all on function public.share_link_revoke(uuid, text, uuid) from public, anon, authenticated;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.share_link_create(uuid, text, uuid) to authenticated;
grant execute on function public.share_link_revoke(uuid, text, uuid) to authenticated;
grant execute on function public.public_document_view(text) to anon;
