-- M7 (migration 20270121000007): the party snapshot, sales documents and the public share page (psn_01-04, psn_12). Helpers: party_snapshot/helpers.test.sql (tests.psn_*).

-- ------------------------------------------------------------------ psn_01 the columns, the check, the privileges, the triggers
create or replace function tests.test_psn_01_columns()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('psn01@x.test'); c uuid := tests.tr_k(r, 'company'); v_t text; v_n int;
begin
  perform tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)), jsonb_build_object('customer_id', r ->> 'cc')));
  perform tests.as_postgres();
  foreach v_t in array array['sales_invoices', 'sales_returns', 'sales_quotes', 'purchase_invoices', 'purchase_returns', 'purchase_orders', 'vouchers'] loop
    return next col_type_is('public', v_t, 'party_snapshot', 'jsonb', v_t || '.party_snapshot is jsonb');
    return next col_is_null('public', v_t, 'party_snapshot', '... and nullable (a draft holds none)');
    return next col_hasnt_default('public', v_t, 'party_snapshot', '... with no default');
    return next is((select count(*)::int from pg_trigger where tgrelid = ('public.' || v_t)::regclass and tgname = 'party_snapshot' and not tgisinternal
                      and tgfoid = 'private.party_snapshot_stamp()'::regprocedure), 1, '... written by the trigger party_snapshot');
    return next is((select count(*)::int from pg_constraint where conrelid = ('public.' || v_t)::regclass and conname = v_t || '_party_snapshot_check'), 1,
                   '... and checked by ' || v_t || '_party_snapshot_check');
    return next ok(not has_table_privilege('authenticated', 'public.' || v_t, 'insert') and not has_table_privilege('authenticated', 'public.' || v_t, 'update'),
                   '... no write grant for authenticated (unchanged)');
  end loop;
  -- the check (the last word for any writer, the trigger off): an object, never a national ID or a bank key
  return next ok(pg_get_constraintdef((select oid from pg_constraint where conname = 'sales_invoices_party_snapshot_check')) ~ 'national_id'
                 and pg_get_constraintdef((select oid from pg_constraint where conname = 'sales_invoices_party_snapshot_check')) ~ 'iban',
                 'the check names national_id and the bank keys');
  alter table public.sales_quotes disable trigger party_snapshot;
  foreach v_t in array array['national_id', 'bank_name', 'bank_account_no', 'iban'] loop
    return next throws_ok(format($q$update public.sales_quotes set party_snapshot = jsonb_build_object('name', 'x', %L, '1') where company_id = %L$q$, v_t, c),
                          '23514', null, 'a snapshot with the key ' || v_t || ' is refused by the check');
  end loop;
  return next throws_ok(format($q$update public.sales_quotes set party_snapshot = '["x"]' where company_id = %L$q$, c), '23514', null, 'a snapshot that is not an object is refused');
  return next lives_ok(format($q$update public.sales_quotes set party_snapshot = '{"name":"x"}' where company_id = %L$q$, c), '... an object without them passes the check');
  alter table public.sales_quotes enable trigger party_snapshot;
  -- the builders and the trigger function: nobody but the definer functions executes them
  foreach v_t in array array['private.customer_party_snapshot(public.customers)', 'private.supplier_party_snapshot(public.suppliers)', 'private.party_snapshot_stamp()'] loop
    return next ok(not has_function_privilege('authenticated', v_t, 'execute') and not has_function_privilege('anon', v_t, 'execute'),
                   v_t || ' is executable by neither anon nor authenticated');
  end loop;
  select count(*)::int into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname ~ 'party_snapshot';
  return next is(v_n, 0, 'no new public function (nothing to add to the RPC signatures)');
end $$;

