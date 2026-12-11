-- T004 Task 5: public share links (migration 20270112000005): share_link_create, share_link_revoke, private.register_share_token and the anonymous
-- public_document_view (one document per token, no internal id, no cost, NOT_FOUND for a revoked / expired / unknown token, 120 views a minute per token).
-- Helpers: invoices.test.sql (tests.sinv_*), returns.test.sql (tests.sret_*), receipts.test.sql (tests.srcp_*).

create or replace function tests.shr_create(r jsonb, p_user text, p_type text, p_id uuid)
returns text language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.share_link_create(tests.tr_k(r, 'company'), p_type, p_id);
end $$;

create or replace function tests.shr_cerr(r jsonb, p_user text, p_type text, p_id uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.share_link_create(%L, %L, %L)$q$, tests.tr_k(r, 'company'), p_type, p_id));
end $$;

create or replace function tests.shr_view(p_token text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_anon();
  return public.public_document_view(p_token);
end $$;

create or replace function tests.shr_verr(p_token text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_anon();
  return tests.inv_err(format($q$select public.public_document_view(%L)$q$, p_token));
end $$;

-- a posted invoice of the cash-sale kind for the credit customer: 2 x A at 5,000 and 1 x BI at 3,000 on credit
create or replace function tests.shr_invoice(r jsonb)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r,
            jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 2, 5000), tests.sinv_l(tests.tr_k(r, 'bi'), 1, 3000)),
            jsonb_build_array(tests.sinv_p('credit', 13000)), jsonb_build_object('customer_id', tests.tr_k(r, 'cc'))));
  perform tests.sinv_post(r, 'user', v_id);
  return v_id;
end $$;

-- ------------------------------------------------------------------ 01 create, view, revoke; what anon can and cannot do
create or replace function tests.test_shr_01_create_view_revoke()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sh01@x.test'); c uuid := tests.tr_k(r, 'company');
  inv uuid; t text; t2 text; t3 text; v jsonb; e jsonb;
begin
  inv := tests.shr_invoice(r);
  t := tests.shr_create(r, 'user', 'sales_invoice', inv);
  return next ok(t ~ '^[A-Za-z0-9_-]{43}$', 'the token is 32 random bytes in base64url (43 characters)');
  t2 := tests.shr_create(r, 'user', 'sales_invoice', inv);
  return next is(t2, t, 'a document has one live link: creating it again returns the same token');

  v := tests.shr_view(t);
  return next is(v ->> 'type', 'sales_invoice', 'anon reads the document of the token');
  perform tests.as_postgres();
  return next is(v -> 'document' ->> 'number', (select number from public.sales_invoices where id = inv), '... its number');
  return next is(v -> 'document' ->> 'status', 'posted', '... its status');
  return next is((v -> 'document' ->> 'total')::numeric, 13000::numeric, '... its total');
  return next is((v -> 'document' ->> 'balance_due')::numeric, 13000::numeric, '... what is owed on it');
  return next is(jsonb_array_length(v -> 'lines'), 2, '... its two lines');
  return next is((v -> 'lines' -> 0 ->> 'qty')::numeric, 2::numeric, '... in line order, with the quantity');
  return next ok(v -> 'lines' -> 0 ->> 'item_name_ar' is not null, '... and the item name');
  return next is(v -> 'customer' ->> 'name', 'عميل آجل', '... the customer name');
  return next ok(v -> 'branch' ->> 'name_ar' is not null, '... the branch');
  return next ok(v -> 'company' ->> 'name' is not null, '... the company name');
  return next is(v -> 'payments' -> 0 ->> 'method', 'credit', '... the payments');
  return next ok(v::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', 'no internal id (no uuid at all) in the answer');
  return next ok(position('company_id' in v::text) = 0 and position('cost' in v::text) = 0, 'no company_id and no cost in the answer');

  -- what anon can do: execute public_document_view and nothing else of this task; the links table is out of reach
  return next ok(has_function_privilege('anon', 'public.public_document_view(text)', 'execute'), 'anon executes public_document_view');
  return next ok(not has_function_privilege('authenticated', 'public.public_document_view(text)', 'execute'), 'a session does not (anon only)');
  return next ok(not has_function_privilege('anon', 'public.share_link_create(uuid, text, uuid)', 'execute'), 'anon cannot create a link');
  return next ok(not has_function_privilege('anon', 'public.share_link_revoke(uuid, text, uuid)', 'execute'), 'anon cannot revoke a link');
  perform tests.as_anon();
  e := tests.inv_err('select count(*) from private.share_links');
  return next is(e ->> 'code', 'permission denied for table share_links', 'anon cannot select from share_links');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err('select count(*) from private.share_links');
  return next is(e ->> 'code', 'permission denied for table share_links', 'neither can a member: the token is read only through the RPCs');

  -- unknown, malformed, revoked
  return next is(tests.shr_verr(replace(t, substr(t, 1, 1), case when substr(t, 1, 1) = 'A' then 'B' else 'A' end)) ->> 'code', 'NOT_FOUND', 'an unknown token: NOT_FOUND');
  return next is(tests.shr_verr('short') ->> 'code', 'NOT_FOUND', 'a malformed token: NOT_FOUND');
  return next is(tests.shr_verr(null) ->> 'code', 'NOT_FOUND', 'no token: NOT_FOUND');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.share_link_revoke(c, 'sales_invoice', inv), '{"revoked":1}'::jsonb, 'revoke ends the live link');
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', 'a revoked token: NOT_FOUND');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.share_link_revoke(c, 'sales_invoice', inv), '{"revoked":0}'::jsonb, 'revoking again revokes nothing');
  t3 := tests.shr_create(r, 'user', 'sales_invoice', inv);
  return next ok(t3 <> t, 'after a revoke, a new link has a new token');
  return next is(tests.shr_view(t3) ->> 'type', 'sales_invoice', '... which works');

  -- expired
  perform tests.as_postgres();
  update private.share_links set expires_at = now() - interval '1 second' where token = t3;
  return next is(tests.shr_verr(t3) ->> 'code', 'NOT_FOUND', 'an expired token: NOT_FOUND');
  return next ok(tests.shr_create(r, 'user', 'sales_invoice', inv) not in (t, t3), 'an expired link is not live: a new token');

  -- a cancelled invoice still shows, as cancelled
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_invoice_cancel(c, inv, 'خطأ');
  v := tests.shr_view(tests.shr_create(r, 'user', 'sales_invoice', inv));
  return next is(v -> 'document' ->> 'status', 'cancelled', 'a cancelled invoice shows as cancelled');
