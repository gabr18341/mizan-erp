-- M7 (migration 20270121000007): the party snapshot, purchase documents, the backfill and read access (psn_06-08, psn_10, psn_11, psn_14). Helpers: party_snapshot/helpers.test.sql (tests.psn_*).

-- ------------------------------------------------------------------ psn_06 a purchase invoice
create or replace function tests.test_psn_06_purchase_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('psn06@x.test'); c uuid := tests.tr_k(r, 'company'); s1 uuid := tests.tr_k(r, 's1'); v_id uuid; s jsonb;
begin
  perform tests.psn_sup_set(r, s1, '{"tax_number":"٣٠٠-٤٤٤","commercial_registration":"CR-S1","contact_name":"محمد","email":"s1@x.test","phone":"0911111111",
                                     "address":"أم درمان","bank_name":"بنك الخرطوم","bank_account_no":"123456789"}');
  v_id := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 5, 10))));
  return next is(tests.psn_snap('purchase_invoices', v_id), null, 'a draft purchase invoice holds no snapshot');
  perform tests.pin_post(r, 'user', v_id);
  s := tests.psn_snap('purchase_invoices', v_id);
  return next is(tests.psn_keys(s), 'address,code,commercial_registration,contact_name,email,kind,name,phone,tax_number,v', 'the post writes the supplier shape (v1)');
  return next is(s ->> 'kind', 'supplier', '... kind supplier');
  return next is(s ->> 'name', 'مورد الخرطوم', '... his name');
  return next is(s ->> 'tax_number', '300-444', '... his tax number as stored');
  return next ok(s::text !~ '123456789' and s::text !~ 'بنك', '... never his bank data');
  perform tests.psn_sup_set(r, s1, '{"name":"مورد الخرطوم الجديد"}');
  return next is(tests.psn_snap('purchase_invoices', v_id) ->> 'name', 'مورد الخرطوم', 'a later rename leaves the invoice''s name');
  return next is(tests.psn_set('purchase_invoices', v_id, s || '{"name":"x"}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a posted purchase invoice''s snapshot never changes');
  perform tests.pin_cancel(r, 'user', v_id);
  return next is(tests.psn_snap('purchase_invoices', v_id), s, 'the cancel keeps it');
end $$;

-- ------------------------------------------------------------------ psn_07 a purchase order
create or replace function tests.test_psn_07_purchase_order()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('psn07@x.test'); p jsonb; v_id uuid; s jsonb; v_line uuid;
begin
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 10)));
  v_id := (p ->> 'id')::uuid;
  return next is(tests.psn_snap('purchase_orders', v_id), null, 'a draft order holds no snapshot');
  perform tests.po_save(r, 'user', jsonb_build_object('id', v_id, 'status', 'sent'));
  return next is(tests.psn_snap('purchase_orders', v_id) ->> 'name', 'مورد الخرطوم', 'a sent order carries its supplier');
  perform tests.po_save(r, 'user', jsonb_build_object('id', v_id, 'supplier_id', r ->> 's2', 'warehouse_id', r ->> 'w',
                                                      'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 10))));
  return next is(tests.psn_snap('purchase_orders', v_id) ->> 'name', 'مورد دبي', 'a sent order given another supplier carries the new one');
  s := tests.psn_snap('purchase_orders', v_id);
  -- received through an invoice: frozen
  perform tests.as_postgres();
  v_line := (select id from public.purchase_order_lines where order_id = v_id);
  perform tests.pin_posted(r, tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 4, 10, jsonb_build_object('order_line_id', v_line))),
                                           jsonb_build_object('order_id', v_id)));
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_id), 'partly_received', 'the order is partly received');
  return next is(tests.psn_snap('purchase_orders', v_id), s, '... with its snapshot kept');
  return next is(tests.psn_set('purchase_orders', v_id, '{}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a received order''s snapshot never changes');
end $$;

-- ------------------------------------------------------------------ psn_08 a purchase return
create or replace function tests.test_psn_08_purchase_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('psn08@x.test'); p jsonb; x jsonb;
begin
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(tests.tr_k(r, 'a'), 5, 10)));
  perform tests.psn_sup_set(r, tests.tr_k(r, 's1'), '{"name":"مورد الخرطوم ٢","tax_number":"808"}');
  x := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 1))));
  return next is(tests.psn_snap('purchase_returns', (x ->> 'id')::uuid) ->> 'name', 'مورد الخرطوم ٢', 'a purchase return carries its supplier as he is at the return');
  return next is(tests.psn_snap('purchase_returns', (x ->> 'id')::uuid) ->> 'tax_number', '808', '... with his tax number');
  return next is(tests.psn_snap('purchase_invoices', (p ->> 'id')::uuid) ->> 'name', 'مورد الخرطوم', '... the invoice keeps its own');
  return next is(tests.psn_set('purchase_returns', (x ->> 'id')::uuid, '{}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a purchase return''s snapshot never changes');
end $$;

-- ------------------------------------------------------------------ psn_10 the backfill
-- fix round 1: every one of the seven tables is cleared and refilled (also a sales return, a purchase return, a customer receipt and a supplier
-- payment); an employee's voucher and an order cancelled straight from draft keep none
create or replace function tests.test_psn_10_backfill()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('psn10@x.test'); c uuid := tests.tr_k(r, 'company'); v_cust uuid := tests.psn_cust(r, 'عميل قديم');
  v_inv uuid; v_inv2 uuid; v_draft uuid; v_pi uuid; q jsonb; v_po uuid; v_pod uuid; s jsonb; e jsonb; v_sr uuid; p jsonb; v_pr uuid;
  v_rcp uuid; v_pay uuid; v_adv uuid; v_n int;
begin
  v_inv := tests.psn_sell(r, v_cust);
  v_inv2 := tests.psn_sell(r, v_cust);
  v_draft := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)), null, jsonb_build_object('customer_id', v_cust)));
  v_pi := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 2, 10)))) ->> 'id')::uuid;
  q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)), jsonb_build_object('customer_id', v_cust, 'status', 'sent')));
  v_po := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3)), '{"status":"sent"}') ->> 'id')::uuid;
  v_pod := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 4))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, v_pod, null);
  -- a sales return (of the second invoice, at its whole amount on credit)
  e := tests.sret_err(r, 'user', tests.sret_pl(v_inv2, jsonb_build_array(tests.sret_l(tests.sret_lid(v_inv2), 1)), jsonb_build_array(tests.sinv_p('credit', 0.01))));
  v_sr := (tests.sret_post(r, 'user', tests.sret_pl(v_inv2, jsonb_build_array(tests.sret_l(tests.sret_lid(v_inv2), 1)),
            jsonb_build_array(tests.sinv_p('credit', (e -> 'detail' -> 'errors' -> 0 ->> 'total')::numeric)))) ->> 'id')::uuid;
  -- a purchase return
  p := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(tests.tr_k(r, 'a'), 5, 10)));
  v_pr := (tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p ->> 'id', 'lines', jsonb_build_array(
             jsonb_build_object('original_line_id', p -> 'lines' -> 0 ->> 'line_id', 'qty', 1)))) ->> 'id')::uuid;
  -- a customer receipt, a supplier payment (an advance to him) and an employee advance (a payment voucher to the employee)
  v_rcp := (tests.srcp_post(r, 'user', tests.srcp_pl(r, v_cust, 50)) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_pay := (public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', r ->> 's1', 'cash_account_id', r ->> 'box',
              'amount', 20, 'allocations', '[]'::jsonb)) ->> 'id')::uuid;
  v_adv := (tests.psn_advance(r, 10) ->> 'voucher_id')::uuid;
  s := tests.psn_snap('sales_invoices', v_inv);
  return next ok(tests.psn_snap('sales_returns', v_sr) is not null and tests.psn_snap('purchase_returns', v_pr) is not null
                 and tests.psn_snap('vouchers', v_rcp) is not null and tests.psn_snap('vouchers', v_pay) is not null,
                 'before: the return, the purchase return, the receipt and the payment carry a snapshot');
  return next is(tests.psn_snap('purchase_orders', v_pod), null, 'before: an order cancelled straight from draft carries none');
  return next is(tests.psn_snap('vouchers', v_adv), null, 'before: the employee''s voucher carries none');
  -- the documents of before M7: no snapshot (the migration's state before its backfill; the triggers off as in the migration)
  perform tests.as_postgres();
  v_n := (select count(*) from public.sales_invoices where company_id = c and party_snapshot is not null)
       + (select count(*) from public.sales_returns where company_id = c and party_snapshot is not null)
       + (select count(*) from public.sales_quotes where company_id = c and party_snapshot is not null)
       + (select count(*) from public.purchase_invoices where company_id = c and party_snapshot is not null)
       + (select count(*) from public.purchase_returns where company_id = c and party_snapshot is not null)
       + (select count(*) from public.purchase_orders where company_id = c and party_snapshot is not null)
       + (select count(*) from public.vouchers where company_id = c and party_snapshot is not null);
  alter table public.sales_invoices disable trigger user;
  alter table public.purchase_invoices disable trigger user;
  alter table public.sales_quotes disable trigger user;
  alter table public.purchase_orders disable trigger user;
  alter table public.vouchers disable trigger user;
  alter table public.sales_returns disable trigger user;
  alter table public.purchase_returns disable trigger user;
  update public.sales_invoices set party_snapshot = null where company_id = c;
  update public.sales_returns set party_snapshot = null where company_id = c;
  update public.sales_quotes set party_snapshot = null where company_id = c;
  update public.purchase_invoices set party_snapshot = null where company_id = c;
  update public.purchase_returns set party_snapshot = null where company_id = c;
  update public.purchase_orders set party_snapshot = null where company_id = c;
  update public.vouchers set party_snapshot = null where company_id = c;
  perform tests.psn_cust_set(r, v_cust, '{"name":"عميل قديم بعد الإصدار"}');
  perform tests.as_postgres();
  return next is(v_n, 10, 'the company has 10 issued documents with a snapshot (2 sales and 2 purchase invoices, a quote, an order, a sales and a purchase return, a receipt, a payment)');
  return next is(tests.psn_backfill_rows(), v_n, 'the backfill fills every issued document it cleared, in all seven tables');
  return next is(tests.psn_snap('sales_invoices', v_inv) ->> 'name', 'عميل قديم بعد الإصدار', '... from the party''s data now (nothing older is known)');
  return next is(tests.psn_keys(tests.psn_snap('sales_invoices', v_inv)), tests.psn_keys(s), '... in the same shape the trigger writes');
  return next is(tests.psn_snap('purchase_invoices', v_pi) ->> 'name', 'مورد الخرطوم', '... a purchase invoice from its supplier');
  return next is(tests.psn_snap('sales_quotes', (q ->> 'id')::uuid) ->> 'name', 'عميل قديم بعد الإصدار', '... a sent quote');
  return next is(tests.psn_snap('purchase_orders', v_po) ->> 'name', 'مورد الخرطوم', '... a sent order');
  return next is(tests.psn_snap('sales_returns', v_sr) ->> 'name', 'عميل قديم بعد الإصدار', '... a sales return');
  return next is(tests.psn_snap('purchase_returns', v_pr) ->> 'name', 'مورد الخرطوم', '... a purchase return');
  return next is(tests.psn_snap('vouchers', v_rcp) ->> 'kind' || ':' || (tests.psn_snap('vouchers', v_rcp) ->> 'name'), 'customer:عميل قديم بعد الإصدار',
                 '... a customer receipt from its customer');
  return next is(tests.psn_snap('vouchers', v_pay) ->> 'kind' || ':' || (tests.psn_snap('vouchers', v_pay) ->> 'name'), 'supplier:مورد الخرطوم',
                 '... a supplier payment from its supplier');
  return next is(tests.psn_snap('vouchers', v_adv), null, '... the employee''s voucher keeps none');
  return next is(tests.psn_snap('purchase_orders', v_pod), null, '... an order cancelled straight from draft keeps none');
  return next is(tests.psn_snap('sales_invoices', v_draft), null, '... a draft keeps none');
  return next is(tests.psn_backfill_rows(), 0, 'a second run updates no row');
  perform tests.as_postgres();
  alter table public.sales_invoices enable trigger user;
  alter table public.purchase_invoices enable trigger user;
  alter table public.sales_quotes enable trigger user;
  alter table public.purchase_orders enable trigger user;
  alter table public.vouchers enable trigger user;
  alter table public.sales_returns enable trigger user;
  alter table public.purchase_returns enable trigger user;
end $$;

-- ------------------------------------------------------------------ psn_14 (fix round 1) an order cancelled straight from draft was never sent
create or replace function tests.test_psn_14_order_cancelled_from_draft()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('psn14@x.test'); c uuid := tests.tr_k(r, 'company'); v_id uuid; v_sent uuid; s jsonb;
begin
  v_id := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 2))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, v_id, null);
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_id), 'cancelled', 'purchase_order_close cancels a draft order');
  return next is(tests.psn_snap('purchase_orders', v_id), null, '... which holds no snapshot (it was never sent)');
  return next is(tests.psn_set('purchase_orders', v_id, '{"v":1}') ->> 'code', 'DOCUMENT_NOT_DRAFT', '... and none may be written to it');
  v_sent := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 2)), '{"status":"sent"}') ->> 'id')::uuid;
  s := tests.psn_snap('purchase_orders', v_sent);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, v_sent, 'لم يعد مطلوباً');
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_sent), 'closed', 'a sent order is closed');
  return next ok(s is not null and tests.psn_snap('purchase_orders', v_sent) = s, '... and keeps the snapshot it was sent with');
