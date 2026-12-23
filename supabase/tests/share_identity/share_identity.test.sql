-- T7-A3 (migration 20270122000002) and T7-A3b (migration 20270122000004): what the anonymous share page shows about the buyer (sbi_01-09).
-- The owner's rule (T7-A3b, their decision of 2026-12-20): the buyer's tax number and commercial registration appear on a sales invoice
-- link only, whenever they are set as the invoice was issued, whatever the customer's type (company or individual): {name, tax_number,
-- commercial_registration}, null = not set. A return, a quote and a customer receipt name the customer only; a purchase order link names
-- its supplier only. T8-4 (20270122000012, their decision of 2026-12-23): the invoice and the quote also show the customer's phone and address
-- as they are now, when written; no other document does. Helpers: seller_snapshot/helpers.test.sql (tests.ssn_*), party_snapshot/helpers.test.sql (tests.psn_*).

-- a posted invoice of one unit of A for a customer, paid by p_method (credit, or cash for the cash customer), its id
create or replace function tests.sbi_sell(r jsonb, p_cust uuid, p_method text default 'credit')
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 100)),
                                                    jsonb_build_array(tests.sinv_p(p_method, 100)), jsonb_build_object('customer_id', p_cust)));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return v_id;
end $$;

-- an individual customer who still has a tax number, a registration and a national ID (an individual trader), its id
create or replace function tests.sbi_person(r jsonb, p_name text)
returns uuid language plpgsql as $$
declare v uuid;
begin
  v := tests.psn_cust(r, p_name, jsonb_build_object('customer_type', 'individual', 'tax_number', '300-222', 'commercial_registration', 'CR-88',
                                                    'national_id', 'NID-888', 'phone', '0912000888', 'email', 'person@example.test'));
  perform tests.as_postgres();
  return v;
end $$;

-- an individual customer without a tax number, a registration or a national ID, its id (T7-A3b)
create or replace function tests.sbi_bare(r jsonb, p_name text)
returns uuid language plpgsql as $$
declare v uuid;
begin
  v := tests.psn_cust(r, p_name, jsonb_build_object('customer_type', 'individual', 'tax_number', null, 'commercial_registration', null,
                                                    'national_id', null));
  perform tests.as_postgres();
  return v;
end $$;

-- a customer's type changed on his row (as postgres: the document's snapshot is what is tested, not the customer form)
create or replace function tests.sbi_type(p_cust uuid, p_type text)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update public.customers set customer_type = p_type where id = p_cust;
end $$;

-- a customer receipt of 50 for a customer, posted by the owner, its id
create or replace function tests.sbi_receipt(r jsonb, p_cust uuid)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := (public.customer_receipt_post(tests.tr_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', p_cust,
          'cash_account_id', r ->> 'box', 'amount', 50, 'currency', 'SDG')) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v;
end $$;

-- the private values of the fixture's parties: none of them may ever be in an answer
create or replace function tests.sbi_private()
returns text[] language sql immutable as $$
  select array['national_id', 'NID-999', 'NID-888', '0912345678', '0912000888', 'buyer@x.test', 'person@example.test', 'أحمد', 'الخرطوم بحري',
               'bank_name', 'bank_account_no', 'iban', '11223344', 'contact_name', 'is_cash_customer', 'customer_type'] $$;

create or replace function tests.sbi_clean(v jsonb)
returns boolean language sql immutable as $$
  select not exists (select 1 from unnest(tests.sbi_private()) p where strpos(v::text, p) > 0) $$;

