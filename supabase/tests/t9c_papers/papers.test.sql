-- T009 PR C (migration 20270123000022): the customer's purchase order number on the papers and their links; nothing else is new there.
-- Fixtures: tests.dvw* (document_view), tests.t9a_keys (t9a_papers).

-- ------------------------------------------------------------------ 03 the paper and its link
create or replace function tests.test_t9c_03_paper()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('t9c03@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); d jsonb := tests.dvw_docs(r); k text; m jsonb; v jsonb; l jsonb; v_id uuid;
begin
  for k in select jsonb_object_keys(d) loop
    m := tests.dvw(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid) -> 'ok';
    return next ok(not (tests.t9a_keys(m) && array['customer_po_number', 'attachments']), k || ': no new key on a document without the field');
  end loop;
  l := jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 25));
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, l, jsonb_build_array(tests.sinv_p('cash', 25)), '{"customer_po_number":"PO-1"}'));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is(tests.dvw(c, u, 'sales_invoice', v_id) #>> '{ok,document,customer_po_number}', 'PO-1', 'the invoice''s paper');
  return next is(tests.dvw_link(c, u, 'sales_invoice', v_id) #>> '{ok,document,customer_po_number}', 'PO-1', '... and its link');
  v_id := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, l, '{"customer_po_number":"PO-2"}')) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is(tests.dvw(c, u, 'sales_quote', v_id) #>> '{ok,document,customer_po_number}', 'PO-2', 'the quote''s paper');
  return next is(tests.dvw_link(c, u, 'sales_quote', v_id) #>> '{ok,document,customer_po_number}', 'PO-2', '... and its link');
end $$;
