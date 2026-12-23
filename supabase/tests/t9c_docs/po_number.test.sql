-- T009 PR C (migration 20270123000020): the customer's purchase order number on the sales invoice and the quote. Its paper: ../t9c_papers.
-- Fixtures: tests.po_new, tests.sinv_* (sales), tests.t9a (t9a_parties).

-- ------------------------------------------------------------------ 01 the customer's purchase order number: the invoice
create or replace function tests.test_t9c_01_po_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9c01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); pl jsonb; v jsonb; v_id uuid; bad jsonb; fp text; e jsonb;
begin
  pl := tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25)));
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl);
  v_id := (v ->> 'id')::uuid;
  return next ok(v ? 'customer_po_number' and v ->> 'customer_po_number' is null, 'an invoice without one: null');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', '  PO-٢٠٢٦/۴۵  '));
  return next is(v ->> 'customer_po_number', 'PO-2026/45', 'trimmed, its digits ASCII');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id));
  return next is(v ->> 'customer_po_number', 'PO-2026/45', 'a save that does not send it keeps it');
  foreach bad in array array[to_jsonb(repeat('x', 61)), '5', 'true', '["a"]', to_jsonb(E'a\nb'::text), to_jsonb('a' || chr(8238) || 'b')] loop
    return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', bad))), 'customer_po_number:invalid', 'refused: ' || left(bad::text, 12));
  end loop;
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || '{"customer_po":"x"}')), 'customer_po:unknown', 'an unknown key is refused as before');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', repeat('9', 60)));
  return next is(length(v ->> 'customer_po_number'), 60, 'sixty characters are taken');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', '   '));
  return next is(v -> 'customer_po_number', 'null'::jsonb, 'blank: none');
  perform tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', 'A-1'));
  perform tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', null));
  return next is((select customer_po_number from public.sales_invoices where id = v_id), null, 'null clears it');
  perform tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', 'A-1'));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select status || ' ' || customer_po_number from public.sales_invoices where id = v_id), 'posted A-1', 'posted with it');
  return next is(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', 'A-2')) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a posted one is not edited');
  begin
    update public.sales_invoices set customer_po_number = 'A-2' where id = v_id;
    return next fail('the guard let a posted number change');
  exception when others then return next is(sqlerrm, 'DOCUMENT_NOT_DRAFT', '... nor by any other way (sales_doc_guard)'); end;
  -- two invoices of one order, and the same request twice
  pl := pl || jsonb_build_object('customer_po_number', 'A-1', 'request_id', gen_random_uuid());
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl);
  return next ok(v ? 'id', 'a second invoice of the same order is taken');
  return next is(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl) ->> 'id', v ->> 'id', 'the same press twice: one invoice');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || '{"customer_po_number":"A-3"}')), 'request_id:conflict', 'another number under that press: refused');
end $$;

-- ------------------------------------------------------------------ 02 the quote, and what it becomes
create or replace function tests.test_t9c_02_po_quote()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9c02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); q jsonb; v jsonb; v_id uuid; v_inv uuid;
begin
  q := jsonb_build_object('branch_id', r -> 'main', 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)));
  v := tests.t9a(r, 'user', 'sales_quote_save', q || '{"customer_po_number":" طلب ١٢ "}');
  v_id := (v ->> 'id')::uuid;
  return next is(v ->> 'customer_po_number', 'طلب 12', 'a quote takes it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', q || jsonb_build_object('id', v_id)) ->> 'customer_po_number', 'طلب 12', 'a save that does not send it keeps it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'status', 'accepted')) ->> 'customer_po_number', 'طلب 12', 'a change of status keeps it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'customer_po_number', 'PO-7')) ->> 'customer_po_number', 'PO-7', 'an accepted quote takes it without its lines');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'customer_po_number', repeat('x', 61)))), 'customer_po_number:invalid', 'its limits');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_quote_save', q || '{"po":"x"}')), 'po:unknown', 'an unknown key is refused as before');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inv := public.sales_quote_to_invoice(c, v_id);
  perform tests.as_postgres();
  return next is((select status || ' ' || customer_po_number from public.sales_invoices where id = v_inv), 'draft PO-7', 'the invoice made from it carries it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'customer_po_number', 'PO-8')) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a converted quote is final');
  v := tests.t9a(r, 'user', 'sales_quote_save', q || '{"customer_po_number":""}');
  return next is(v -> 'customer_po_number', 'null'::jsonb, 'blank: none');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inv := public.sales_quote_to_invoice(c, (v ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is((select customer_po_number from public.sales_invoices where id = v_inv), null, '... and none on the invoice');
end $$;
