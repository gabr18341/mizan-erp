-- T7-A1 (migration 20270122000001): the seller as issued, the POS upload (ssn_08). Helpers: seller_snapshot/helpers.test.sql (tests.ssn_*),
-- pos/sync.test.sql (tests.pos_*).

-- ------------------------------------------------------------------ ssn_08 a POS upload
-- The server stamps the till's invoice from the company's row at the upload (pos_sync posts it); the paper printed at the sale keeps what the
-- device printed (accepted limit of T7-A1: if the profile changes between the sale and the upload, the share link can differ from the paper).
create or replace function tests.test_ssn_08_pos_upload()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ssn08@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; s jsonb; v_id uuid;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000);
  -- the profile changes on the server after the sale on the device, before the upload
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(tests.pos_st(o), 'posted', 'the device invoice is posted');
  v_id := (i ->> 'client_uuid')::uuid;
  s := tests.ssn_snap('sales_invoices', v_id);
  return next is(s, tests.ssn_want(c), 'the server stamps it with the company''s row at the upload');
  return next is(s ->> 'tax_number', '30022', '... the tax number of the upload''s day');
  perform tests.ssn_fill(r, tests.ssn_profile('33'));
  return next is(tests.ssn_snap('sales_invoices', v_id), s, 'a later profile change leaves it');
  return next is(tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_id)) -> 'company', s - 'v', '... and its share page shows it');
  -- a device that sends a seller_snapshot of its own: never stored
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000, null,
                     jsonb_build_object('seller_snapshot', jsonb_build_object('v', 1, 'name', 'بائع من الجهاز')));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where company_id = c and seller_snapshot ->> 'name' = 'بائع من الجهاز'), 0,
                 'a seller_snapshot key from the device never reaches the column');
end $$;

-- ------------------------------------------------------------------ ssn_13 a till invoice that joins its shift later keeps its stamp (T7-A3 carry)
-- A sale of a shift the server does not know yet is posted (SHIFT_UNKNOWN); the shift's upload attaches it (pos_shift_open: an UPDATE of
-- shift_id on the posted, stamped invoice). The stamp is the upload's and the attach leaves it.
create or replace function tests.test_ssn_13_pos_shift_attach()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('ssn13@x.test'); c uuid := tests.tr_k(r, 'company'); sh jsonb := tests.pos_shift(r, 't1', 0); i jsonb; o jsonb;
  s jsonb; v_id uuid;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1, 5000)), 5000, null,
                     jsonb_build_object('shift_client_uuid', sh ->> 'client_uuid'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o), 'posted', 'a sale of an unknown shift is posted');
  v_id := (i ->> 'client_uuid')::uuid;
  perform tests.as_postgres();
  return next is((select shift_id from public.sales_invoices where id = v_id), null, '... with no shift yet');
  s := tests.ssn_snap('sales_invoices', v_id);
  return next is(s, tests.ssn_want(c), '... stamped at the upload');
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', sh));
  perform tests.as_postgres();
  return next is((select shift_id from public.sales_invoices where id = v_id), (sh ->> 'client_uuid')::uuid, 'the shift''s upload attaches the invoice');
  return next is(tests.ssn_snap('sales_invoices', v_id), s, '... and the invoice keeps its stamp');
end $$;
