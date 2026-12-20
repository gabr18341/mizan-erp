-- M7 (migration 20270121000007): the party snapshot, receipt and payment vouchers (psn_09), an employee voucher (psn_13). Helpers: party_snapshot/helpers.test.sql (tests.psn_*).

-- ------------------------------------------------------------------ psn_09 vouchers
create or replace function tests.test_psn_09_vouchers()
returns setof text language plpgsql as $$
declare
  r2 jsonb := tests.ppay_new('psn09p@x.test'); s uuid := tests.tr_k(r2, 's1'); i1 jsonb; p jsonb;
  r jsonb := tests.rcp_new('psn09@x.test'); c uuid := tests.tr_k(r, 'company'); v_cust uuid := tests.psn_cust(r, 'عميل السند'); o jsonb;
begin
  perform tests.psn_sell(r, v_cust);
  o := tests.rcp_post(r, 'user', tests.rcp_pl(r, v_cust, 50));
  return next is(tests.psn_snap('vouchers', (o ->> 'id')::uuid) ->> 'name', 'عميل السند', 'a customer receipt carries its customer');
  return next is(tests.psn_snap('vouchers', (o ->> 'id')::uuid) ->> 'kind', 'customer', '... kind customer');
  return next ok(tests.psn_snap('vouchers', (o ->> 'id')::uuid)::text !~ 'NID-999', '... never the national ID');
  return next is(tests.psn_set('vouchers', (o ->> 'id')::uuid, '{}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a posted receipt''s snapshot never changes');
  perform tests.psn_sup_set(r2, s, '{"tax_number":"901","bank_name":"بنك فيصل","bank_account_no":"99887766"}');
  i1 := tests.ppay_inv(r2, s, 10, 100);
  p := tests.ppay_pay(r2, 'user', jsonb_build_object('supplier_id', s, 'cash_account_id', r2 ->> 'box', 'amount', 400, 'allocations', jsonb_build_array(
                                                     jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i1 ->> 'id', 'amount', 400))));
  return next is(tests.psn_snap('vouchers', (p ->> 'id')::uuid) ->> 'kind', 'supplier', 'a supplier payment carries its supplier');
  return next is(tests.psn_snap('vouchers', (p ->> 'id')::uuid) ->> 'tax_number', '901', '... his tax number');
  return next ok(tests.psn_snap('vouchers', (p ->> 'id')::uuid)::text !~ '99887766' and tests.psn_snap('vouchers', (p ->> 'id')::uuid)::text !~ 'فيصل',
                 '... never his bank data');
  -- a voucher without a party (an expense) holds none
  perform tests.as_postgres();
  return next is((select count(*)::int from public.vouchers where company_id = c and party_id is null and party_snapshot is not null), 0,
                 'a voucher with no party holds no snapshot');
end $$;


-- ------------------------------------------------------------------ psn_13 (fix round 1) an employee voucher holds none, posted and cancelled
create or replace function tests.test_psn_13_employee_voucher()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('psn13@x.test'); c uuid := tests.tr_k(r, 'company'); a jsonb; v_id uuid;
begin
  a := tests.psn_advance(r, 1500);
  v_id := (a ->> 'voucher_id')::uuid;
  return next is((select party_type || ':' || status from public.vouchers where id = v_id), 'employee:posted', 'an advance posts a payment voucher to the employee');
  return next is(tests.psn_snap('vouchers', v_id), null, '... which holds no snapshot (the employee is not a customer or supplier)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, v_id, 'خطأ');
  perform tests.as_postgres();
  return next is((select status from public.vouchers where id = v_id), 'cancelled', 'the voucher is cancelled');
  return next is(tests.psn_snap('vouchers', v_id), null, '... and still holds none');
end $$;