-- T8-4 (the owner's decision of 2026-12-23): a sales invoice and a quote show the customer's phone and address, in their two keys of
-- `customer` and nowhere else; everything else of sbi_clean stands
create or replace function tests.sbi_clean_contact(v jsonb)
returns boolean language sql immutable as $$ select tests.sbi_clean(v #- '{customer,phone}' #- '{customer,address}') $$;

-- ------------------------------------------------------------------ sbi_01 a company's sales invoice
create or replace function tests.test_sbi_01_company_invoice()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('sbi01@x.test'); v_cust uuid := tests.psn_cust(r, 'شركة النيل'); v_inv uuid; v jsonb;
begin
  v_inv := tests.sbi_sell(r, v_cust);
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_inv));
  return next ok(v -> 'customer' ?& array['tax_number', 'commercial_registration'], 'sbi_01: a company''s invoice names its tax number and registration');
  return next is(v -> 'customer', jsonb_build_object('name', 'شركة النيل', 'tax_number', '300-111', 'commercial_registration', 'CR-77',
                                                      'phone', '0912345678', 'address', 'الخرطوم بحري'),
                 'sbi_01: ... exactly its name, tax number and registration as issued, its phone and address (T8-4)');
  return next ok(tests.sbi_clean_contact(v), 'sbi_01: ... and nothing private of the customer (no national ID, e-mail or contact; the phone and address nowhere else)');
end $$;

-- ------------------------------------------------------------------ sbi_02 an individual's sales invoice (T7-A3b: his numbers when set)
create or replace function tests.test_sbi_02_individual_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('sbi02@x.test'); v_cust uuid := tests.sbi_person(r, 'علي التاجر'); v_bare uuid := tests.sbi_bare(r, 'سعاد');
  v_inv uuid; v_binv uuid; v jsonb;
begin
  v_inv := tests.sbi_sell(r, v_cust);
  v_binv := tests.sbi_sell(r, v_bare);
  return next is(tests.psn_snap('sales_invoices', v_inv) ->> 'tax_number', '300-222', 'sbi_02: the individual''s invoice snapshot holds his tax number');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_inv));
  return next is(v -> 'customer', jsonb_build_object('name', 'علي التاجر', 'tax_number', '300-222', 'commercial_registration', 'CR-88',
                                                      'phone', '0912000888', 'address', 'الخرطوم بحري'),
                 'sbi_02: an individual''s invoice with numbers names his tax number and registration (T7-A3b), his phone and address (T8-4)');
  return next ok(tests.sbi_clean_contact(v), 'sbi_02: ... and nothing private (no national ID, e-mail, contact, type; the phone and address nowhere else)');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_binv));
  return next is(v -> 'customer', jsonb_build_object('name', 'سعاد', 'tax_number', null, 'commercial_registration', null,
                                                      'phone', '0912345678', 'address', 'الخرطوم بحري'),
                 'sbi_02: an individual''s invoice without numbers: the same three keys, both null (the views print no label), and his contact');
  return next ok(tests.sbi_clean_contact(v), 'sbi_02: ... nor anything private');
end $$;

-- ------------------------------------------------------------------ sbi_03 a quote, a return and a receipt of a company
create or replace function tests.test_sbi_03_other_sales_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('sbi03@x.test'); v_cust uuid := tests.psn_cust(r, 'شركة النيل'); v_inv uuid; v_ret uuid; v_q uuid; v_qd uuid;
  v_rcp uuid; v jsonb; n jsonb := jsonb_build_object('name', 'شركة النيل');
  nq jsonb := n || jsonb_build_object('phone', '0912345678', 'address', 'الخرطوم بحري');   -- T8-4: a quote's
begin
  v_inv := tests.sbi_sell(r, v_cust);
  v_ret := tests.ssn_return(r, v_inv);
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)),
           jsonb_build_object('customer_id', v_cust, 'status', 'sent'))) ->> 'id')::uuid;
  v_qd := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)),
           jsonb_build_object('customer_id', v_cust))) ->> 'id')::uuid;
  v_rcp := tests.sbi_receipt(r, v_cust);
  return next is(tests.psn_snap('sales_returns', v_ret) ->> 'customer_type', 'company', 'sbi_03: the return was issued to a company');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_return', v_ret));
  return next is(v -> 'customer', n, 'sbi_03: a company''s return: {name} exactly');
  return next ok(tests.sbi_clean(v) and strpos(v::text, '300-111') = 0, 'sbi_03: ... no tax number, nothing private');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_quote', v_q));
  return next is(v -> 'customer', nq, 'sbi_03: a company''s sent quote: {name, phone, address} exactly (T8-4)');
  return next ok(tests.sbi_clean_contact(v) and strpos(v::text, '300-111') = 0, 'sbi_03: ... no tax number, nothing private');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_quote', v_qd));
  return next is(v -> 'customer', nq, 'sbi_03: a company''s draft quote (live row): {name, phone, address} exactly (T8-4)');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'customer_receipt', v_rcp));
  return next is(v -> 'customer', n, 'sbi_03: a company''s receipt: {name} exactly');
  return next ok(tests.sbi_clean(v) and strpos(v::text, '300-111') = 0, 'sbi_03: ... no tax number, nothing private');