-- ------------------------------------------------------------------ psn_02 a sales invoice
create or replace function tests.test_psn_02_sales_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('psn02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  v_cust uuid := tests.psn_cust(r, 'شركة النيل'); v_id uuid; v_id2 uuid; s jsonb; e jsonb;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100)), jsonb_build_array(tests.sinv_p('credit', 100)),
                                                   jsonb_build_object('customer_id', v_cust)));
  return next is(tests.psn_snap('sales_invoices', v_id), null, 'a draft invoice holds no snapshot');
  -- a writer that sets one on a draft: dropped (only the server builds it, when the document is issued)
  return next is(tests.psn_set('sales_invoices', v_id, '{"name":"مزور"}'), null, 'a draft accepts the update ...');
  return next is(tests.psn_snap('sales_invoices', v_id), null, '... but keeps no value (a draft holds none)');
  perform tests.sinv_post(r, 'user', v_id);
  s := tests.psn_snap('sales_invoices', v_id);
  return next is(tests.psn_keys(s), 'address,code,commercial_registration,contact_name,customer_type,email,is_cash_customer,kind,name,phone,tax_number,v',
                 'the post writes the documented shape (v1)');
  return next is(s, jsonb_build_object('v', 1, 'kind', 'customer', 'code', (select code from public.customers where id = v_cust), 'name', 'شركة النيل',
                                       'customer_type', 'company', 'tax_number', '300-111', 'commercial_registration', 'CR-77', 'contact_name', 'أحمد',
                                       'phone', '0912345678', 'email', 'buyer@x.test', 'address', 'الخرطوم بحري', 'is_cash_customer', false),
                 '... with the customer as he is at the post');
  return next ok(s::text !~ 'NID-999' and not s ? 'national_id', '... never the national ID');
  -- the customer changes later: the document keeps what it was issued with
  perform tests.psn_cust_set(r, v_cust, jsonb_build_object('name', 'شركة النيل الجديدة', 'tax_number', '999-000', 'commercial_registration', null));
  return next is(tests.psn_snap('sales_invoices', v_id) ->> 'name', 'شركة النيل', 'a later rename of the customer leaves the invoice''s name');
  return next is(tests.psn_snap('sales_invoices', v_id) ->> 'tax_number', '300-111', '... and its tax number');
  return next is(tests.psn_snap('sales_invoices', v_id) ->> 'commercial_registration', 'CR-77', '... and its registration');
  -- no writer changes it, even the owner of the tables
  e := tests.psn_set('sales_invoices', v_id, s || '{"name":"آخر"}');
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a change of a posted invoice''s snapshot is refused');
  return next is(e -> 'detail' ->> 'reason', 'party_snapshot_immutable', '... reason party_snapshot_immutable');
  return next is(tests.psn_set('sales_invoices', v_id, null) ->> 'code', 'DOCUMENT_NOT_DRAFT', '... clearing it too');
  -- the cancel keeps it
  perform tests.sinv_cancel(r, 'user', v_id);
  return next is(tests.psn_snap('sales_invoices', v_id), s, 'the cancel keeps the snapshot');
  return next is(tests.psn_set('sales_invoices', v_id, '{}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a cancelled invoice''s snapshot never changes');
  -- a new invoice of the renamed customer carries the new data; the cash customer's sale carries the cash customer
  v_id2 := tests.psn_sell(r, v_cust);
  return next is(tests.psn_snap('sales_invoices', v_id2) ->> 'name', 'شركة النيل الجديدة', 'a later invoice carries the customer as he is then');
  return next is(tests.psn_snap('sales_invoices', v_id2) -> 'commercial_registration', 'null'::jsonb, '... a cleared field is null');
  v_id2 := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 50))) ->> 'id')::uuid;
  return next is(tests.psn_snap('sales_invoices', v_id2) ->> 'is_cash_customer', 'true', 'a cash sale carries the cash customer');
end $$;

-- ------------------------------------------------------------------ psn_03 a sales return
create or replace function tests.test_psn_03_sales_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('psn03@x.test'); v_cust uuid := tests.psn_cust(r, 'عميل المرتجع'); v_inv uuid; x jsonb;
begin
  v_inv := tests.psn_sell(r, v_cust);
  perform tests.psn_cust_set(r, v_cust, '{"name":"عميل المرتجع بعد التغيير","tax_number":"555"}');
  x := tests.sret_go(r, v_inv, jsonb_build_array(tests.sret_l(tests.sret_lid(v_inv), 1)));
  return next is(tests.psn_snap('sales_returns', (x ->> 'id')::uuid) ->> 'name', 'عميل المرتجع بعد التغيير', 'a return carries its customer as he is at the return');
  return next is(tests.psn_snap('sales_returns', (x ->> 'id')::uuid) ->> 'tax_number', '555', '... with his tax number then');
  return next is(tests.psn_snap('sales_invoices', v_inv) ->> 'name', 'عميل المرتجع', '... the invoice keeps the name it was issued with');
  return next is(tests.psn_set('sales_returns', (x ->> 'id')::uuid, '{}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a return''s snapshot never changes');
end $$;

-- ------------------------------------------------------------------ psn_04 a quote
create or replace function tests.test_psn_04_quote()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('psn04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  v_c1 uuid := tests.psn_cust(r, 'عميل العرض'); v_c2 uuid := tests.psn_cust(r, 'عميل آخر', '{"tax_number":"222"}');
  q jsonb; v_q uuid; v_l jsonb := jsonb_build_array(tests.sinv_l(a, 2, 25)); s jsonb; v_inv uuid;
begin
  q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('customer_id', v_c1)));
  v_q := (q ->> 'id')::uuid;
  return next is(tests.psn_snap('sales_quotes', v_q), null, 'a draft quote holds no snapshot (live data are shown)');
  perform tests.psn_cust_set(r, v_c1, '{"name":"عميل العرض المعدل"}');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'sent'));
  s := tests.psn_snap('sales_quotes', v_q);
  return next is(s ->> 'name', 'عميل العرض المعدل', 'a quote that leaves draft (sent) carries its customer as he is then');
  perform tests.psn_cust_set(r, v_c1, '{"name":"اسم ثالث"}');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'valid_until', (current_date + 30)::text, 'notes', 'ملاحظة'));
  return next is(tests.psn_snap('sales_quotes', v_q), s, 'a header-only save of a sent quote keeps the snapshot');
  perform tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('id', v_q, 'customer_id', v_c2)));
  return next is(tests.psn_snap('sales_quotes', v_q) ->> 'name', 'عميل آخر', 'a sent quote given another customer carries the new customer');
  return next is(tests.psn_snap('sales_quotes', v_q) ->> 'tax_number', '222', '... with his data');
  return next is(tests.psn_set('sales_quotes', v_q, '{"name":"x"}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'no writer sets a sent quote''s snapshot');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'accepted'));
  return next is(tests.psn_snap('sales_quotes', v_q) ->> 'name', 'عميل آخر', 'accepted: kept');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'draft'));
  return next is(tests.psn_snap('sales_quotes', v_q), null, 'back to draft: cleared (a draft shows live data)');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'sent'));
  s := tests.psn_snap('sales_quotes', v_q);
  return next is(s ->> 'name', 'عميل آخر', 'sent again: written again');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inv := public.sales_quote_to_invoice(c, v_q);
  return next is(tests.psn_snap('sales_quotes', v_q), s, 'the conversion keeps it');
  return next is(tests.psn_snap('sales_invoices', v_inv), null, '... the invoice made from it is a draft: none until its post');
  return next is(tests.psn_set('sales_quotes', v_q, '{}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a converted quote''s snapshot never changes');
  -- a quote created as sent carries one at once
  q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('customer_id', v_c2, 'status', 'sent')));
  return next is(tests.psn_snap('sales_quotes', (q ->> 'id')::uuid) ->> 'name', 'عميل آخر', 'a quote created as sent carries its customer');
