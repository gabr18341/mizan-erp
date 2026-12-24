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
  -- ... of the RECORDING date, not of today
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('invoice_date', td - 10, 'supplier_invoice_date', td - 3661))), 'supplier_invoice_date:too_old', '3,651 days before the recording: refused');
  return next ok(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('invoice_date', td - 10, 'supplier_invoice_date', td - 3660)) ? 'id', '3,650 before the recording, 3,660 before today: taken');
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
  -- ... 3,650 days at most, counted from the supplier's date too
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 40, 'due_date', td + 3611))), 'due_date:too_far', '3,651 days after the supplier''s date: refused');
  return next ok(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 40, 'due_date', td + 3610)) ? 'id', '3,650: taken');
  -- posted: from the supplier's date and his terms of that day; final
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_invoice_date', td - 12));
  v_id := (v ->> 'id')::uuid;
  v := tests.pin_post(r, 'user', v_id);
  return next is((v ->> 'invoice_date', v ->> 'due_date', v ->> 'supplier_invoice_date'), (td::text, (td + 18)::text, (td - 12)::text), 'posted: recorded today, due 30 days after the supplier''s date');
  perform tests.as_postgres();
  return next is((select string_agg(action || ' ' || coalesce(new_data ->> 'supplier_invoice_date', '-'), ', ' order by id) from audit.log where company_id = c and record_id = v_id and action in ('purchase_invoice_save_draft', 'purchase_invoice_post')),
                 format('purchase_invoice_save_draft %s, purchase_invoice_post %s', td - 12, td - 12), 'the audit says it, at the save and at the post');
  return next is(tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'supplier_invoice_date', td - 1)) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'after the post it is not corrected: cancel and record again');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'payment_terms_days', 5));
  return next is((select due_date from public.purchase_invoices where id = v_id), td + 18, 'new terms move no posted invoice');
  -- a supplier without terms
  v := tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_id', s0, 'supplier_invoice_date', td - 40));
  return next is(v ->> 'effective_due_date', (td - 40)::text, 'no terms: due on the supplier''s date');
  v := tests.pin_post(r, 'user', (v ->> 'id')::uuid);
  return next is(v -> 'due_date', 'null'::jsonb, '... and nothing stored at the post, as without his date');
  v := tests.pin_post(r, 'user', (tests.t9a(r, 'user', 'purchase_invoice_save_draft', pl || jsonb_build_object('supplier_id', s0, 'supplier_invoice_date', td - 40, 'due_date', td + 9)) ->> 'id')::uuid);
  return next is(v ->> 'due_date', (td + 9)::text, 'no terms, and a due date the person chose: stored');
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

-- ------------------------------------------------------------------ 07 a supplier without terms: the dates move the aging and the alerts, never what a payment takes
-- Four invoices of 100: A recorded 50 days ago, B 20, C 5 (dated 10 days ago by the supplier), D 2 (dated 70 days ago); `p_dated` = with his dates.
create or replace function tests.t9c_four(r jsonb, p_sup uuid, p_dated boolean)
returns jsonb language plpgsql as $$
declare td date := (r ->> 'today')::date; x record; v jsonb; o jsonb := '{}';
begin
  for x in select * from (values ('A', 50, null::int), ('B', 20, null), ('C', 5, 10), ('D', 2, 70)) q(n, rec, sup) loop
    v := tests.ppay_inv(r, p_sup, 1, 100, jsonb_build_object('invoice_date', td - x.rec) || case when p_dated and x.sup is not null then jsonb_build_object('supplier_invoice_date', td - x.sup) else '{}' end);
    o := o || jsonb_build_object(v ->> 'id', x.n);
  end loop;
  return o;