end $$;

-- ------------------------------------------------------------------ 02 who may share what; the other document types
create or replace function tests.test_shr_02_scope_and_types()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sh02@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc');
  r2 jsonb := tests.sinv_new('sh02b@x.test');
  inv uuid; inv2 uuid; drf uuid; ret jsonb; rcp jsonb; t text; v jsonb; e jsonb;
begin
  inv := tests.shr_invoice(r);
  inv2 := tests.shr_invoice(r2);

  e := tests.shr_cerr(r, 'bm_u', 'sales_invoice', inv);
  return next is(e ->> 'code', 'NOT_FOUND', 'a member who cannot see the invoice (another branch) cannot share it');
  e := tests.shr_cerr(r, 'user', 'sales_invoice', inv2);
  return next is(e ->> 'code', 'NOT_FOUND', 'an invoice of another company: NOT_FOUND');
  e := tests.shr_cerr(r2, 'user', 'sales_invoice', inv);
  return next is(e ->> 'code', 'NOT_FOUND', '... from the other side too');

  drf := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 5000))));
  e := tests.shr_cerr(r, 'user', 'sales_invoice', drf);
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_id","code":"not_posted"}]'::jsonb, 'a draft has no number yet: it cannot be shared');
  e := tests.shr_cerr(r, 'user', 'payslip', inv);   -- was 'sales_quote' before Task 8 added quotes (qsh_01..07); another not-yet-shareable type now pins the same refusal
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_type","code":"invalid"}]'::jsonb, 'an unknown document type');
  e := tests.shr_cerr(r, 'user', 'sales_invoice', null);
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_id","code":"required"}]'::jsonb, 'no document');
  perform tests.as_postgres();
  perform tests.as_user(tests.create_user('nob.sh02@x.test'));
  e := tests.inv_err(format($q$select public.share_link_create(%L, 'sales_invoice', %L)$q$, c, inv));
  return next ok(e ->> 'code' in ('NOT_A_MEMBER', 'NOT_AUTHENTICATED'), 'not a member: refused');

  -- a return
  ret := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv), 1)), jsonb_build_array(tests.sinv_p('credit', 5000))));
  t := tests.shr_create(r, 'user', 'sales_return', (ret ->> 'id')::uuid);
  v := tests.shr_view(t);
  return next is(v ->> 'type', 'sales_return', 'a return can be shared');
  return next is(v -> 'document' ->> 'number', ret ->> 'number', '... its number');
  perform tests.as_postgres();
  return next is(v -> 'document' ->> 'original_number', (select number from public.sales_invoices where id = inv), '... the invoice it returns');
  return next is((v -> 'document' ->> 'total')::numeric, 5000::numeric, '... its total');
  return next is(jsonb_array_length(v -> 'lines'), 1, '... its line');
  return next ok(v::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '... no internal id');

  -- a customer receipt
  rcp := tests.srcp_post(r, 'user', tests.srcp_pl(r, cc, 6000));
  t := tests.shr_create(r, 'user', 'customer_receipt', (rcp ->> 'id')::uuid);
  v := tests.shr_view(t);
  return next is(v ->> 'type', 'customer_receipt', 'a customer receipt can be shared');
  return next is(v -> 'document' ->> 'number', rcp ->> 'number', '... its number');
  return next is((v -> 'document' ->> 'amount')::numeric, 6000::numeric, '... its amount');
  perform tests.as_postgres();
  return next is(v -> 'allocations' -> 0 ->> 'number', (select number from public.sales_invoices where id = inv), '... the invoice it settled');
  return next is((v -> 'allocations' -> 0 ->> 'amount')::numeric, 6000::numeric, '... and how much');
  return next ok(v::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '... no internal id');
  e := tests.shr_cerr(r, 'user', 'customer_receipt', inv);
  return next is(e ->> 'code', 'NOT_FOUND', 'an invoice id named as a receipt: NOT_FOUND');

  -- a token made offline by a POS device (registered at sync)
  t := 'Zz_-' || repeat('a', 39);
  perform tests.as_postgres();
  return next is(tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'sales_invoice', inv2, t, tests.tr_k(r, 'owner_m'))) ->> 'code',
                 'NOT_FOUND', 'a device token for a document of another company is refused');
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', '... and not registered');
  perform tests.as_postgres();
  perform private.register_share_token(c, 'sales_invoice', inv, t, tests.tr_k(r, 'owner_m'));
  return next is(tests.shr_view(t) -> 'document' ->> 'total', '13000.00', 'a device token works once registered');
  perform tests.as_postgres();
  perform private.register_share_token(c, 'sales_invoice', inv, t, tests.tr_k(r, 'owner_m'));
  return next is((select count(*)::int from private.share_links where token = t), 1, 'registering it again (a re-sent batch) changes nothing');
  return next is(tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'sales_return', (ret ->> 'id'), t, tests.tr_k(r, 'owner_m'))) ->> 'code',
                 'VALIDATION_FAILED', 'the same token for another document is refused');
  return next is(tests.inv_err(format('select private.register_share_token(%L, %L, %L, %L, %L)', c, 'sales_invoice', inv, 'bad token', tests.tr_k(r, 'owner_m'))) ->> 'code',
                 'VALIDATION_FAILED', 'a malformed device token is refused');
