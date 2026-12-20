-- M7 (migration 20270121000007): the party snapshot, the POS upload (psn_05). Helpers: party_snapshot/helpers.test.sql (tests.psn_*).

-- ------------------------------------------------------------------ psn_05 a POS upload
create or replace function tests.test_psn_05_pos_upload()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('psn05@x.test'); v_cust uuid := tests.psn_cust(r, 'عميل نقطة البيع'); i jsonb; o jsonb; s jsonb; v_id uuid;
begin
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000, null, jsonb_build_object('customer_id', v_cust));
  -- the customer changes on the server after the sale on the device, before the upload: the server's row at the upload is what counts
  perform tests.psn_cust_set(r, v_cust, '{"name":"عميل نقطة البيع (محدث)","tax_number":"777"}');
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(tests.pos_st(o), 'posted', 'the device invoice is posted');
  v_id := (i ->> 'client_uuid')::uuid;
  s := tests.psn_snap('sales_invoices', v_id);
  return next is(s ->> 'name', 'عميل نقطة البيع (محدث)', 'the server builds the snapshot from its own customer row at the upload');
  return next is(s ->> 'tax_number', '777', '... with the tax number then');
  return next ok(s::text !~ 'NID-999', '... never the national ID');
  -- a device that sends a snapshot of its own (the protocol's customer_snapshot, TRD 04 §4): accepted as a key, never used
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000, null,
                     jsonb_build_object('customer_id', v_cust, 'customer_snapshot', jsonb_build_object('name', 'اسم من الجهاز', 'phone', '0999999999')));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(tests.pos_st(o), 'posted', 'a device invoice with a customer_snapshot of the device is posted');
  return next is(tests.psn_snap('sales_invoices', (i ->> 'client_uuid')::uuid) ->> 'name', 'عميل نقطة البيع (محدث)', '... with the server''s customer row, not the device''s');
  return next ok(tests.psn_snap('sales_invoices', (i ->> 'client_uuid')::uuid)::text !~ '0999999999', '... nothing of the device''s snapshot');
  -- the column's own name is not a key of the protocol: refused as unknown, nothing stored
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000, null,
                     jsonb_build_object('customer_id', v_cust, 'party_snapshot', jsonb_build_object('name', 'اسم من الجهاز')));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where id = (i ->> 'client_uuid')::uuid and party_snapshot ->> 'name' = 'اسم من الجهاز'), 0,
                 'a party_snapshot key from the device never reaches the column');
end $$;

