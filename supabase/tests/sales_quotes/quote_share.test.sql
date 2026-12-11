-- T004 follow-ups Task 8 (migration 20270113000021): share links for sales quotes. share_link_create / share_link_revoke and the anonymous
-- public_document_view accept 'sales_quote'; a quote of any status is shareable; private.register_share_token still refuses quotes.
-- Helpers: invoices.test.sql (tests.sinv_*), quotes (tests.sinv_q*), share_links.test.sql (tests.shr_*), returns / receipts helpers.

-- a quote of two lines for the credit customer (SDG), saved by the owner; returns the saved answer
create or replace function tests.qsh_quote(r jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.sinv_qsave(r, 'user', tests.sinv_qp(r,
           jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 2, 25), tests.sinv_l(tests.tr_k(r, 'bi'), 1, 40)),
           jsonb_build_object('customer_id', tests.tr_k(r, 'cc'), 'notes', 'عرض تجريبي') || coalesce(p_extra, '{}'::jsonb)));
end $$;

-- ------------------------------------------------------------------ qsh_01 a draft quote is shareable; one live token
create or replace function tests.test_qsh_01_share_draft_quote()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh01@x.test'); q jsonb; t text; t2 text; i int; st text;
begin
  q := tests.qsh_quote(r);
  return next is(q ->> 'status', 'draft', 'the quote is a draft');
  t := tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid);
  return next ok(t ~ '^[A-Za-z0-9_-]{43}$', 'a draft quote gets a 43-character token (no not_posted refusal)');
  t2 := tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid);
  return next is(t2, t, 'the same call again returns the same token');
  -- any status is shareable (decision A); sharing changes nothing on the quote
  foreach st in array array['sent', 'accepted', 'rejected'] loop
    perform tests.as_postgres();
    update public.sales_quotes set status = st where id = (q ->> 'id')::uuid;
    return next is(tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid), t, 'a ' || st || ' quote is shareable');
  end loop;
  perform tests.as_postgres();
  update public.sales_quotes set status = 'converted' where id = (q ->> 'id')::uuid;
  return next is(tests.shr_view(t) -> 'document' ->> 'status', 'converted', 'a converted quote is shareable and shows its status');
  perform tests.as_postgres();
  return next is((select status from public.sales_quotes where id = (q ->> 'id')::uuid), 'converted', 'sharing did not touch the quote');
  -- the cashier (pos.use) may share; the unrelated stranger may not
  return next is(tests.shr_create(r, 'cash_u', 'sales_quote', (q ->> 'id')::uuid), t, 'a member who reads quotes (pos.use) gets the same token');
  return next ok(has_function_privilege('anon', 'public.public_document_view(text)', 'execute'), 'anon still executes public_document_view');
  return next ok(not has_function_privilege('anon', 'public.share_link_create(uuid, text, uuid)', 'execute'), '... and nothing else of sharing');
  return next ok(not has_function_privilege('anon', 'private.share_doc_visible(uuid, text, uuid)', 'execute'), '... not the private helper either');
end $$;

-- ------------------------------------------------------------------ qsh_02 branch scope, company scope, wrong type
create or replace function tests.test_qsh_02_scope_and_wrong_type()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh02@x.test'); c uuid := tests.tr_k(r, 'company');
  r2 jsonb := tests.sinv_new('qsh02b@x.test'); q jsonb; q2 jsonb; inv uuid; e jsonb;
