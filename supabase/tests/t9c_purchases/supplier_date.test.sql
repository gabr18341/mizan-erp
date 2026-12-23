-- T009 PR C (migration 20270123000021): the date on the supplier's own invoice: what is taken and refused, the due date it gives, the aging. That it moves
-- nothing else: ../t9c_figures. Fixtures: tests.pin_* (purchases_invoices), tests.ppay_* (purchases_payments), tests.pdue_aging, tests.t9a (t9a_parties).

-- ------------------------------------------------------------------ 04 the date on the supplier's invoice: what is taken
create or replace function tests.test_t9c_04_supplier_date()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('t9c04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date; pl jsonb; v jsonb; v_id uuid; s0 uuid := tests.ppay_sup(r, 'مورد بلا مدة');
begin
  perform tests.dd_cover(c, td - 60);
  pl := tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)));
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl);
  v_id := (v ->> 'id')::uuid;
  return next is((v -> 'supplier_invoice_date', v ->> 'effective_due_date'), ('null'::jsonb, (td + 30)::text), 'without it: null, due 30 days after the recording');
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'supplier_invoice_date', td - 12));
  return next is((v ->> 'supplier_invoice_date', v ->> 'effective_due_date', v -> 'due_date', v -> 'invoice_date'), ((td - 12)::text, (td + 18)::text, 'null'::jsonb, 'null'::jsonb),
                 'with it: due 30 days after the supplier''s date; the recording date is untouched');
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('id', v_id));
  return next is(v ->> 'supplier_invoice_date', (td - 12)::text, 'a save that does not send it keeps it');
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'supplier_invoice_date', null));
  return next is((v -> 'supplier_invoice_date', v ->> 'effective_due_date'), ('null'::jsonb, (td + 30)::text), 'null clears it');
  -- limits
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td + 1))), 'supplier_invoice_date:future', 'tomorrow: refused');
  return next ok(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td)) ? 'id', 'today: taken');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 3651))), 'supplier_invoice_date:too_old', '3,651 days back: refused');
  return next ok(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 3650)) ? 'id', '3,650: taken');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || '{"supplier_invoice_date":"2026-02-30"}')), 'supplier_invoice_date:invalid', 'no such day');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || '{"supplier_invoice_date":""}')), 'supplier_invoice_date:invalid', 'an empty text');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || '{"supplier_invoice_date":20260101}')), 'supplier_invoice_date:invalid', 'a number');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || '{"supplier_date":"2026-01-01"}')), 'supplier_date:unknown', 'an unknown key is refused as before');
  -- after the recording date
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('invoice_date', td - 10, 'supplier_invoice_date', td - 3));
  return next is(v ->> 'effective_due_date', (td + 27)::text, 'the supplier''s invoice written a week after the goods were recorded: taken, due from it');
  return next is(tests.pin_post(r, 'user', (v ->> 'id')::uuid) ->> 'due_date', (td + 27)::text, '... and posted so');
  -- a due date the person chose, judged against the supplier's date
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 40, 'due_date', td - 5));
  return next is(v ->> 'effective_due_date', (td - 5)::text, 'a chosen due date wins, and may be before today when it is after the supplier''s date');
  v := tests.pin_post(r, 'user', (v ->> 'id')::uuid);
  return next is((v ->> 'invoice_date', v ->> 'due_date', v ->> 'supplier_invoice_date'), (td::text, (td - 5)::text, (td - 40)::text), '... posted: recorded today, overdue by 5 days');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 40, 'due_date', td - 41))), 'due_date:before_invoice_date', 'before the supplier''s date: refused');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('due_date', td - 5))), 'due_date:before_invoice_date', '... and without his date, as before');
  -- posted: from the supplier's date and his terms of that day; final
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 12));
  v_id := (v ->> 'id')::uuid;
  v := tests.pin_post(r, 'user', v_id);
  return next is((v ->> 'invoice_date', v ->> 'due_date', v ->> 'supplier_invoice_date'), (td::text, (td + 18)::text, (td - 12)::text), 'posted: recorded today, due 30 days after the supplier''s date');
  return next is(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'supplier_invoice_date', td - 1)) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'after the post it is not corrected: cancel and record again');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'payment_terms_days', 5));
  return next is((select due_date from public.purchase_invoices where id = v_id), td + 18, 'new terms move no posted invoice');
  -- a supplier without terms
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_id', s0, 'supplier_invoice_date', td - 40));
  return next is(v ->> 'effective_due_date', (td - 40)::text, 'no terms: due on the supplier''s date');
  v := tests.pin_post(r, 'user', (v ->> 'id')::uuid);
  return next is(v ->> 'due_date', (td - 40)::text, '... stored at the post');
  v := tests.pin_post(r, 'user', tests.pin_draft(r, 'user', pl || jsonb_build_object('supplier_id', s0)));
  return next is(v -> 'due_date', 'null'::jsonb, 'no terms and no supplier''s date: none stored, as before');
  perform tests.as_postgres();
  begin
    update public.purchase_invoices set due_date = supplier_invoice_date - 1 where id = v_id;
    return next fail('the check let a due date before the supplier''s date');
  exception when check_violation then return next pass('the table''s check: never due before the supplier''s date'); end;
end $$;

-- ------------------------------------------------------------------ 06 the aging and the due reminders follow; paying and cancelling as before
create or replace function tests.test_t9c_06_aging()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('t9c06@x.test'); c uuid := tests.tr_k(r, 'company'); td date := (r ->> 'today')::date; s1 uuid := tests.tr_k(r, 's1'); v jsonb; g jsonb; v_id uuid;
begin
  v := tests.ppay_inv(r, s1, 1, 100, jsonb_build_object('supplier_invoice_date', td - 65));
  v_id := (v ->> 'id')::uuid;
  perform tests.ppay_inv(r, s1, 1, 40);
  g := tests.pdue_aging(r, s1);
  return next is(((g ->> 'd31_60')::numeric, (g ->> 'd0_30')::numeric, (g ->> 'not_due')::numeric, (g ->> 'due_7d')::numeric, (g ->> 'overdue')::numeric), (100::numeric, 0::numeric, 40::numeric, 100::numeric, 100::numeric),
                 'recorded today and dated 65 days ago with 30 days: 35 days overdue; the one without the date not due');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((public.report_ap_aging(c, jsonb_build_object('supplier_id', s1)) #>> '{totals,0,overdue}')::numeric, 100::numeric, 'the report''s total as its row');
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s1, 'cash_account_id', r ->> 'box', 'amount', 100));
  perform tests.as_postgres();
  return next is((select string_agg(trim_scale(o.owed)::text, ',') from private.supplier_open_items(c, s1) o where o.owed > 0), '40', 'a payment settles the one due first');
  perform tests.ppay_inv(r, s1, 1, 60, jsonb_build_object('supplier_invoice_date', td - 65));
  perform tests.as_postgres();
  select id into v_id from public.purchase_invoices where company_id = c and total = 60;
  perform tests.pin_cancel(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select status || ' ' || supplier_invoice_date || ' ' || due_date from public.purchase_invoices where id = v_id), format('cancelled %s %s', td - 65, td - 35), 'a cancelled one keeps its dates');
  return query select * from tests.ppay_ties(c, 't9c_06: ');
end $$;