end $$;

-- ------------------------------------------------------------------ psn_12 public_document_view
create or replace function tests.test_psn_12_public_view()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('psn12@x.test'); c uuid := tests.tr_k(r, 'company'); v_cust uuid := tests.psn_cust(r, 'عميل الرابط'); v_inv uuid; t text; v jsonb;
  q jsonb; p jsonb;
begin
  v_inv := tests.psn_sell(r, v_cust);
  t := tests.shr_create(r, 'user', 'sales_invoice', v_inv);
  perform tests.psn_cust_set(r, v_cust, '{"name":"عميل الرابط الجديد","tax_number":"000","commercial_registration":null}');
  v := tests.shr_view(t);
  return next is(v -> 'customer', jsonb_build_object('name', 'عميل الرابط', 'tax_number', '300-111', 'commercial_registration', 'CR-77',
                                                      'phone', '0912345678', 'address', 'الخرطوم بحري'),
                 'the shared invoice names its customer as it was issued: name, tax number, registration; and his phone and address now (T8-4)');
  return next ok(v::text !~ 'NID-999' and v::text !~ 'national_id', '... never a national ID');
  return next ok((v #- '{customer,phone}')::text !~ '0912345678' and v::text !~ 'buyer@x.test', '... nor his e-mail, nor his phone anywhere but its own key');
  -- a document without a snapshot (a draft quote): the customer as he is now
  q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)), jsonb_build_object('customer_id', v_cust)));
  v := tests.shr_view(tests.shr_create(r, 'user', 'sales_quote', (q ->> 'id')::uuid));
  -- T7-A3 (20270122000002): a quote names its customer only (the tax number and registration are on a sales invoice alone: T7-A3b,
  -- 20270122000004, whatever the customer's type)
  return next is(v -> 'customer', jsonb_build_object('name', 'عميل الرابط الجديد', 'phone', '0912345678', 'address', 'الخرطوم بحري'),
                 'a draft quote (no snapshot) names the customer as he is now (his name: T7-A3; his phone and address: T8-4)');
  -- a posted document of before M7 (no snapshot): live data
  perform tests.as_postgres();
  alter table public.sales_invoices disable trigger party_snapshot, disable trigger sales_invoices_guard;
  update public.sales_invoices set party_snapshot = null where id = v_inv;
  alter table public.sales_invoices enable trigger party_snapshot, enable trigger sales_invoices_guard;
  return next is(tests.shr_view(t) -> 'customer' ->> 'name', 'عميل الرابط الجديد', 'an invoice without a snapshot names the customer as he is now');
  -- a purchase order: its supplier
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)), '{"status":"sent"}');
  t := tests.shr_create(r, 'user', 'purchase_order', (p ->> 'id')::uuid);
  perform tests.psn_sup_set(r, tests.tr_k(r, 's1'), '{"name":"مورد جديد","tax_number":"321","bank_name":"بنك","bank_account_no":"11223344"}');
  v := tests.shr_view(t);
  -- T7-A3 (20270122000002): an order names its supplier only (controller's ruling A3)
  return next is(v -> 'supplier', jsonb_build_object('name', 'مورد الخرطوم'),
                 'the shared order names its supplier as it was sent (his name only: T7-A3)');
  return next ok(not v ? 'customer' and v::text !~ '11223344', '... no customer key, no bank data');
end $$;