begin
  q := tests.qsh_quote(r);
  q2 := tests.qsh_quote(r2);
  inv := tests.shr_invoice(r);
  e := tests.shr_cerr(r, 'bm_u', 'sales_quote', (q ->> 'id')::uuid);
  return next is(e ->> 'code', 'NOT_FOUND', 'a member of another branch: NOT_FOUND');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  e := tests.inv_err(format($q$select public.share_link_revoke(%L, 'sales_quote', %L)$q$, c, q ->> 'id'));
  return next is(e ->> 'code', 'NOT_FOUND', '... nor may he revoke');
  e := tests.shr_cerr(r, 'user', 'sales_quote', (q2 ->> 'id')::uuid);
  return next is(e ->> 'code', 'NOT_FOUND', 'a quote of another company: NOT_FOUND');
  e := tests.shr_cerr(r2, 'user', 'sales_quote', (q ->> 'id')::uuid);
  return next is(e ->> 'code', 'NOT_FOUND', '... from the other side too');
  e := tests.shr_cerr(r, 'user', 'sales_quote', gen_random_uuid());
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown quote: NOT_FOUND');
  e := tests.shr_cerr(r, 'user', 'sales_quote', inv);
  return next is(e ->> 'code', 'NOT_FOUND', 'an invoice id named as a quote: NOT_FOUND');
  e := tests.shr_cerr(r, 'user', 'sales_invoice', (q ->> 'id')::uuid);
  return next is(e ->> 'code', 'NOT_FOUND', 'a quote id named as an invoice: NOT_FOUND');
  e := tests.shr_cerr(r, 'user', 'sales_quote', null);
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_id","code":"required"}]'::jsonb, 'no document: doc_id/required');
  -- a link row whose type does not match the id never shows a document
  perform tests.as_postgres();
  insert into private.share_links (company_id, token, document_type, document_id) values
    (c, 'W' || repeat('a', 42), 'sales_invoice', (q ->> 'id')::uuid),
    (c, 'Q' || repeat('a', 42), 'sales_quote', inv),
    (tests.tr_k(r2, 'company'), 'X' || repeat('a', 42), 'sales_quote', (q ->> 'id')::uuid);
  return next is(tests.shr_verr('W' || repeat('a', 42)) ->> 'code', 'NOT_FOUND', 'a link of type invoice on a quote id: NOT_FOUND');
  return next is(tests.shr_verr('Q' || repeat('a', 42)) ->> 'code', 'NOT_FOUND', 'a link of type quote on an invoice id: NOT_FOUND');
  return next is(tests.shr_verr('X' || repeat('a', 42)) ->> 'code', 'NOT_FOUND', 'a link of another company on this company''s quote: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ qsh_03 what anon sees
create or replace function tests.test_qsh_03_public_shape()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh03@x.test'); q jsonb; t text; v jsonb; vu date;
begin
  vu := (now() at time zone 'Africa/Khartoum')::date + 10;
  q := tests.qsh_quote(r, jsonb_build_object('valid_until', vu, 'discount', 10));
  t := tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid);
  v := tests.shr_view(t);
  perform tests.as_postgres();
  return next is(v ->> 'type', 'sales_quote', 'anon reads the quote of the token');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v) x),
                 array['branch', 'company', 'customer', 'document', 'lines', 'type'], 'the top-level keys: no payments, no allocations');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'document') x),
                 array['currency', 'date', 'discount_total', 'expired', 'notes', 'number', 'status', 'subtotal', 'tax_total', 'total', 'valid_until'],
                 'the document keys');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'lines' -> 0) x),
                 array['discount', 'item_name_ar', 'item_name_en', 'line_no', 'line_total', 'qty', 'tax_amount', 'unit_name_ar', 'unit_name_en', 'unit_price'],
                 'the line keys');
  return next is(v -> 'document' ->> 'number', q ->> 'number', '... its number');
  return next is(v -> 'document' ->> 'date', q ->> 'quote_date', '... its date');
  return next is(v -> 'document' ->> 'valid_until', vu::text, '... valid until');
  return next is(v -> 'document' -> 'expired', 'false'::jsonb, '... not expired');
  return next is(v -> 'document' ->> 'status', 'draft', '... its status');
  return next is((v -> 'document' ->> 'total')::numeric, 80::numeric, '... its total');
  return next is((v -> 'document' ->> 'discount_total')::numeric, 10::numeric, '... its discount');
  return next is(v -> 'document' ->> 'notes', 'عرض تجريبي', '... its notes');
  return next is(jsonb_array_length(v -> 'lines'), 2, '... two lines');
  return next is((v -> 'lines' -> 0 ->> 'qty')::numeric, 2::numeric, '... in line order');
  return next is(v -> 'customer' ->> 'name', 'عميل آجل', '... the customer name');
  return next ok(v -> 'branch' ->> 'name_ar' is not null and v -> 'company' ->> 'name' is not null, '... the branch and the company');
  -- no key anywhere ends in id, and no uuid, cost, margin, member or list price
  return next ok(v::text !~ '"[A-Za-z_]*id"[[:space:]]*:', 'no key matching id$ anywhere in the answer');
  return next ok(v::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', 'no uuid in the answer');
  return next ok(v::text !~* '(cost|margin|list_price|price_rate|member|created_by|updated_by|company_id|request)', 'no cost, margin, list price, rate, member or request key');
  perform tests.as_anon();
  return next throws_ok($q$select * from private.share_links$q$, '42501', null, 'anon cannot read the links table');
  return next throws_ok($q$select * from public.sales_quotes$q$, '42501', null, 'anon cannot read quotes directly');
end $$;

-- ------------------------------------------------------------------ qsh_04 Review Focus 1: expired is judged in the company zone
create or replace function tests.test_qsh_04_expired_in_company_zone()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh04@x.test'); c uuid := tests.tr_k(r, 'company'); q jsonb; t text; qid uuid; d date;
begin
  q := tests.qsh_quote(r);
  qid := (q ->> 'id')::uuid;
  t := tests.shr_create(r, 'user', 'sales_quote', qid);
  perform tests.as_postgres();
  return next is((select timezone from public.companies where id = c), 'Africa/Khartoum', 'the company zone is Africa/Khartoum');
  d := (now() at time zone 'Africa/Khartoum')::date;
  update public.sales_quotes set quote_date = d - 5, valid_until = d - 1 where id = qid;
  return next is(tests.shr_view(t) -> 'document' -> 'expired', 'true'::jsonb, 'valid_until = yesterday (company zone): expired');
  perform tests.as_postgres();
  update public.sales_quotes set valid_until = d where id = qid;
  return next is(tests.shr_view(t) -> 'document' -> 'expired', 'false'::jsonb, 'valid_until = today (company zone): not expired');
  perform tests.as_postgres();
  update public.sales_quotes set valid_until = null where id = qid;
  return next is(tests.shr_view(t) -> 'document' -> 'expired', 'false'::jsonb, 'no valid_until: never expired');
  -- the zone is the company's, not the server's: a zone 14 hours ahead of UTC has its own today
  perform tests.as_postgres();
  update public.companies set timezone = 'Pacific/Kiritimati' where id = c;
  d := (now() at time zone 'Pacific/Kiritimati')::date;
  update public.sales_quotes set valid_until = d - 1 where id = qid;
  return next is(tests.shr_view(t) -> 'document' -> 'expired', 'true'::jsonb, 'another company zone: yesterday there is expired');
  perform tests.as_postgres();
  update public.sales_quotes set valid_until = d where id = qid;
  return next is(tests.shr_view(t) -> 'document' -> 'expired', 'false'::jsonb, '... and today there is not');
end $$;

-- ------------------------------------------------------------------ qsh_05 revoke
create or replace function tests.test_qsh_05_revoked_link()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh05@x.test'); c uuid := tests.tr_k(r, 'company'); q jsonb; t text; t2 text;
begin
  q := tests.qsh_quote(r);
  t := tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid);
  return next is(tests.shr_view(t) ->> 'type', 'sales_quote', 'the live link works');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.share_link_revoke(c, 'sales_quote', (q ->> 'id')::uuid), '{"revoked":1}'::jsonb, 'revoke ends the live link');
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', 'a revoked link: NOT_FOUND');
  t2 := tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid);
  return next ok(t2 <> t, 'a new link has a new token');
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', '... the old one stays dead');
  perform tests.as_postgres();
  update private.share_links set expires_at = now() - interval '1 second' where token = t2;
  return next is(tests.shr_verr(t2) ->> 'code', 'NOT_FOUND', 'an expired link: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ qsh_06 the offline POS registration still refuses quotes
create or replace function tests.test_qsh_06_register_share_token_refuses_quotes()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh06@x.test'); c uuid := tests.tr_k(r, 'company'); q jsonb; e jsonb; t text := 'Qq_-' || repeat('b', 39);
  t2 text := 'Rr_-' || repeat('c', 39); t3 text := 'Ss_-' || repeat('d', 39); inv uuid; rcp jsonb; m uuid := tests.tr_k(r, 'owner_m');
begin
  q := tests.qsh_quote(r);
  inv := tests.shr_invoice(r);
  rcp := tests.srcp_post(r, 'user', tests.srcp_pl(r, tests.tr_k(r, 'cc'), 6000));
  perform tests.as_postgres();
  e := tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'sales_quote', q ->> 'id', t, tests.tr_k(r, 'owner_m')));
  return next is(e ->> 'code', 'NOT_FOUND', 'register_share_token(sales_quote): NOT_FOUND');
  return next is((select count(*)::int from private.share_links where token = t), 0, '... nothing registered');
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', '... and the token shows nothing');
  perform tests.as_postgres();
  -- the hole: a REAL receipt voucher id passed under a type that is not a receipt must not register (a bare else used to look up vouchers)
  e := tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'sales_quote', rcp ->> 'id', t, m));
  return next is(e ->> 'code', 'NOT_FOUND', 'a receipt voucher id as sales_quote: NOT_FOUND');
  e := tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'not_a_doc_type', rcp ->> 'id', t, m));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_type","code":"invalid"}]'::jsonb, 'an unknown type: doc_type/invalid');
  return next is((select count(*)::int from private.share_links where token = t), 0, '... nothing registered under either');
  -- the valid types still register
  perform private.register_share_token(c, 'customer_receipt', (rcp ->> 'id')::uuid, t2, m);
  return next is((select document_type from private.share_links where token = t2), 'customer_receipt', 'customer_receipt still registers');
  perform private.register_share_token(c, 'sales_invoice', inv, t3, m);
  return next is((select document_type from private.share_links where token = t3), 'sales_invoice', 'sales_invoice still registers');
  return next ok(not has_function_privilege('authenticated', 'private.register_share_token(uuid, text, uuid, text, uuid)', 'execute'), 'no API role executes it');