end $$;

-- ------------------------------------------------------------------ sbi_04 a purchase order
create or replace function tests.test_sbi_04_purchase_order()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('sbi04@x.test'); s1 uuid := tests.tr_k(r, 's1'); p jsonb; pd jsonb; v jsonb;
begin
  perform tests.psn_sup_set(r, s1, '{"tax_number":"300-444","commercial_registration":"CR-S1","contact_name":"محمد","email":"s1@example.test",
                                     "phone":"0911111111","address":"أم درمان","bank_name":"بنك الخرطوم","bank_account_no":"11223344"}');
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)), '{"status":"sent"}');
  pd := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)));
  return next is(tests.psn_snap('purchase_orders', (p ->> 'id')::uuid) ->> 'tax_number', '300-444', 'sbi_04: the sent order''s snapshot holds the supplier''s tax number');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'purchase_order', (p ->> 'id')::uuid));
  return next is(v -> 'supplier', jsonb_build_object('name', 'مورد الخرطوم'), 'sbi_04: a sent order names its supplier only: {name} exactly');
  return next ok(strpos(v::text, '300-444') = 0 and strpos(v::text, 'CR-S1') = 0 and strpos(v::text, '0911111111') = 0
                 and strpos(v::text, 's1@example.test') = 0 and strpos(v::text, 'أم درمان') = 0 and tests.sbi_clean(v),
                 'sbi_04: ... no tax number, registration, phone, e-mail, address or bank data');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'purchase_order', (pd ->> 'id')::uuid));
  return next is(v -> 'supplier', jsonb_build_object('name', 'مورد الخرطوم'), 'sbi_04: a draft order (live row): {name} exactly');
end $$;

-- ------------------------------------------------------------------ sbi_05 the numbers as the invoice was issued (T7-A3b: the type decides nothing)
create or replace function tests.test_sbi_05_numbers_as_issued()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('sbi05@x.test'); v_co uuid := tests.psn_cust(r, 'شركة النيل'); v_p uuid := tests.sbi_person(r, 'علي التاجر');
  v_b uuid := tests.sbi_bare(r, 'سعاد'); v_inv1 uuid; v_inv2 uuid; v_inv3 uuid; t1 text; t2 text; t3 text; s2 jsonb;
  co jsonb := jsonb_build_object('name', 'شركة النيل', 'tax_number', '300-111', 'commercial_registration', 'CR-77', 'phone', '0912345678', 'address', 'الخرطوم بحري');   -- T8-4: + phone, address
  pe jsonb := jsonb_build_object('name', 'علي التاجر', 'tax_number', '300-222', 'commercial_registration', 'CR-88', 'phone', '0912000888', 'address', 'الخرطوم بحري');
  bn jsonb := jsonb_build_object('name', 'سعاد', 'tax_number', null, 'commercial_registration', null, 'phone', '0912345678', 'address', 'الخرطوم بحري');