end $$;
-- what the aging says of each, 'A 50, B 20, ...'; and what the payments took of each
create or replace function tests.t9c_past(r jsonb, p_sup uuid, p_ids jsonb, p_key text default 'days_past_due')
returns text language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.report_ap_aging(tests.tr_k(r, 'company'), jsonb_build_object('supplier_id', p_sup));
  perform tests.as_postgres();
  return (select string_agg((p_ids ->> (i ->> 'invoice_id')) || ' ' || coalesce(i ->> p_key, 'none'), ', ' order by p_ids ->> (i ->> 'invoice_id')) from jsonb_array_elements(v #> '{rows,0,items}') i);
end $$;
create or replace function tests.t9c_took(r jsonb, p_ids jsonb)
returns text language sql as $$
  select string_agg((p_ids ->> a.document_id::text) || ' ' || trim_scale(a.amount), ', ' order by p_ids ->> a.document_id::text)
    from public.voucher_allocations a where a.company_id = (r ->> 'company')::uuid and p_ids ? a.document_id::text;
$$;
create or replace function tests.test_t9c_07_no_terms()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('t9c07@x.test'); c uuid := tests.tr_k(r, 'company'); td date := (r ->> 'today')::date; s0 uuid; s1 uuid; s2 uuid; i0 jsonb; i1 jsonb; i2 jsonb; n int; v jsonb;
begin
  perform tests.dd_cover(c, td - 90);
  s0 := tests.ppay_sup(r, 'بلا مدة ولا تواريخ'); s1 := tests.ppay_sup(r, 'بلا مدة بتواريخه'); s2 := tests.ppay_sup(r, 'أُعطي مدة لاحقاً');
  i0 := tests.t9c_four(r, s0, false); i1 := tests.t9c_four(r, s1, true); i2 := tests.t9c_four(r, s2, true);
  perform tests.as_postgres();
  return next is((select count(due_date)::int from public.purchase_invoices where company_id = c and supplier_id in (s0, s1, s2)), 0, 'no terms: no due date is stored');
  return next is(tests.t9c_past(r, s0, i0), 'A 50, B 20, C 5, D 2', 'without his dates the aging counts from the recording, as before');
  return next is(tests.t9c_past(r, s0, i0, 'effective_due_date'), 'A none, B none, C none, D none', '... and the report has no new key');
  return next is(tests.t9c_past(r, s1, i1), 'A 50, B 20, C 10, D 70', 'with them it counts from the supplier''s dates');
  return next is(tests.t9c_past(r, s1, i1, 'effective_due_date'), format('A none, B none, C %s, D %s', td - 10, td - 70), '... and says the day');
  return next is(tests.t9c_past(r, s1, i1, 'due_date'), 'A none, B none, C none, D none', '... beside the day payments order by, which is none');
  v := tests.pdue_aging(r, s1);
  return next is(((v ->> 'd0_30')::numeric, (v ->> 'd31_60')::numeric, (v ->> 'd61_90')::numeric, (v ->> 'overdue')::numeric), (200::numeric, 100::numeric, 100::numeric, 400::numeric), 'the row''s buckets the same');
  -- the pages read the generated column: the report's own day
  perform tests.as_postgres();
  return next is((select string_agg((i1 ->> p.id::text) || ' ' || coalesce(p.known_due_date::text, 'none'), ', ' order by i1 ->> p.id::text) from public.purchase_invoices p where p.company_id = c and p.supplier_id = s1),
                 format('A none, B none, C %s, D %s', td - 10, td - 70), 'known_due_date, what the pages show, is the same day');
  -- 250 on account: the same invoices with his dates and without them
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s0, 'cash_account_id', r ->> 'box', 'amount', 250));
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s1, 'cash_account_id', r ->> 'box', 'amount', 250));
  perform tests.as_postgres();
  return next is(tests.t9c_took(r, i0), 'A 100, B 100, C 50', '250 on account without his dates');
  return next is(tests.t9c_took(r, i1), 'A 100, B 100, C 50', '250 on account with them: the same');
  -- terms given later: the posted invoices keep what they have; those with his date stay due on it, the others follow the terms as before
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s2, 'payment_terms_days', 30));
  perform tests.as_postgres();
  return next is((select count(due_date)::int from public.purchase_invoices where company_id = c and supplier_id = s2), 0, 'terms given later store nothing on what is posted');
  return next is(tests.t9c_past(r, s2, i2), 'A 20, B -10, C 10, D 70', '... an invoice with his date stays due on it; one without follows the terms, as before');
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s2, 'cash_account_id', r ->> 'box', 'amount', 250));
  perform tests.as_postgres();
  return next is(tests.t9c_took(r, i2), 'A 100, B 100, C 50', '... and 250 on account still takes them by the recording date + the terms');
  v := tests.pin_post(r, 'user', tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 1, 10))) || jsonb_build_object('supplier_id', s2, 'supplier_invoice_date', td - 12)));
  return next is(v ->> 'due_date', (td + 18)::text, 'a new invoice has them: the supplier''s date + the terms, stored');
  return next is(tests.t9c_past(r, s2, i2 || jsonb_build_object(v ->> 'id', 'E'), 'effective_due_date') like '%E none', true, '... and the aging does not repeat the day it stored');
  return query select * from tests.ppay_ties(c, 't9c_07: ');
end $$;

-- ------------------------------------------------------------------ 08 the bell counts the supplier the aging calls overdue
create or replace function tests.test_t9c_08_alerts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('t9c08@x.test'); c uuid := tests.tr_k(r, 'company'); td date := (r ->> 'today')::date; s0 uuid; n0 int; n int;
begin
  perform tests.dd_cover(c, td - 90);
  s0 := tests.ppay_sup(r, 'بلا مدة');
  perform tests.as_user(tests.tr_k(r, 'user')); n0 := (public.alerts_counts(c) ->> 'ap_overdue')::int;
  perform tests.ppay_inv(r, s0, 1, 100);
  perform tests.as_user(tests.tr_k(r, 'user')); n := (public.alerts_counts(c) ->> 'ap_overdue')::int;
  return next is(n - n0, 0, 'recorded today without his date: not overdue');
  perform tests.ppay_inv(r, s0, 1, 100, jsonb_build_object('supplier_invoice_date', td));
  perform tests.as_user(tests.tr_k(r, 'user')); n := (public.alerts_counts(c) ->> 'ap_overdue')::int;
  return next is(n - n0, 0, 'dated today: not overdue');
  perform tests.ppay_inv(r, s0, 1, 100, jsonb_build_object('supplier_invoice_date', td - 1));
  perform tests.as_user(tests.tr_k(r, 'user')); n := (public.alerts_counts(c) ->> 'ap_overdue')::int;
  return next is(n - n0, 1, 'dated yesterday by the supplier: he is overdue');
  return next is((select count(*)::int from jsonb_array_elements(public.report_ap_aging(c) -> 'rows') x where (x ->> 'overdue')::numeric > 0), n, 'the bell and the aging agree');
  perform tests.as_postgres();
end $$;