end $$;

-- ------------------------------------------------------------------ psn_11 read access unchanged
create or replace function tests.test_psn_11_rls()
returns setof text language plpgsql as $$
declare
  o jsonb := tests.acc_new_company('psn11o@x.test');
  r jsonb := tests.po_new('psn11@x.test'); v_cust uuid := tests.psn_cust(r, 'عميل الصلاحيات'); v_inv uuid; v_pi uuid;
begin
  v_inv := tests.psn_sell(r, v_cust);
  v_pi := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 2, 10)))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select party_snapshot ->> 'name' from public.sales_invoices where id = v_inv), 'عميل الصلاحيات', 'a cashier of the branch reads the invoice''s snapshot');
  return next is((select count(*)::int from public.purchase_invoices where id = v_pi), 0, '... but no purchase invoice (unchanged)');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select count(*)::int from public.sales_invoices where id = v_inv), 0, 'a manager of another branch reads none');
  perform tests.as_user((o ->> 'user')::uuid);
  return next is((select count(*)::int from public.sales_invoices where id = v_inv) + (select count(*)::int from public.purchase_invoices where id = v_pi), 0,
                 'another company reads none');
  perform tests.as_anon();
  return next throws_ok(format('select party_snapshot from public.sales_invoices where id = %L', v_inv), '42501', null, 'anon reads nothing');
  perform tests.as_postgres();
  return next is((select count(*)::int from pg_policies where schemaname = 'public'
                    and tablename in ('sales_invoices', 'sales_returns', 'sales_quotes', 'purchase_invoices', 'purchase_returns', 'purchase_orders', 'vouchers')
                    and (qual ~ 'party_snapshot' or coalesce(with_check, '') ~ 'party_snapshot')), 0, 'no policy names the snapshot (RLS unchanged)');
end $$;