begin
  v_inv1 := tests.sbi_sell(r, v_co);
  v_inv2 := tests.sbi_sell(r, v_p);
  v_inv3 := tests.sbi_sell(r, v_b);
  t1 := tests.ssn_share(r, 'user', 'sales_invoice', v_inv1);
  t2 := tests.ssn_share(r, 'user', 'sales_invoice', v_inv2);
  t3 := tests.ssn_share(r, 'user', 'sales_invoice', v_inv3);
  s2 := tests.psn_snap('sales_invoices', v_inv2);
  -- the type changed after the invoice: nothing changes on the page
  perform tests.sbi_type(v_co, 'individual');
  perform tests.sbi_type(v_p, 'company');
  return next is(tests.ssn_view(t1) -> 'customer', co, 'sbi_05: issued to a company, the customer an individual today: the numbers as issued');
  return next is(tests.ssn_view(t2) -> 'customer', pe, 'sbi_05: issued to an individual with numbers, a company today: the numbers as issued');
  -- the numbers changed after the invoice: the snapshot wins over the live row
  perform tests.psn_cust_set(r, v_p, '{"tax_number":null,"commercial_registration":null}');
  perform tests.psn_cust_set(r, v_b, '{"tax_number":"300-333","commercial_registration":"CR-99"}');
  perform tests.as_postgres();
  return next is((select jsonb_build_object('p', p.tax_number, 'b', b.tax_number) from public.customers p, public.customers b where p.id = v_p and b.id = v_b),
                 jsonb_build_object('p', null, 'b', '300-333'), 'sbi_05: (the live rows: the individual''s numbers cleared, the other''s added)');
  return next is(tests.ssn_view(t2) -> 'customer', pe, 'sbi_05: an individual''s numbers cleared after the invoice: still shown as issued');
  return next is(tests.ssn_view(t3) -> 'customer', bn, 'sbi_05: numbers added after an invoice issued without them: not shown (null as issued)');
  -- a snapshot whose type is missing or not 'company' changes nothing either (the type is no longer read)
  perform tests.as_postgres();
  alter table public.sales_invoices disable trigger party_snapshot, disable trigger sales_invoices_guard;
  update public.sales_invoices set party_snapshot = s2 - 'customer_type' where id = v_inv2;
  alter table public.sales_invoices enable trigger party_snapshot, enable trigger sales_invoices_guard;
  return next is(tests.ssn_view(t2) -> 'customer', pe, 'sbi_05: a snapshot without a type: its numbers all the same');
  -- an invoice without a snapshot (before M7, not reached by its backfill): the customer's row today, whatever his type
  alter table public.sales_invoices disable trigger party_snapshot, disable trigger sales_invoices_guard;
  update public.sales_invoices set party_snapshot = null where id in (v_inv1, v_inv2, v_inv3);
  alter table public.sales_invoices enable trigger party_snapshot, enable trigger sales_invoices_guard;
  return next is(tests.ssn_view(t1) -> 'customer', co, 'sbi_05: no snapshot, an individual today with numbers: his live numbers');
  return next is(tests.ssn_view(t2) -> 'customer', jsonb_build_object('name', 'علي التاجر', 'tax_number', null, 'commercial_registration', null,
                                                                       'phone', '0912000888', 'address', 'الخرطوم بحري'),
                 'sbi_05: no snapshot, numbers cleared today: nulls');
  return next is(tests.ssn_view(t3) -> 'customer', jsonb_build_object('name', 'سعاد', 'tax_number', '300-333', 'commercial_registration', 'CR-99',
                                                                       'phone', '0912345678', 'address', 'الخرطوم بحري'),
                 'sbi_05: no snapshot, an individual today with numbers added: his live numbers');
end $$;

-- ------------------------------------------------------------------ sbi_06 the cash customer; never a national ID
create or replace function tests.test_sbi_06_cash_customer()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('sbi06@x.test'); v_inv uuid; v jsonb; v_name text;
begin
  select name into v_name from public.customers where id = (r ->> 'cash_cust')::uuid;
  v_inv := tests.sbi_sell(r, (r ->> 'cash_cust')::uuid, 'cash');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_inv));
  return next is(v -> 'customer', jsonb_build_object('name', v_name, 'tax_number', null, 'commercial_registration', null),
                 'sbi_06: the cash customer''s invoice: his name, both numbers null (he holds none: customers_cash_identity_check)');
  return next ok(not (v::text ~ 'national_id'), 'sbi_06: ... no national_id in the answer');
end $$;