end $$;

-- ------------------------------------------------------------------ qsh_07 invoices, returns and receipts answer as before
create or replace function tests.test_qsh_07_other_types_unchanged()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('qsh07@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc');
  inv uuid; ret jsonb; rcp jsonb; v jsonb; e jsonb;
begin
  inv := tests.shr_invoice(r);
  v := tests.shr_view(tests.shr_create(r, 'user', 'sales_invoice', inv));
  perform tests.as_postgres();
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v) x),
                 array['branch', 'company', 'customer', 'document', 'lines', 'payments', 'type'], 'invoice: the top-level keys');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'document') x),
                 array['balance_due', 'change_amount', 'currency', 'date', 'discount_total', 'due_date', 'notes', 'number', 'open_amount', 'paid_amount', 'status', 'subtotal', 'tax_total', 'total'],
                 'invoice: the document keys');
  return next is(((v -> 'document' ->> 'total')::numeric, (v -> 'document' ->> 'open_amount')::numeric, jsonb_array_length(v -> 'lines')), (13000::numeric, 13000::numeric, 2),
                 'invoice: total, open amount, lines');
  return next is(v -> 'payments' -> 0 ->> 'method', 'credit', 'invoice: payments');

  ret := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv), 1)), jsonb_build_array(tests.sinv_p('credit', 5000))));
  v := tests.shr_view(tests.shr_create(r, 'user', 'sales_return', (ret ->> 'id')::uuid));
  perform tests.as_postgres();
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v) x),
                 array['branch', 'company', 'customer', 'document', 'lines', 'payments', 'type'], 'return: the top-level keys');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'document') x),
                 array['balance_credit', 'cash_refund', 'currency', 'date', 'discount_total', 'notes', 'number', 'original_number', 'status', 'subtotal', 'tax_total', 'total'],
                 'return: the document keys');
  return next is(((v -> 'document' ->> 'total')::numeric, v -> 'document' ->> 'original_number'),
                 (5000::numeric, (select number from public.sales_invoices where id = inv)), 'return: total and the invoice it returns');

  rcp := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 6000));
  v := tests.shr_view(tests.shr_create(r, 'user', 'customer_receipt', (rcp ->> 'id')::uuid));
  perform tests.as_postgres();
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v) x),
                 array['allocations', 'branch', 'company', 'customer', 'debit_allocations', 'document', 'lines', 'on_account', 'type'], 'receipt: the top-level keys');
  return next is((select array_agg(x order by x collate "C") from jsonb_object_keys(v -> 'document') x),
                 array['amount', 'currency', 'date', 'method', 'number', 'reference', 'status'], 'receipt: the document keys');
  return next is(((v -> 'document' ->> 'amount')::numeric, (v -> 'allocations' -> 0 ->> 'amount')::numeric, v -> 'allocations' -> 0 ->> 'number'),
                 (6000::numeric, 6000::numeric, (select number from public.sales_invoices where id = inv)), 'receipt: amount and the invoice it settled');

  e := tests.shr_cerr(r, 'user', 'not_a_doc_type', inv);
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_type","code":"invalid"}]'::jsonb, 'another type is still refused');
end $$;