end $$;

-- ------------------------------------------------------------------ 03 120 views a minute per token
create or replace function tests.test_shr_03_rate_limit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sh03@x.test');
  inv uuid; t text; t2 text; i int; e jsonb;
begin
  inv := tests.shr_invoice(r);
  t := tests.shr_create(r, 'user', 'sales_invoice', inv);
  for i in 1 .. 120 loop
    perform tests.shr_view(t);
  end loop;
  e := tests.shr_verr(t);
  return next is(e ->> 'code', 'RATE_LIMITED', 'the 121st view of one token within a minute: RATE_LIMITED');
  return next ok((e -> 'detail' ->> 'retry_after')::int between 1 and 60, '... with retry_after');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.share_link_revoke(tests.tr_k(r, 'company'), 'sales_invoice', inv);
  t2 := tests.shr_create(r, 'user', 'sales_invoice', inv);
  return next is(tests.shr_view(t2) ->> 'type', 'sales_invoice', 'another token is counted apart');
end $$;

-- ------------------------------------------------------------------ 04 the public page shows what is STILL owed (fix wave 1, E1 I-5): open_amount, not the frozen balance_due
create or replace function tests.test_shr_04_open_amount()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sh04@x.test'); inv uuid; t text; v jsonb;
begin
  inv := tests.shr_invoice(r);
  t := tests.shr_create(r, 'user', 'sales_invoice', inv);
  v := tests.shr_view(t);
  return next is(((v -> 'document' ->> 'balance_due')::numeric, (v -> 'document' ->> 'open_amount')::numeric), (13000::numeric, 13000::numeric),
                 'a credit invoice nobody paid: open_amount = balance_due = 13,000');
  perform tests.srcp_post(r, 'user', tests.srcp_pl(r, tests.tr_k(r, 'cc'), 5000));
  v := tests.shr_view(t);
  return next is(((v -> 'document' ->> 'balance_due')::numeric, (v -> 'document' ->> 'open_amount')::numeric), (13000::numeric, 8000::numeric),
                 'after a receipt of 5,000: balance_due stays frozen at 13,000, open_amount = 8,000');
  perform tests.srcp_post(r, 'user', tests.srcp_pl(r, tests.tr_k(r, 'cc'), 8000));
  v := tests.shr_view(t);
  return next is((v -> 'document' ->> 'open_amount')::numeric, 0::numeric, 'fully settled: the page owes nothing (open_amount 0)');
end $$;