-- ------------------------------------------------------------------ sbi_07 the exact keys of every shared type
create or replace function tests.test_sbi_07_exact_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('sbi07@x.test'); v_co uuid := tests.psn_cust(r, 'شركة النيل'); v_p uuid := tests.sbi_person(r, 'علي التاجر');
  v_inv uuid; v_pinv uuid; v_ret uuid; v_q uuid; v_rcp uuid; p jsonb; v jsonb; v_all jsonb := '[]';
  k10 text := 'address,city,commercial_registration,country,email,legal_name,name,name_en,phone,tax_number';
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_inv := tests.sbi_sell(r, v_co);
  v_pinv := tests.sbi_sell(r, v_p);
  v_ret := tests.ssn_return(r, v_inv);
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)),
           jsonb_build_object('customer_id', v_co, 'status', 'sent'))) ->> 'id')::uuid;
  v_rcp := tests.sbi_receipt(r, v_co);
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)), '{"status":"sent"}');

  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_inv)); v_all := v_all || (v #- '{customer,phone}' #- '{customer,address}');   -- T8-4: their own two keys apart
  return next is(tests.ssn_keys(v), 'branch,company,customer,document,lines,payments,type', 'sbi_07: invoice: the top-level keys');
  return next is(tests.ssn_keys(v -> 'customer'), 'address,commercial_registration,name,phone,tax_number', 'sbi_07: invoice to a company: customer keys');
  return next is(tests.ssn_keys(v -> 'company'), k10, 'sbi_07: ... company: the ten keys');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_pinv)); v_all := v_all || (v #- '{customer,phone}' #- '{customer,address}');   -- T8-4: their own two keys apart
  return next is(tests.ssn_keys(v -> 'customer'), 'address,commercial_registration,name,phone,tax_number', 'sbi_07: invoice to an individual: customer keys (T7-A3b)');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_return', v_ret)); v_all := v_all || v;
  return next is(tests.ssn_keys(v), 'branch,company,customer,document,lines,payments,type', 'sbi_07: return: the top-level keys');
  return next is(tests.ssn_keys(v -> 'customer'), 'name', 'sbi_07: return: customer keys');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_quote', v_q)); v_all := v_all || (v #- '{customer,phone}' #- '{customer,address}');   -- T8-4: their own two keys apart
  return next is(tests.ssn_keys(v), 'branch,company,customer,document,lines,type', 'sbi_07: quote: the top-level keys');
  return next is(tests.ssn_keys(v -> 'customer'), 'address,name,phone', 'sbi_07: quote: customer keys (T8-4)');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'customer_receipt', v_rcp)); v_all := v_all || v;
  return next is(tests.ssn_keys(v), 'allocations,branch,company,customer,debit_allocations,document,lines,on_account,type', 'sbi_07: receipt: the top-level keys');
  return next is(tests.ssn_keys(v -> 'customer'), 'name', 'sbi_07: receipt: customer keys');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'purchase_order', (p ->> 'id')::uuid)); v_all := v_all || v;
  return next is(tests.ssn_keys(v), 'branch,company,document,lines,supplier,type', 'sbi_07: order: the top-level keys (no customer)');
  return next is(tests.ssn_keys(v -> 'supplier'), 'name', 'sbi_07: order: supplier keys');
  return next is(tests.ssn_keys(v -> 'company'), k10, 'sbi_07: ... company: the ten keys');
  return next is(tests.ssn_keys(v -> 'branch'), 'address,name_ar,name_en,phone', 'sbi_07: the branch keys are unchanged');
  return next ok(tests.sbi_clean(v_all) and v_all::text !~ 'national_id', 'sbi_07: no answer of the six holds anything private of a party');
end $$;

-- ------------------------------------------------------------------ sbi_08 named keys: a key planted in a stored snapshot never reaches the page
create or replace function tests.test_sbi_08_planted_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('sbi08@x.test'); c uuid := tests.tr_k(r, 'company'); v_co uuid := tests.psn_cust(r, 'شركة النيل'); v_inv uuid; t text;
  p jsonb; tp text; v jsonb; s jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_inv := tests.sbi_sell(r, v_co);
  t := tests.ssn_share(r, 'user', 'sales_invoice', v_inv);
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)), '{"status":"sent"}');
  tp := tests.ssn_share(r, 'user', 'purchase_order', (p ->> 'id')::uuid);
  s := tests.ssn_snap('sales_invoices', v_inv);
  v := tests.ssn_view(t);
  return next is(v -> 'company', s - 'v', 'sbi_08: today''s data: company is the stored seller snapshot without its version (unchanged answer)');
  -- a future writer adds keys to the stored snapshots (the triggers off, as a backfill would)
  perform tests.as_postgres();
  alter table public.sales_invoices disable trigger party_snapshot_seller, disable trigger party_snapshot, disable trigger sales_invoices_guard;
  update public.sales_invoices set seller_snapshot = seller_snapshot || '{"bank_iban":"SD00PLANTED","owner_note":"planted-seller"}',
                                   party_snapshot = party_snapshot || '{"secret_note":"planted-buyer"}'
   where id = v_inv;
  alter table public.sales_invoices enable trigger party_snapshot_seller, enable trigger party_snapshot, enable trigger sales_invoices_guard;
  alter table public.purchase_orders disable trigger party_snapshot_seller, disable trigger party_snapshot;
  update public.purchase_orders set seller_snapshot = seller_snapshot || '{"owner_note":"planted-seller"}',
                                    party_snapshot = party_snapshot || '{"secret_note":"planted-supplier"}'
   where id = (p ->> 'id')::uuid;
  alter table public.purchase_orders enable trigger party_snapshot_seller, enable trigger party_snapshot;
  v := tests.ssn_view(t);
  return next is(v -> 'company', s - 'v', 'sbi_08: a key planted in the stored seller snapshot is not returned (company unchanged)');
  return next is(tests.ssn_keys(v -> 'customer'), 'address,commercial_registration,name,phone,tax_number', 'sbi_08: ... nor one planted in the buyer''s snapshot');
  return next ok(strpos(v::text, 'planted') = 0, 'sbi_08: ... no planted value anywhere in the invoice answer');
  v := tests.ssn_view(tp);
  return next ok(strpos(v::text, 'planted') = 0 and tests.ssn_keys(v -> 'supplier') = 'name', 'sbi_08: ... nor in the order answer');
end $$;

-- ------------------------------------------------------------------ sbi_09 T7-A3b: an individual with numbers on the other documents
create or replace function tests.test_sbi_09_individual_other_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('sbi09@x.test'); v_p uuid := tests.sbi_person(r, 'علي التاجر'); v_inv uuid; v_ret uuid; v_q uuid; v_rcp uuid; v jsonb;
  n jsonb := jsonb_build_object('name', 'علي التاجر');
begin
  v_inv := tests.sbi_sell(r, v_p);
  v_ret := tests.ssn_return(r, v_inv);
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)),
           jsonb_build_object('customer_id', v_p, 'status', 'sent'))) ->> 'id')::uuid;
  v_rcp := tests.sbi_receipt(r, v_p);
  return next is(tests.psn_snap('sales_returns', v_ret) ->> 'tax_number', '300-222', 'sbi_09: the return''s snapshot holds his tax number');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_return', v_ret));
  return next is(v -> 'customer', n, 'sbi_09: an individual''s return: {name} exactly');
  return next ok(tests.sbi_clean(v) and strpos(v::text, '300-222') = 0 and strpos(v::text, 'CR-88') = 0, 'sbi_09: ... no number, nothing private');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_quote', v_q));
  return next is(v -> 'customer', n || jsonb_build_object('phone', '0912000888', 'address', 'الخرطوم بحري'), 'sbi_09: an individual''s sent quote: {name, phone, address} exactly (T8-4)');
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'customer_receipt', v_rcp));
  return next is(v -> 'customer', n, 'sbi_09: an individual''s receipt: {name} exactly');
  return next ok(tests.sbi_clean(v) and strpos(v::text, '300-222') = 0, 'sbi_09: ... no number, nothing private');
end $$;
